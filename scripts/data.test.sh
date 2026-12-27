#!/usr/bin/env bash
# Tests for what happens to the data: the row counts of cloud-down and cloud-up, the point-in-time
# restore and the new passwords.
#   bash scripts/data.test.sh        (needs Docker)
#
# The database is a real PostgreSQL. AWS is a folder: $WORLD/parameters is Parameter Store, and a
# command for a server runs here, with a psql that finds the database in its container.
set -uo pipefail
cd "$(dirname "$0")/.." || exit
lab=$(mktemp -d)
export WORLD=$lab/world POSTGRES=roombook-data-test-$$
trap 'docker rm --force "$POSTGRES" > /dev/null; rm -rf "$lab"' EXIT
mkdir -p "$lab/bin" "$lab/roombook"

image=$(sed -n 's/^ *image: \(postgres:[^ ]*\)$/\1/p' compose.yaml | head -n 1)
docker run --detach --name "$POSTGRES" --env POSTGRES_PASSWORD=admin --tmpfs /var/lib/postgresql "$image" \
  -c fsync=off > /dev/null || exit

# The copy of a point-in-time restore is a second set of databases in the same PostgreSQL.
cat > "$lab/bin/psql" << 'EOF'
#!/usr/bin/env bash
if [[ $PGHOST == copy ]]; then
  PGDATABASE=copy_$PGDATABASE
  # Both share their roles here. A copy from before a rotation has the first password still.
  if [[ -e $WORLD/rotated ]]; then
    [[ $PGPASSWORD == first ]] || exit 2
    PGPASSWORD=$(cat "$WORLD/rotated")
  fi
fi
exec docker exec --interactive --env PGPASSWORD --env NEW_ROLE_PASSWORD --env "PGUSER=$PGUSER" --env "PGDATABASE=$PGDATABASE" "$POSTGRES" \
  sh -c 'exec psql --host "$(hostname -i)" "$@"' psql "$@"
EOF

cat > "$lab/bin/aws" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
option() { # option <name> <arguments...>: the value after that option, if it is there
  while (($# > 1)); do
    [[ $2 != "$1" ]] || echo "$3"
    set -- "$1" "${@:3}"
  done
}
name=$(option --name "$@")
folder=$WORLD/parameters${name%:*} # one file for each version
case "$1 $2" in
  "sts get-caller-identity") echo 123456789012 ;;
  "configure get") echo "a credential process" ;;
  "s3 cp") echo "the certificate of Cloudflare" ;;
  "autoscaling describe-auto-scaling-groups") cat "$WORLD/servers" ;;
  "ssm put-parameter") mkdir -p "$folder"; option --value "$@" > "$folder/$(($(ls "$folder" | wc -l) + 1))" ;;
  "ssm get-parameter")
    [[ -d $folder ]] || exit 254
    version=$(ls "$folder" | wc -l)
    [[ $name != *:* ]] || version=${name##*:}
    if [[ $(option --query "$@") == Parameter.Version ]]; then echo "$version"; else cat "$folder/$version"; fi
    ;;
  "ssm send-command")
    result=Success
    # /etc/roombook of a server, and the shell that Run Command uses
    option --parameters "$@" | jq --raw-output '.commands[]' > "$WORLD/command.sh"
    # What RDS will have to restore after the drill, in which somebody deletes bookings.
    ! grep --quiet 'server.sh mistake ' "$WORLD/command.sh" || docker exec "$POSTGRES" \
      createdb --username postgres --owner roombook_staging --template roombook_staging copy_roombook_staging
    sh "$WORLD/command.sh" > "$WORLD/out" 2> "$WORLD/err" || result=Failed
    jq --null-input --arg status $result --rawfile out "$WORLD/out" --rawfile err "$WORLD/err" \
      '{Status: $status, StandardOutputContent: $out, StandardErrorContent: $err}' > "$WORLD/answer"
    echo command-1
    ;;
  "ssm get-command-invocation") if [[ $(option --query "$@") == Status ]]; then jq --raw-output .Status "$WORLD/answer"; else cat "$WORLD/answer"; fi ;;
  "rds describe-db-instances")
    [[ $(option --db-instance-identifier "$@") != roombook-restore || -e $WORLD/copy ]] || exit 254
    case $(option --query "$@") in
      *Status*) echo available ;;
      *RestoreTime*) cat "$WORLD/copy" ;;
      *LatestRestorableTime) date -u +%FT%T+00:00 ;;
      *Endpoint.Address) echo copy ;;
      *) echo something ;;
    esac
    ;;
  "rds describe-db-instance-automated-backups") echo 2026-12-01T00:00:00+00:00 ;;
  "rds describe-db-snapshots") cat "$WORLD/snapshot" ;;
  "rds restore-db-instance-to-point-in-time")
    echo "restore to $(option --restore-time "$@")" >> "$WORLD/log"
    option --restore-time "$@" > "$WORLD/copy"
    ;;
  "rds delete-db-instance") rm "$WORLD/copy"; echo "delete $(option --db-instance-identifier "$@")" >> "$WORLD/log" ;;
  "rds wait") ;;
  "elasticache "* | "ec2 "* | "elbv2 "* | "autoscaling "*) ;;
  *) echo "aws $*?" >&2; exit 1 ;;
