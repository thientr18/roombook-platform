#!/usr/bin/env bash
# make cloud-up: build the environment from code and wait until every server is in service and
# reachable through Systems Manager. The database comes back from the newest final snapshot.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform openssl

start=$(date +%s)
tf_env platform

# The load balancer accepts nobody but a holder of Cloudflare's client certificate.
bucket=$(state_bucket)
origin_ca=$(aws s3 cp "s3://$bucket/$ORIGIN_CA_KEY" - 2> /dev/null) ||
  die "Cloudflare has no client certificate yet. Run: make origin-cert"
openssl x509 -noout -checkend $((30 * 86400)) <<< "$origin_ca" > /dev/null ||
  warn "Cloudflare's client certificate expires within 30 days, and then the site stops answering. After make cloud-down, run: make origin-cert"

# A session that was never destroyed may have met the nightly stop: RDS stopped, no servers.
# terraform apply brings the servers back; the database has to be started first.
db=$(aws_text rds describe-db-instances --db-instance-identifier "$PROJECT" \
  --query 'DBInstances[0].DBInstanceStatus' 2> /dev/null) || db=none
case $db in
  stopped)
    log "The database was stopped (nightly stop?), starting it"
    aws rds start-db-instance --db-instance-identifier "$PROJECT" > /dev/null
    aws rds wait db-instance-available --db-instance-identifier "$PROJECT"
    ;;
  stopping) die "The database is still stopping; run make cloud-up again in a few minutes" ;;
esac

# Only used when the database is created. On the very first build there is none yet.
snapshot=$(aws_text rds describe-db-snapshots --snapshot-type manual \
  --query "reverse(sort_by(DBSnapshots[?starts_with(DBSnapshotIdentifier, '$PROJECT-final-') && Status=='available'], &SnapshotCreateTime))[0].DBSnapshotIdentifier")
[[ $snapshot == None ]] && snapshot=""
if [[ $db == none ]]; then
  if [[ -n $snapshot ]]; then
    log "The database will be restored from $snapshot"
  else
    warn "No final snapshot yet: the database starts empty"
  fi
fi

log "terraform apply on platform/ (about 25 minutes, most of it RDS and ElastiCache)"
tf platform apply -auto-approve -input=false -var "restore_snapshot=$snapshot"
applied=$(date +%s)

group=$(tf platform output -raw server_group | tr -d '\r')
# shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
read -ra ids <<< "$(aws_text autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$group" \
  --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId')"
[[ ${ids[0]:-None} != None ]] || die "no server of $group is in service; see its activity: aws autoscaling describe-scaling-activities --auto-scaling-group-name $group --max-items 5"

log "Waiting for ${#ids[@]} servers to register with Systems Manager"
deadline=$(($(date +%s) + 600))
for id in "${ids[@]}"; do
  until [[ $(aws_text ssm describe-instance-information --filters "Key=InstanceIds,Values=$id" \
    --query 'InstanceInformationList[0].PingStatus') == Online ]]; do
    (($(date +%s) < deadline)) || die "$id did not reach Systems Manager in 10 minutes; check its console output: aws ec2 get-console-output --instance-id $id --latest"
    sleep 5
  done
  log "$id is online"
done

log "cloud-up done in $(since "$start"): terraform $((applied - start)) s, servers to Systems Manager $(($(date +%s) - applied)) s"
tf platform output
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$group" --output table \
  --query 'AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]'
echo
echo "Shell on a server: make session (or make session id=<instance id>)"
echo "Timing row for docs/evidence/day-2/README.md:"
echo "| $(date +%F) | cloud-up | $((applied - start)) s | $(($(date +%s) - applied)) s | $(($(date +%s) - start)) s |"
