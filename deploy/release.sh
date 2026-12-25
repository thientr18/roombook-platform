#!/usr/bin/env bash
# One release of one environment on this server, as root. /opt/roombook/deploy.sh runs the copy
# that belongs to the release, next to its compose.yaml.
#
#   release.sh prepare  <environment> <tag>   start the release beside the live one and test it
#   release.sh activate <environment> <tag>   give it the traffic, or take it back if that fails
#
# Each environment has two colours. /etc/roombook/active/<environment> names the live one, and
# Caddy reads that file on every request, so a switch is one rename: nothing reloads and no
# connection closes. The colour that was live keeps running, so going back is a switch too.
set -euo pipefail

step=$1 environment=$2 tag=$3
cd "$(dirname "${BASH_SOURCE[0]}")"

export ENVIRONMENT=$environment
CPU_SHARES=256
[[ $environment == production ]] && CPU_SHARES=1024
export CPU_SHARES
export COMPOSE_PROGRESS=quiet

active=/etc/roombook/active/$environment

log() { printf '%s %s: %s\n' "$(date +%T)" "$environment" "$*"; }
die() {
  log "error: $*"
  exit 1
}

# compose <colour> <arguments...>
compose() {
  local colour=$1
  shift
  COLOUR=$colour docker compose "$@"
}

live_colour() { cat "$active" 2> /dev/null || true; }
other() { [[ $1 == blue ]] && echo green || echo blue; }

# The colour that holds this release with today's secrets, the live one first; or nothing.
colour_of_release() {
  local live colour
  live=$(live_colour)
  for colour in "${live:-blue}" "$(other "${live:-blue}")"; do
    if [[ -n $(docker ps --all --quiet --filter "label=com.docker.compose.project=roombook-$environment-$colour" \
      --filter "label=roombook.release=$RELEASE") ]]; then
      echo "$colour"
      return
    fi
  done
}

# Everything secret goes from Parameter Store into this process and on to the containers. It is
# never an argument, which ps would show, and never in a file of ours; Docker keeps a container's
# environment with the container, on the encrypted disk, where only root reads it.
load_secrets() {
  local path=/roombook/$environment names=() json missing name token host
  for name in postgres-password jwt-secret admin-password telegram-bot-token telegram-chat-id \
    database-host valkey-host valkey-auth-token; do
    names+=("$path/$name")
  done
  json=$(aws ssm get-parameters --with-decryption --names "${names[@]}" --output json)
  missing=$(jq -r '.InvalidParameters | join(", ")' <<< "$json")
  [[ -z $missing ]] || die "not in Parameter Store: $missing"

  # "unset" is the placeholder that Terraform creates a parameter with.
  value() {
    jq -r --arg name "$path/$1" '.Parameters[] | select(.Name == $name).Value | select(. != "unset")' <<< "$json"
  }
  for name in postgres-password jwt-secret admin-password; do
    [[ -n $(value "$name") ]] || die "$path/$name is still unset (make params-generate)"
  done

  PGHOST=$(value database-host)
  PGPASSWORD=$(value postgres-password)
  export PGHOST PGPASSWORD PGUSER=roombook_$environment PGDATABASE=roombook_$environment
  export PGSSLMODE=verify-full PGSSLROOTCERT=/etc/roombook/rds-ca.pem PGCONNECT_TIMEOUT=10
  export DATABASE_URL="postgres://$PGUSER:$PGPASSWORD@$PGHOST:5432/$PGDATABASE"
  token=$(value valkey-auth-token)
  host=$(value valkey-host)
  export REDIS_URL="rediss://:$token@$host:6379"
  JWT_SECRET=$(value jwt-secret)
  ADMIN_PASSWORD=$(value admin-password)
  TELEGRAM_BOT_TOKEN=$(value telegram-bot-token)
  TELEGRAM_CHAT_ID=$(value telegram-chat-id)
  export JWT_SECRET ADMIN_PASSWORD TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID

  # A release is a commit and the secrets it runs with. After a secret changes, releasing the same
  # tag again is a new release, blue/green like any other.
  RELEASE=$tag-$(sha256sum <<< "$DATABASE_URL $REDIS_URL $JWT_SECRET $TELEGRAM_BOT_TOKEN $TELEGRAM_CHAT_ID" | cut -c 1-12)
  export RELEASE
}

database() { psql --no-psqlrc --quiet --tuples-only --no-align --set ON_ERROR_STOP=1 "$@"; }

# The role and the database exist from the first build on. When they do not, only a server of the
# session that made the empty database may create them (infra/terraform/platform/first-build.tf).
ensure_database() {
  local error secret
  error=$(database --command 'SELECT' 2>&1) && return
  secret=$(aws ssm get-parameter --name "/roombook/$environment/database-admin-secret" \
    --query Parameter.Value --output text 2> /dev/null) || die "cannot sign in to the database: $error"

  log "first build: creating the role and the database $PGDATABASE"
  secret=$(aws secretsmanager get-secret-value --secret-id "$secret" --query SecretString --output text)
  (
    name=$PGDATABASE
    export NEW_ROLE_PASSWORD=$PGPASSWORD
    PGDATABASE=postgres
    PGUSER=$(jq -r .username <<< "$secret")
    PGPASSWORD=$(jq -r .password <<< "$secret")
    database --set "name=$name" --file database.sql
  )
}

