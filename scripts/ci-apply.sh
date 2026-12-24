#!/usr/bin/env bash
# infra.yml after your approval: apply exactly the plan that scripts/ci-plan.sh saved in this run.
#   scripts/ci-apply.sh foundation <sha256 of the plan file>
# The checksum comes through the workflow, not through S3, so a plan file that was swapped in the
# bucket is refused.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform sha256sum

stack=${1:?usage: scripts/ci-apply.sh <foundation|platform> <sha256>}
sha256=${2:?usage: scripts/ci-apply.sh <foundation|platform> <sha256>}
file=infra/terraform/$stack/$stack.tfplan

aws s3 cp --only-show-errors "s3://$(state_bucket)/plans/$GITHUB_RUN_ID/$stack.tfplan" "$file"
sha256sum --check --quiet <<< "$sha256  $file" || die "the saved plan is not the one that was approved"

tf_env "$stack"
tf "$stack" apply -input=false -lock-timeout=5m "$stack.tfplan"
echo "$stack/: the approved plan is applied." >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"
