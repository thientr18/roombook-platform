#!/usr/bin/env bash
# Run Terraform on one stack with the right backend and inputs, from a laptop or from CI.
#   scripts/tf.sh foundation plan
#   scripts/tf.sh platform output
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"

[[ $# -ge 2 ]] || die "usage: scripts/tf.sh <foundation|platform> <terraform arguments...>"
require aws terraform
stack=$1
shift
tf_env "$stack"
tf "$stack" "$@"