# check <host name> <port> <colour>: does this release answer there, through Caddy, and does it
# work? When not, $problem says why.
check() {
  local host=$1 port=$2 colour=$3 answer
  # request <path> [curl arguments...]
  request() {
    curl --silent --show-error --max-time 5 --resolve "$host:$port:127.0.0.1" "http://$host:$port$1" "${@:2}" 2>&1
  }

  answer=$(request /api/readyz --write-out ' %{http_code}')
  [[ $answer == *" 200" ]] || {
    problem="not ready, $answer"
    return 1
  }
  answer=$(request /api/version)
  jq --exit-status --arg commit "${tag#sha-}" --arg environment "$environment" --arg colour "$colour" \
    '.commit == $commit and .environment == $environment and .slot == $colour' <<< "$answer" > /dev/null 2>&1 || {
    problem="another release answers: $answer"
    return 1
  }
  # The page, and the script it loads.
  answer=$(request / | grep -om1 '/assets/[^"]*\.js') || answer=/assets/none.js
  request "$answer" --fail --output /dev/null > /dev/null || {
    problem="the page or its script is missing: $answer"
    return 1
  }
  # A refused login goes through PostgreSQL and Valkey. A new address each time, so that no check
  # meets the login limit.
  answer=$(request /api/auth/login --output /dev/null --write-out '%{http_code}' \
    --json "{\"email\":\"check-$RANDOM$RANDOM@example.com\",\"password\":\"not-a-password\"}")
  [[ $answer == 401 ]] || {
    problem="a wrong login answers $answer instead of 401"
    return 1
  }
}

# eventually <seconds> <command...>
eventually() {
  local deadline=$((SECONDS + $1))
  until "${@:2}"; do
    ((SECONDS < deadline)) || return 1
    sleep 1
  done
}

prepare() {
  local live colour problem=""
  live=$(live_colour)
  load_secrets
  colour=$(colour_of_release)

  if [[ -z $colour ]]; then
    colour=$(other "${live:-green}")
    log "$tag goes to $colour (live: ${live:-nothing yet})"
    compose "$colour" --profile jobs pull --policy missing

    # The old release still serves, so a migration may only add; a later release removes what is no
    # longer used. Safe on both servers at once: the program takes a lock.
    ensure_database
    compose "$colour" run --rm --no-deps -T migrate
    # The admin and the rooms, in an empty database only: a second seed would bring back a room
    # that an admin has renamed.
    if [[ $(database --command 'SELECT count(*) FROM users') == 0 ]]; then
      log "an empty database: adding the admin and the rooms"
      if [[ $environment == staging ]]; then
        compose "$colour" run --rm --no-deps -T seed node dist/seed.js --demo
      else
        compose "$colour" run --rm --no-deps -T seed
      fi
    fi
    # What is left there: the release before the live one, if any.
    compose "$colour" down --remove-orphans 2> /dev/null || true
  fi

  if compose "$colour" up --detach --wait --wait-timeout 60 api web &&
    eventually 30 check "$environment-$colour.localhost" 8080 "$colour"; then
    log "$tag is ready in $colour"
    return
  fi

  log "$tag does not work in $colour: ${problem:-it does not start}"
  # The state of each container, and its last words, unless it is a web server that is fine.
  compose "$colour" ps --all --format '{{.Name}} {{.Service}} {{.Status}}' api web |
    while read -r name service status; do
      echo "$name: $status"
      [[ $service == web && $status == *"(healthy)" ]] || docker logs --tail 15 "$name" 2>&1
    done
  [[ $colour != "$live" ]] || die "$tag is the live release"
  compose "$colour" down --remove-orphans
  die "$tag is removed again, ${live:-nothing} still serves"
}

# point_to <colour>: rename is atomic, so every request sees either the old colour or the new one.
point_to() {
  printf '%s\n' "$1" > "$active.new"
  mv "$active.new" "$active"
}

activate() {
  local live colour host problem=""
  live=$(live_colour)
  load_secrets
  colour=$(colour_of_release)
  [[ -n $colour ]] || die "$tag does not run here; prepare it first"
  host=$(sed -n 's/^PUBLIC_HOST=//p' "env/$environment.env")

  if [[ $colour != "$live" ]]; then
    # It has passed this test already, but maybe minutes ago: the servers take turns.
    eventually 5 check "$environment-$colour.localhost" 8080 "$colour" ||
      die "$tag does not work any more, ${live:-nothing} still serves: $problem"
    point_to "$colour"
  fi
  if ! eventually 5 check "$host" 80 "$colour"; then
    [[ $colour != "$live" ]] || die "$tag is live and does not work: $problem"
    if [[ -n $live ]]; then point_to "$live"; else rm "$active"; fi
    die "$tag failed once it was live, back to ${live:-nothing}: $problem"
  fi
  log "$tag is live in $colour"

  # Only the live release sends notifications.
  compose "$colour" up --detach --wait --wait-timeout 60 --no-recreate worker || die "the worker of $tag does not start"
  compose "$(other "$colour")" rm --stop --force worker > /dev/null 2>&1 || true
}

case $step in
  prepare | activate) "$step" ;;
  *) die "usage: release.sh prepare|activate <environment> <tag>" ;;
esac
