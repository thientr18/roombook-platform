#!/usr/bin/env bash
# make release: run a release in one environment, on every server. release.yml runs the same after
# every merge: staging at once, production after your approval.
#   scripts/release.sh staging                    the newest release of main
#   scripts/release.sh production                 the one that staging runs
#   scripts/release.sh production sha-<commit>    that one; an older one is a rollback
#
#   1. prepare, on all servers at once: the release starts beside the live one and is tested
#   2. activate, one server after the other: the traffic goes to it
#   3. the public address must answer with it and pass the smoke test (tests/k6/smoke.js), or
#      every server goes back to the release before
#
# So a page from one server always finds its script on the other one. While the environment is
# parked nothing runs yet: the release is saved, and the next make cloud-up starts with it.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws curl git jq

environment=${1-} tag=${2-}
[[ $environment == staging || $environment == production ]] || die "usage: scripts/release.sh <staging|production> [sha-<commit>]"
git fetch --quiet origin main
if [[ -z $tag && $environment == production ]]; then
  tag=$(parameter "/$PROJECT/staging/release")
  [[ $tag != none ]] || die "staging has no release yet. Run: make release env=staging"
elif [[ -z $tag ]]; then
  tag=sha-$(git log -1 --first-parent --format=%H FETCH_HEAD -- "${RELEASE_PATHS[@]}")
fi
[[ $tag =~ ^sha-[0-9a-f]{40}$ ]] || die "$tag is not a release: sha- and the full commit ID"

name=/$PROJECT/$environment/release
previous=$(parameter "$name") || die "$name does not exist; run make bootstrap"
save() { aws ssm put-parameter --name "$name" --type String --overwrite --value "$1" > /dev/null; }

# An older run of release.yml can be started again, or approved late. It must not take back what
# has come after it: going back is something you ask for.
if [[ -n ${GITHUB_ACTIONS-} && $previous == sha-* ]] && ! git merge-base --is-ancestor "${previous#sha-}" "${tag#sha-}"; then
  die "$environment has $previous, which is newer. To go back all the same: make release env=$environment tag=$tag"
fi
signed "$tag" || die "the servers would refuse $tag"

# What happened, for you and for the page of the run in GitHub Actions.
report() {
  log "$*"
  [[ -z ${GITHUB_STEP_SUMMARY-} ]] || echo "$*" >> "$GITHUB_STEP_SUMMARY"
}
# output <name> <value>: for the steps and jobs that come after this one
output() { [[ -z ${GITHUB_OUTPUT-} ]] || echo "$1=$2" >> "$GITHUB_OUTPUT"; }

running() {
  aws_text ec2 describe-instances --query 'Reservations[].Instances[].InstanceId' --filters \
    "Name=tag:Project,Values=$PROJECT" Name=tag:Role,Values=app-server Name=instance-state-name,Values=running
}
# reachable <instance ID...>: those that Systems Manager reaches. One that is still booting counts:
# the command waits there until its first boot is over (foundation/deploy.tf).
reachable() {
  local IFS=,
  aws_text ssm describe-instance-information --filters "Key=InstanceIds,Values=$*" \
    --query "InstanceInformationList[?PingStatus=='Online'].InstanceId"
}

# on_servers <prepare|activate> <tag> <how many at once> <instance ID...>
on_servers() {
  local step=$1 release=$2 at_once=$3 command id answer done="" status=Pending at_work=false
  shift 3
  log "$step $release on $*"
  command=$(aws_text ssm send-command --document-name "$PROJECT-deploy-$environment" --instance-ids "$@" \
    --parameters "Tag=$release,Step=$step" --max-concurrency "$at_once" --max-errors 0 \
    --output-s3-bucket-name "$PROJECT-audit-$(account_id)" --output-s3-key-prefix run-command \
    --query Command.CommandId) || return 1
  # No answer, because the connection broke for example, is not a failed release: ask again.
  # The command has failed as soon as one server has, while the others are still at work.
  while $at_work || [[ $status =~ ^(|None|Pending|InProgress)$ ]]; do
    sleep 3
    status=$(aws_text ssm list-commands --command-id "$command" --query 'Commands[0].Status') || status=""
    at_work=false
    for id in "$@"; do
      [[ $done != *"$id"* ]] || continue
      answer=$(aws ssm get-command-invocation --command-id "$command" --instance-id "$id" --output json 2> /dev/null) || continue
      case $(jq --raw-output '"\(.Status) \(.StatusDetails)"' <<< "$answer") in
        Pending* | Delayed* | *Terminated) ;; # it has not got the command, yet or at all
        InProgress*) at_work=true ;;
        *)
          printf -- '--- %s\n%s\n' "$id" "$(jq --raw-output .StandardOutputContent <<< "$answer")"
          done+=" $id"
          ;;
      esac
    done
  done
  for id in "$@"; do
    [[ $done == *"$id"* ]] || echo "--- $id: not started"
  done
  [[ $status == Success ]]
}