esac
EOF
cat > "$lab/bin/terraform" << 'EOF'
#!/bin/sh
case "$*" in
  *" show -json") echo '{"values": {"root_module": {"resources": [{"address": "random_id.final_snapshot", "type": "random_id", "name": "final_snapshot", "values": {"hex": "0a1b2c3d"}}]}}}' ;;
  *" apply "*) echo "terraform apply" >> "$WORLD/log" ;;
  *" destroy "*) echo "terraform destroy" >> "$WORLD/log" ;;
esac
EOF
# The registry has every release, signed, and the site answers.
cat > "$lab/bin/curl" << 'EOF'
#!/bin/sh
case "$*" in
  *'--head '*) printf 'HTTP/2 200\r\ndocker-content-digest: sha256:1\r\n' ;;
  *) echo '{"token": "anonymous", "manifests": ["signature"], "commit": "live", "slot": "blue"}' ;;
esac
EOF
printf '#!/bin/sh\n' > "$lab/bin/sleep"
chmod 755 "$lab"/bin/*
export PATH=$lab/bin:$PATH

# This checkout on a laptop of its own, with GitHub in the next folder. A server's settings are in a
# folder here, and what a release or cost-check does is not the question.
mkdir -p "$lab/github/ansible" "$lab/github/infra/terraform/platform"
cp -r scripts deploy "$lab/github/"
echo "AWS_REGION=ap-southeast-1" > "$lab/server.env"
sed -i "s|/etc/roombook/server.env|$lab/server.env|; /^export PATH=/d" "$lab/github/scripts/server.sh" # GitHub's runner has a real aws there
cat > "$lab/github/scripts/release.sh" << 'EOF'
#!/bin/sh
echo "release $*" >> "$WORLD/log"
EOF
printf '#!/bin/sh\n' > "$lab/github/scripts/cost-check.sh"
touch "$lab/github/ansible/server.yml" "$lab/github/infra/terraform/platform/main.tf"
git init --quiet --initial-branch main "$lab/github"
git -C "$lab/github" add --all
git -C "$lab/github" -c user.name=test -c user.email=test@example.com commit --quiet --message live
git clone --quiet "$lab/github" "$lab/laptop"

until docker exec "$POSTGRES" pg_isready --quiet --host 127.0.0.1; do /bin/sleep 0.2; done
admin() { docker exec --interactive "$POSTGRES" psql --username postgres --quiet --tuples-only --no-align --set ON_ERROR_STOP=1 "$@"; }
database=roombook_staging
ask() { admin --dbname "$database" --command "$1"; }
parameters=$WORLD/parameters/roombook
save() { mkdir -p "$parameters/$1" && echo "$2" > "$parameters/$1/$(($(find "$parameters/$1" -type f | wc -l) + 1))"; }
newest() { cat "$parameters/$1/$(find "$parameters/$1" -type f | wc -l)"; }

failed=0 name=""
# Every test starts with a server in service and two databases, made by the real migrations, with two
# rooms and three bookings each.
test_that() {
  name=$1 problems=0
  rm -rf "$WORLD"
  mkdir -p "$WORLD"
  touch "$WORLD/log" "$WORLD/said"
  echo i-1 > "$WORLD/servers"
  echo None > "$WORLD/snapshot"
  save operator/cloudflare-api-token token
  for environment in staging production; do
    save $environment/release sha-0000000000000000000000000000000000000000
    save $environment/database-host main
    save $environment/postgres-password first
    for prefix in copy_ ""; do admin --command "DROP DATABASE IF EXISTS ${prefix}roombook_$environment WITH (FORCE)"; done 2> /dev/null
    admin --command "DROP ROLE IF EXISTS roombook_$environment" 2> /dev/null
    admin --command "CREATE ROLE roombook_$environment LOGIN PASSWORD 'first'"
    admin --command "CREATE DATABASE roombook_$environment OWNER roombook_$environment"
    { echo "SET ROLE roombook_$environment;"; cat backend/migrations/*.sql - << 'SQL'; } | admin --dbname "roombook_$environment"
CREATE TABLE schema_migrations (version text, applied_at timestamptz NOT NULL DEFAULT now());
INSERT INTO schema_migrations (version, applied_at) SELECT v, now() - interval '1 day' FROM unnest('{001,002}'::text[]) v;
INSERT INTO users (email, full_name, password_hash, created_at) VALUES ('an@example.com', 'An', '-', now() - interval '1 day');
INSERT INTO rooms (name, floor, capacity, created_at) SELECT n, 1, 4, now() - interval '1 day' FROM unnest('{Sen,Truc}'::text[]) n;
INSERT INTO bookings (room_id, user_id, title, starts_at, ends_at, created_at)
SELECT 1, 1, 'Meeting, "weekly"' || chr(10) || n, now() + n * interval '1 hour', now() + n * interval '1 hour' + interval '30 minutes', now() - interval '1 day'
FROM generate_series(1, 3) n;
SQL
  done
}
# the copy that RDS would build, from the data of this moment
remember() { admin --command "CREATE DATABASE copy_$database TEMPLATE $database OWNER $database"; }
run() { # run <script> [arguments...]: on the laptop; the exit code goes to $code
  (cd "$lab/laptop" && "scripts/$1" "${@:2}") > "$WORLD/said" 2>&1 < /dev/null
  code=$?
}
expect() { # expect <what> <want> <got>
  [[ $2 == "$3" ]] && return
  printf 'FAIL %s\n  %s\n    want: %s\n    got:  %s\n' "$name" "$1" "$2" "$3"
  problems=1 failed=1
}
says() { expect "it says: $1" 1 "$(grep --count --fixed-strings -- "$1" "$WORLD/said")"; }
done_testing() {
  if ((problems)); then sed 's/^/  | /' "$WORLD/said"; else echo "ok   $name"; fi
}
rows='{"staging":{"bookings":3,"rooms":2,"schema_migrations":2,"users":1},"production":{"bookings":3,"rooms":2,"schema_migrations":2,"users":1}}'

test_that "cloud-down counts the rows, and cloud-up finds them again next to new ones"
run cloud-down.sh
expect "exit code" 0 $code
expect "the story" "terraform destroy" "$(cat "$WORLD/log")"
expect "the rows" "$rows" "$(newest operator/row-counts | jq --compact-output .rows)"
expect "the snapshot they are in" roombook-final-0a1b2c3d "$(newest operator/row-counts | jq --raw-output .snapshot)"
echo roombook-final-0a1b2c3d > "$WORLD/snapshot"
ask "INSERT INTO rooms (name, floor, capacity) VALUES ('Mai', 1, 4)"
run cloud-up.sh
expect "exit code" 0 $code
says "Every table has the rows of the last cloud-down"
done_testing

test_that "cloud-up fails when the restored database lacks a booking"
run cloud-down.sh
echo roombook-final-0a1b2c3d > "$WORLD/snapshot"
ask "DELETE FROM bookings WHERE id = 2"
run cloud-up.sh
expect "exit code" 1 $code
says "the database is not what the last cloud-down left"
done_testing

test_that "cloud-up does not compare with the count of another snapshot"
run cloud-down.sh
echo roombook-final-99999999 > "$WORLD/snapshot"
ask "DELETE FROM bookings WHERE id = 2"
run cloud-up.sh
expect "exit code" 0 $code
says "there is nothing to compare"
done_testing

test_that "without a server cloud-down destroys all the same, and says that nobody counted"
echo None > "$WORLD/servers"
run cloud-down.sh
expect "exit code" 0 $code
expect "the story" "terraform destroy" "$(cat "$WORLD/log")"
says "the rows are not counted"
done_testing

test_that "cloud-down deletes the copy of a restore that broke off, or the subnets could not go"
echo 2026-12-02T00:00:00Z > "$WORLD/copy"
run cloud-down.sh
expect "the story" "delete roombook-restore
terraform destroy" "$(cat "$WORLD/log")"
done_testing

time=$(date -u -d '1 hour ago' +%FT%TZ)
everything="SELECT md5(string_agg(b::text, ';' ORDER BY id)) FROM bookings b"

test_that "a point-in-time restore puts back what was deleted, exactly as it was"
before=$(ask "$everything")
remember
ask "DELETE FROM bookings WHERE id IN (1, 3)"
run restore.sh staging "$time" yes
expect "exit code" 0 $code
expect "the story" "restore to $time
delete roombook-restore" "$(cat "$WORLD/log")"
expect "the bookings" "$before" "$(ask "$everything")"
says "bookings: 2 put back"
done_testing

test_that "a room, a user and their bookings come back together, after a migration too"
remember
ask "DELETE FROM bookings; DELETE FROM rooms WHERE id = 1; DELETE FROM users; ALTER TABLE bookings ADD note text NOT NULL DEFAULT ''"
run restore.sh staging "$time" yes
expect "exit code" 0 $code
expect "rooms, users, bookings" "2|1|3" "$(ask "SELECT (SELECT count(*) FROM rooms), (SELECT count(*) FROM users), (SELECT count(*) FROM bookings)")"
done_testing

test_that "the copy still has the password of its time"
remember
ask "DELETE FROM bookings WHERE id = 2"
save staging/postgres-password second
admin --command "ALTER ROLE $database PASSWORD 'second'"
echo second > "$WORLD/rotated"
run restore.sh staging "$time" yes
expect "exit code" 0 $code
says "bookings: 1 put back"
done_testing

test_that "a booking whose room is taken by now is listed and left out"
remember
ask "DELETE FROM bookings WHERE id IN (1, 2);
  INSERT INTO bookings (room_id, user_id, title, starts_at, ends_at) SELECT 1, 1, 'New', now(), now() + interval '90 minutes'"
run restore.sh staging "$time" yes
expect "exit code" 0 $code
says "bookings: 1 put back"
says "bookings: 1 not put back"
expect "the bookings" "2,3,4" "$(ask "SELECT string_agg(id::text, ',' ORDER BY id) FROM bookings")"
done_testing

test_that "without a yes nothing is written, and the same command goes on with the copy"
remember
ask "DELETE FROM bookings WHERE id = 1"
run restore.sh staging "$time"
expect "exit code" 1 $code
expect "the bookings" 2 "$(ask "SELECT count(*) FROM bookings")"
run restore.sh staging "$time" yes
expect "the bookings" 3 "$(ask "SELECT count(*) FROM bookings")"
expect "the story" "restore to $time
delete roombook-restore" "$(cat "$WORLD/log")"
done_testing

test_that "no restore to a time that the database does not have, or without its time zone"
for wrong in 2026-11-30T00:00:00Z 2099-01-01T00:00:00Z 2026-12-02T10:41:00 yesterday; do
  run restore.sh staging "$wrong" yes
  expect "exit code for $wrong" 1 $code
done
expect "the story" "" "$(cat "$WORLD/log")"
done_testing

test_that "the drill deletes 20 bookings, gets them back and leaves nothing behind"
before=$(ask "$everything")
run drill.sh mistake
expect "exit code" 0 $code
says "bookings: 20 put back"
says "All 20 bookings are back"
expect "the bookings after it" "$before" "$(ask "$everything")"
expect "rooms after it" 2 "$(ask "SELECT count(*) FROM rooms")"
done_testing

# signs_in <password>: does the database take it?
signs_in() { PGHOST=main PGUSER=$database PGDATABASE=$database PGPASSWORD=$1 psql --command 'SELECT' > /dev/null 2>&1 && echo yes || echo no; }

test_that "a new database password, and a release that runs with it"
run rotate.sh database staging
expect "exit code" 0 $code
expect "the old password" no "$(signs_in first)"
expect "the one in Parameter Store" yes "$(signs_in "$(newest staging/postgres-password)")"
expect "the story" "release staging sha-0000000000000000000000000000000000000000" "$(cat "$WORLD/log")"
expect "the password is in no command and no output" 0 "$(cat "$WORLD/said" "$WORLD/command.sh" "$WORLD/out" | grep --count "$(newest staging/postgres-password)")"
done_testing

test_that "a rotation that broke off before the database had the password"
save staging/postgres-password second
run rotate.sh database staging
expect "exit code" 0 $code
expect "the one in Parameter Store" yes "$(signs_in "$(newest staging/postgres-password)")"
done_testing

test_that "when the database takes no new password, Parameter Store gets the old one back"
admin --command "ALTER ROLE $database PASSWORD 'somebody else changed it'"
run rotate.sh database staging
expect "exit code" 1 $code
expect "the one in Parameter Store" first "$(newest staging/postgres-password)"
expect "the story" "" "$(cat "$WORLD/log")"
done_testing

test_that "a new key for logins"
save staging/jwt-secret old
run rotate.sh jwt staging
expect "exit code" 0 $code
expect "its length" 48 "$(newest staging/jwt-secret | tr -d '\n' | wc -c)"
expect "the story" "release staging sha-0000000000000000000000000000000000000000" "$(cat "$WORLD/log")"
done_testing

exit $failed
