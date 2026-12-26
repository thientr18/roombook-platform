#!/usr/bin/env bash
# Reads from the running environment what docs/evidence/day-2 and day-3 ask for. Changes nothing.
export AWS_PROFILE=${AWS_PROFILE:-roombook} AWS_REGION=ap-southeast-1 AWS_PAGER=
site=rooms-staging.tran-thien.id.vn
t() { aws "$@" --output text; }
title() { printf '\n== %s\n' "$*"; }

date
title "servers: zone, state, health"
t autoscaling describe-auto-scaling-groups --auto-scaling-group-names roombook \
  --query 'AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]'
title "launch to first traffic: start, end"
t autoscaling describe-scaling-activities --auto-scaling-group-name roombook \
  --query 'Activities[].[StartTime,EndTime,StatusCode,Description]'
title "servers replaced after a change in ansible/"
t autoscaling describe-instance-refreshes --auto-scaling-group-name roombook \
  --query 'InstanceRefreshes[].[StartTime,EndTime,Status,PercentageComplete]'
title "metadata service: tokens, hop limit"
t ec2 describe-instances --filters Name=tag:Project,Values=roombook Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].[InstanceId,MetadataOptions.HttpTokens,MetadataOptions.HttpPutResponseHopLimit]'
title "database: Multi-AZ, zone, second zone, public, version"
t rds describe-db-instances --db-instance-identifier roombook \
  --query 'DBInstances[0].[MultiAZ,AvailabilityZone,SecondaryAvailabilityZone,PubliclyAccessible,EngineVersion]'
title "database events, last 3 hours"
t rds describe-events --source-type db-instance --source-identifier roombook --duration 180 --query 'Events[].[Date,Message]'
title "Valkey: failover, Multi-AZ, TLS, disk encryption, password"
t elasticache describe-replication-groups \
  --query 'ReplicationGroups[].[ReplicationGroupId,AutomaticFailover,MultiAZ,TransitEncryptionEnabled,AtRestEncryptionEnabled,AuthTokenEnabled]'

read -r arn dns <<< "$(t elbv2 describe-load-balancers --names roombook --query 'LoadBalancers[0].[LoadBalancerArn,DNSName]')"
title "load balancer: port, protocol, policy, client certificate"
t elbv2 describe-listeners --load-balancer-arn "$arn" --query 'Listeners[].[Port,Protocol,SslPolicy,MutualAuthentication.Mode]'
title "shells on a server: who opened one, and the logs of what was typed"
t cloudtrail lookup-events --lookup-attributes AttributeKey=EventName,AttributeValue=StartSession --max-results 5 \
  --query 'Events[].[EventTime,Username,EventName]'
aws s3 ls "s3://roombook-audit-$(t sts get-caller-identity --query Account)/session-manager/"
title "load balancer, not through Cloudflare (expected: timeout)"
curl -sS -m 10 -o /dev/null -w '%{http_code}\n' "https://$dns" 2>&1
title "a server's ports from the internet (expected: no answer)"
for ip in $(t ec2 describe-instances --filters Name=tag:Project,Values=roombook Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].PublicIpAddress'); do
  for port in 22 80 443; do
    timeout 5 bash -c "exec 3<> /dev/tcp/$ip/$port" 2> /dev/null && echo "$port open" || echo "$port no answer"
  done
done
title "the site through Cloudflare"
curl -sSI "https://$site" | grep -iE '^(HTTP|server|strict|content-security|x-frame)'
for host in rooms-staging rooms; do
  for _ in {1..6}; do curl -sS "https://$host.tran-thien.id.vn/api/version"; echo; done | sort | uniq -c
done

# On both servers, as root, reading only. Your own address goes there to be counted and is not printed.
me=$(curl -4 -sS https://checkip.amazonaws.com)
for _ in {1..10}; do curl -4 -sS -o /dev/null "https://$site/api/version"; done
sleep 2
# shellcheck disable=SC2016 # the servers expand it
on_server='echo "listening:"; ss -Hltn | awk "{print \$4}" | sort -u
echo "live colours: production $(cat /etc/roombook/active/production), staging $(cat /etc/roombook/active/staging)"
docker ps --format "{{.Names}}  {{.Status}}" | sort
n=0; for c in $(docker ps --format "{{.Names}}" | grep "roombook-staging-.*-api-"); do n=$((n + $(docker logs --since 5m "$c" 2>&1 | grep -cF "\"ip\":\"ADDRESS\""))); done
echo "requests in the api log with my own address: $n"
free -m | sed -n 2p; df -h / | tail -1; cloud-init analyze show 2> /dev/null | tail -3'
# shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
read -ra ids <<< "$(t autoscaling describe-auto-scaling-groups --auto-scaling-group-names roombook \
  --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId')"
command=$(t ssm send-command --document-name AWS-RunShellScript --instance-ids "${ids[@]}" --query Command.CommandId \
  --parameters "$(jq -n --arg c "${on_server/ADDRESS/$me}" '{commands: [$c]}')")
for id in "${ids[@]}"; do
  aws ssm wait command-executed --command-id "$command" --instance-id "$id"
  title "on server $id"
  t ssm get-command-invocation --command-id "$command" --instance-id "$id" --query '[StandardOutputContent,StandardErrorContent]'
done
