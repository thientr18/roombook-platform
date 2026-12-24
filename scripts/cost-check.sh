#!/usr/bin/env bash
# make cost-check: fail if anything that bills by the hour is still there.
# Looks at the whole region, not only at resources tagged Project=roombook: a public IPv4
# address or a volume someone made by hand bills just the same.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws

found=0
check() {
  local what=$1
  shift
  local out
  out=$(aws_text "$@")
  if [[ -n $out && $out != None ]]; then
    printf '\033[31m✗ %s\033[0m\n%s\n' "$what" "$out"
    found=1
  else
    printf '\033[32m✓\033[0m no %s\n' "$what"
  fi
}

log "Billable resources in $AWS_REGION, account $(account_id)"
# shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
check "instances (running or stopped)" ec2 describe-instances \
  --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].[InstanceId,State.Name,InstanceType,Tags[?Key==`Name`]|[0].Value]'
check "EBS volumes" ec2 describe-volumes --query 'Volumes[].[VolumeId,State,Size]'
check "EBS snapshots" ec2 describe-snapshots --owner-ids self --query 'Snapshots[].[SnapshotId,VolumeSize,StartTime]'
check "Elastic IPs" ec2 describe-addresses --query 'Addresses[].[PublicIp,AllocationId]'
check "public IPv4 addresses on network interfaces" ec2 describe-network-interfaces \
  --query 'NetworkInterfaces[?Association.PublicIp].[NetworkInterfaceId,Association.PublicIp,Description]'
check "NAT gateways" ec2 describe-nat-gateways --filter Name=state,Values=pending,available \
  --query 'NatGateways[].[NatGatewayId,State]'
check "load balancers" elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,Type]'
check "RDS databases (running or stopped)" rds describe-db-instances \
  --query 'DBInstances[].[DBInstanceIdentifier,DBInstanceStatus,DBInstanceClass]'
check "ElastiCache nodes" elasticache describe-cache-clusters \
  --query 'CacheClusters[].[CacheClusterId,CacheClusterStatus,CacheNodeType]'
# A group bills nothing itself, but one left behind starts servers again.
check "Auto Scaling groups" autoscaling describe-auto-scaling-groups \
  --query 'AutoScalingGroups[].[AutoScalingGroupName,DesiredCapacity]'

if ((found)); then
  die "something above still costs money every hour"
fi

# Kept on purpose: the final snapshots that the next cloud-up restores the database from.
snapshots=$(aws_text rds describe-db-snapshots --snapshot-type manual \
  --query 'DBSnapshots[].[DBSnapshotIdentifier,AllocatedStorage,SnapshotCreateTime]')
if [[ -n $snapshots ]]; then
  printf '\033[32m✓\033[0m kept: database snapshots\n%s\n' "$snapshots"
fi
log "Nothing billable by the hour is left. Parked: the state and audit buckets, Parameter Store and the database snapshots (a few cents a month)."
