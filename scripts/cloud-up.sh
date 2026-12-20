#!/usr/bin/env bash
# make cloud-up: build the server from code and wait until Systems Manager can reach it.
# Day 3 adds the configuration (ansible-pull), Day 5 the restore, Day 4 the deploy.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform

start=$(date +%s)
tf_env platform

log "terraform apply on platform/"
tf platform apply -auto-approve -input=false
applied=$(date +%s)

id=$(tf platform output -raw instance_id | tr -d '\r')

# The nightly stop may have stopped a server that was never destroyed: start it again.
state=$(aws_text ec2 describe-instances --instance-ids "$id" --query 'Reservations[0].Instances[0].State.Name')
if [[ $state == stopped ]]; then
  log "$id was stopped (nightly stop?), starting it"
  aws ec2 start-instances --instance-ids "$id" > /dev/null
  aws ec2 wait instance-running --instance-ids "$id"
fi

log "Waiting for $id to register with Systems Manager"
deadline=$(($(date +%s) + 600))
until [[ $(aws_text ssm describe-instance-information --filters "Key=InstanceIds,Values=$id" \
  --query 'InstanceInformationList[0].PingStatus') == Online ]]; do
  (($(date +%s) < deadline)) || die "$id did not reach Systems Manager in 10 minutes; check the console output: aws ec2 get-console-output --instance-id $id --latest"
  sleep 5
done

log "cloud-up done in $(since "$start"): terraform $((applied - start)) s, boot to Systems Manager $(($(date +%s) - applied)) s"
tf platform output
echo
echo "Shell on the server: aws ssm start-session --target $id"
echo "Timing row for docs/evidence/day-2/README.md:"
echo "| $(date +%F) | cloud-up | $((applied - start)) s | $(($(date +%s) - applied)) s | $(($(date +%s) - start)) s |"
