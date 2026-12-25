#!/usr/bin/env bash
# One release on this server: the images, the Compose file, the settings and the script that starts
# them all come from one commit of main.
#
#   deploy.sh <production|staging> <sha-commit> [prepare|activate]     without a step: both
#
# scripts/release.sh calls it on every server through Systems Manager, and start.sh at boot.
set -euo pipefail

environment=${1-} tag=${2-} step=${3-}
[[ $environment =~ ^(production|staging)$ && $tag =~ ^sha-[0-9a-f]{40}$ && $step =~ ^(prepare|activate|)$ ]] || {
  echo "usage: deploy.sh <production|staging> <sha-commit> [prepare|activate]" >&2
  exit 2
}
exec 2>&1                     # one log, in order
export PATH=/usr/local/bin:$PATH # the AWS CLI, whatever the shell of Systems Manager looks for

set -a
# shellcheck source=/dev/null # AWS_REGION, REGISTRY and REPOSITORY, written by Ansible
source /etc/roombook/server.env
set +a

exec 9> "/run/lock/roombook-$environment"
flock 9 # one release at a time in each environment

commit=${tag#sha-}
release=/opt/roombook/releases/$commit
if [[ ! -d $release ]]; then
  clone=/opt/roombook/repository.git
  [[ -d $clone ]] || git init --quiet --bare "$clone"
  git -C "$clone" fetch --quiet "$REPOSITORY" main
  # GitHub hands out every commit it has, those of unmerged pull requests and forks included.
  git -C "$clone" merge-base --is-ancestor "$commit" FETCH_HEAD || {
    echo "error: $commit is not on main"
    exit 1
  }
  rm -rf "$release.new"
  mkdir -p "$release.new"
  git -C "$clone" archive "$commit:deploy" | tar -x -C "$release.new"
  mv "$release.new" "$release"
fi

for step in ${step:-prepare activate}; do
  "$release/release.sh" "$step" "$environment" "$tag"
done