host=$(sed -n 's/^PUBLIC_HOST=//p' "deploy/env/$environment.env")

# Ten visits, each on a new connection, so that both servers get some.
public() {
  local answer
  for _ in {1..10}; do
    answer=$(curl --fail --silent --show-error --max-time 10 "https://$host/api/version") || answer="{}"
    if [[ $(jq --raw-output .commit <<< "$answer") != "${tag#sha-}" ]]; then
      warn "https://$host answers $answer"
      return 1
    fi
  done
  log "https://$host runs $tag"
}

# k6 is a container (compose.yaml). A release must also be possible where Docker does not run.
with_k6=true
docker info > /dev/null 2>&1 || with_k6=false
export COMPOSE_PROGRESS=quiet

# The release's own smoke test, so that an older one is not asked for what came later.
smoke() {
  if ! $with_k6; then
    warn "Docker does not run here, so there is no smoke test"
    return
  fi
  git show "${tag#sha-}:tests/k6/smoke.js" |
    docker compose run --rm --no-TTY k6 --env "URL=https://$host" --env "COMMIT=${tag#sha-}" -
}

# Visitors who keep clicking while the servers take the release (tests/k6/visitors.js), to see how
# many of their requests fail.
visitors="" requests=""
visitors_come() {
  $with_k6 && [[ $previous == sha-* ]] || return 0
  visitors=$(docker compose run --detach k6 --env "URL=https://$host" /tests/visitors.js) || visitors=""
}
visitors_leave() {
  [[ -n $visitors ]] || return 0
  docker stop "$visitors" > /dev/null
  requests=" Meanwhile: $(docker logs "$visitors" 2> /dev/null | tail -n 1)."
  docker rm "$visitors" > /dev/null
  visitors=""
}
trap visitors_leave EXIT

ready=()
while true; do
  ids=$(running)
  read -ra servers <<< "$ids"
  ((${#servers[@]} > 0)) || break
  online=$(reachable "${servers[@]}")
  new=()
  for id in $online; do
    [[ " ${ready[*]-} " == *" $id "* ]] || new+=("$id")
  done
  ((${#new[@]} > 0)) || break

  ((${#ready[@]} > 0)) || visitors_come
  if ! on_servers prepare "$tag" 100% "${new[@]}"; then
    visitors_leave
    report "$environment stays as it is: $tag is not ready on every server.$requests"
    exit 1
  fi
  ready+=("${new[@]}")
  if ! on_servers activate "$tag" 1 "${new[@]}" || ! public || ! smoke; then
    [[ $previous == sha-* && $previous != "$tag" ]] || die "$tag failed, and there is no release before it"
    warn "$tag failed: back to $previous on every server"
    failed=$(date +%s)
    save "$previous"
    on_servers activate "$previous" 100% "${ready[@]}" || die "not every server is back on $previous"
    visitors_leave
    report "$environment does not run $tag: it failed, and $(since "$failed") later every server was back on $previous.$requests"
    exit 1
  fi
  # A server that boots from here on starts with it. One that began before that shows up in the
  # next round.
  save "$tag"
done
visitors_leave

output previous "$previous"
if ((${#ready[@]} > 0)); then
  output live true
  report "$environment runs $tag on ${#ready[@]} servers, $(since "$(git log -1 --format=%ct "${tag#sha-}")") after its merge.$requests"
else
  ((${#servers[@]} == 0)) || die "Systems Manager does not reach ${servers[*]} (yet); try again in a minute"
  save "$tag"
  output live false
  report "$environment is parked: the next make cloud-up starts it with $tag"
fi
