#!/usr/bin/env bash
# infra.yml on main: plan one stack, show the plan in the run's summary and save the plan file for
# the apply job, which runs only after your approval (scripts/ci-apply.sh).
#   scripts/ci-plan.sh foundation
# The file goes to the state bucket, not to a workflow artifact: anyone can download the artifacts
# of a public repository, and a plan file holds values that its text hides.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform jq sha256sum

stack=${1:?usage: scripts/ci-plan.sh <foundation|platform>}
summary=${GITHUB_STEP_SUMMARY:-/dev/stdout}
output=${GITHUB_OUTPUT:-/dev/stdout}
tf_env "$stack"

if [[ $stack == platform && -z $(tf platform state list) ]]; then
  echo "platform/ is parked: nothing to plan. The next make cloud-up builds it from this commit." | tee -a "$summary"
  exit 0
fi

code=0
tf "$stack" plan -input=false -no-color -lock-timeout=5m -detailed-exitcode -out="$stack.tfplan" || code=$?
case $code in # -detailed-exitcode: 0 no changes, 1 error, 2 changes
  0)
    echo "$stack/: no changes." | tee -a "$summary"
    exit 0
    ;;
  2) ;;
  *) exit "$code" ;;
esac

# The boundary keeps these out of the apply role's reach (foundation/boundary.tf), so the apply
# would stop halfway. Say so now instead.
guarded=$(tf "$stack" show -json "$stack.tfplan" | jq -r '
  .resource_changes[]
  | select(.change.actions != ["no-op"] and .change.actions != ["read"])
  | .address
  | select(test("^aws_(iam_[a-z_]+\\.(github|boundary)|cloudtrail\\.|s3_bucket[a-z_]*\\.audit)"))')

{
  echo "### terraform plan: \`$stack\`"
  echo
  if [[ -n $guarded ]]; then
    echo "**Nothing will be applied from here.** This plan changes what CI may not change; run \`make foundation-apply\` on your laptop:"
    echo
    while read -r address; do echo "- \`$address\`"; done <<< "$guarded"
    echo
  fi
  echo '```'
  tf "$stack" show -no-color "$stack.tfplan"
  echo '```'
} >> "$summary"

if [[ -n $guarded ]]; then
  echo "::warning title=Apply $stack/ from your laptop::This plan changes the GitHub roles, the boundary or the audit trail. Run make foundation-apply."
  exit 0
fi

file=infra/terraform/$stack/$stack.tfplan
aws s3 cp --only-show-errors "$file" "s3://$(state_bucket)/plans/$GITHUB_RUN_ID/$stack.tfplan"
echo "sha256=$(sha256sum "$file" | cut -d' ' -f1)" >> "$output"
