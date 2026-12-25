#!/usr/bin/env bash
# make release: run a release in one environment, on every server.
#   scripts/release.sh staging                    the newest release of main
#   scripts/release.sh production                 the one that staging runs
#   scripts/release.sh production sha-<commit>    that one; an older one is a rollback
#
#   1. prepare, on all servers at once: the release starts beside the live one and is tested
#   2. activate, one server after the other: the traffic goes to it
#   3. the public address must answer with it, or every server goes back to the release before
#
# So a page from one server always finds its script on the other one. While the environment is
# parked nothing runs yet: the release is saved, and the next make cloud-up starts with it.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws curl git jq

environment=${1-} tag=${2-}
[[ $environment == staging || $environment == production ]] || die "usage: scripts/release.sh <staging|production> [sha-<commit>]"
if [[ -z $tag && $environment == production ]]; then
  tag=$(parameter "/$PROJECT/staging/release")
  [[ $tag != none ]] || die "staging has no release yet. Run: make release env=staging"
elif [[ -z $tag ]]; then
  git fetch --quiet origin main
  # The same paths as release.yml: the last merge that it built images for.
  tag=sha-$(git log -1 --first-parent --format=%H FETCH_HEAD -- backend frontend deploy .github/workflows/release.yml)
fi
[[ $tag =~ ^sha-[0-9a-f]{40}$ ]] || die "$tag is not a release: sha- and the full commit ID"

name=/$PROJECT/$environment/release
previous=$(parameter "$name") || die "$name does not exist; run make bootstrap"
save() { aws ssm put-parameter --name "$name" --type String --overwrite --value "$1" > /dev/null; }

# Asked without a password, like the servers do: a package that is still private fails here too.
published() {
  local token
  token=$(curl --fail --silent "https://ghcr.io/token?scope=repository:$1:pull" | jq --raw-output .token) &&
    curl --fail --silent --output /dev/null --header "Authorization: Bearer $token" \
      --header "Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json" \
      "https://ghcr.io/v2/$1/manifests/$tag"
}
for image in roombook-backend roombook-web; do
  published "thientr18/$image" || die "ghcr.io/thientr18/$image:$tag is not there, or the package is private; see the run of release.yml"
done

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
  local step=$1 release=$2 at_once=$3 command status id
  shift 3
  log "$step $release on $*"
  command=$(aws_text ssm send-command --document-name "$PROJECT-deploy-$environment" --instance-ids "$@" \
    --parameters "Tag=$release,Step=$step" --max-concurrency "$at_once" --max-errors 0 \
    --output-s3-bucket-name "$PROJECT-audit-$(account_id)" --output-s3-key-prefix run-command \
    --query Command.CommandId) || return 1
  # No answer, because the connection broke for example, is not a failed release: ask again.
  status=""
  while [[ $status =~ ^(|None|Pending|InProgress)$ ]]; do
    sleep 3
    status=$(aws_text ssm list-commands --command-id "$command" --query 'Commands[0].Status') || status=""
  done
  for id in "$@"; do
    echo "--- $id"
    aws_text ssm get-command-invocation --command-id "$command" --instance-id "$id" \
      --query StandardOutputContent 2> /dev/null || echo "not started"
  done
  [[ $status == Success ]]
}

# Ten visits, each on a new connection, so that both servers get some.
public() {
  local host answer
  host=$(sed -n 's/^PUBLIC_HOST=//p' "deploy/env/$environment.env")
  for _ in {1..10}; do
    answer=$(curl --fail --silent --show-error --max-time 10 "https://$host/api/version") || answer="{}"
    if [[ $(jq --raw-output .commit <<< "$answer") != "${tag#sha-}" ]]; then
      warn "https://$host answers $answer"
      return 1
    fi
  done
  log "https://$host runs $tag"
}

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

  on_servers prepare "$tag" 100% "${new[@]}" || die "$tag is not ready on every server. Nothing has changed for the visitors"
  ready+=("${new[@]}")
  if ! on_servers activate "$tag" 1 "${new[@]}" || ! public; then
    [[ $previous == sha-* && $previous != "$tag" ]] || die "$tag failed, and there is no release before it"
    warn "$tag failed: back to $previous on every server"
    save "$previous"
    on_servers activate "$previous" 100% "${ready[@]}" || die "not every server is back on $previous"
    exit 1
  fi
  # A server that boots from here on starts with it. One that began before that shows up in the
  # next round.
  save "$tag"
done

if ((${#ready[@]} == 0)); then
  ((${#servers[@]} == 0)) || die "Systems Manager does not reach ${servers[*]} (yet); try again in a minute"
  save "$tag"
  log "No servers: $environment starts with $tag at the next make cloud-up"
fi
