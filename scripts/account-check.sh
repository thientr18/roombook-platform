#!/usr/bin/env bash
# make account-check: once, before the first make cloud-up. A new AWS account may not do everything
# yet, and AWS can take days to allow it. Safe to run again.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws

account=$(account_id)
log "Account $account, region $AWS_REGION"
ready=true

# Two servers use 4 vCPUs. While one replaces another there are three, and they need 6.
quota=(--service-code ec2 --quota-code L-1216C47A) # on-demand instances, all the usual families
vcpus=$(aws_text service-quotas get-service-quota "${quota[@]}" --query Quota.Value 2> /dev/null) ||
  vcpus=$(aws_text service-quotas get-aws-default-service-quota "${quota[@]}" --query Quota.Value)
vcpus=${vcpus%.*}
if ((vcpus >= 6)); then
  log "Servers: $vcpus vCPUs, enough"
else
  ((vcpus >= 4)) || ready=false
  # shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
  open=$(aws_text service-quotas list-requested-service-quota-change-history-by-quota "${quota[@]}" \
    --query 'length(RequestedQuotas[?Status==`PENDING` || Status==`CASE_OPENED`])')
  ((open > 0)) || aws service-quotas request-service-quota-increase "${quota[@]}" --desired-value 8 > /dev/null
  warn "servers: $vcpus vCPUs. Two servers use 4, and replacing one needs 6. AWS has been asked for 8, which costs nothing"
fi

# Whether an account may have a load balancer, AWS says only when it tries. So: one in the default
# VPC, deleted at once.
read -ra subnets <<< "$(aws_text ec2 describe-subnets --filters Name=default-for-az,Values=true --query 'Subnets[:2].SubnetId')"
if ((${#subnets[@]} < 2)); then
  warn "load balancers: not tried, because $AWS_REGION has no default VPC"
elif answer=$(aws_text elbv2 create-load-balancer --name "$PROJECT-account-check" --subnets "${subnets[@]}" \
  --query 'LoadBalancers[0].LoadBalancerArn' 2>&1); then
  aws elbv2 delete-load-balancer --load-balancer-arn "$answer" ||
    die "$PROJECT-account-check is still there and bills by the hour: delete it (EC2 console, Load Balancers)"
  log "Load balancers: allowed"
else
  ready=false
  warn "load balancers: ${answer##*operation: }"
fi

# These services work through a role that AWS makes when an account first uses them, and the first
# database can fail because its role is a moment too late.
for service in autoscaling elasticloadbalancing rds elasticache; do
  aws iam create-service-linked-role --aws-service-name "$service.amazonaws.com" > /dev/null 2>&1 || true # it exists
done

$ready || die "not yet. Run make account-check again when AWS has answered (docs/cloud.md, Troubleshooting)"
log "This account is ready for make cloud-up"
