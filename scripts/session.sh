#!/usr/bin/env bash
# make session: a shell on a server through Session Manager. No SSH and no open port: every
# session is started by an IAM identity, and CloudTrail records who started it.
#   scripts/session.sh              the first server in service
#   scripts/session.sh i-0abc...    that server
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws session-manager-plugin

id=${1:-}
if [[ -z $id ]]; then
  # shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
  id=$(aws_text autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$PROJECT" \
    --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`] | [0].InstanceId')
  [[ -n $id && $id != None ]] || die "no server is in service; run make cloud-up first"
fi
log "Session Manager shell on $id (type exit to leave)"
aws ssm start-session --target "$id"
