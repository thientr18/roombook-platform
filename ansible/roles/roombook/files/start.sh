#!/usr/bin/env bash
# At every boot (roombook.service): run the release that each environment should have. It fails when
# production does not run, and then the server never takes traffic.
set -euo pipefail

set -a
# shellcheck source=/dev/null
source /etc/roombook/server.env
set +a

run() {
  local tag
  tag=$(aws ssm get-parameter --name "/roombook/$1/release" --query Parameter.Value --output text)
  if [[ $tag == none ]]; then
    echo "$1 has no release yet (make release)"
    return 1
  fi
  /opt/roombook/deploy.sh "$1" "$tag"
}

run production
# Staging shares the server, but it must not keep production from getting one.
run staging || echo "warning: staging does not run on this server"
