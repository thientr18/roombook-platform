#!/usr/bin/env bash
# make evidence: what docs/evidence claims about AWS, read from the running environment.
# Changes nothing.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws curl jq
set +e # an answer that is missing must not hide the next ones

title() { printf '\n== %s\n' "$*"; }
host() { sed -n 's/^PUBLIC_HOST=//p' "deploy/env/$1.env"; }
in_zones='AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]'

servers=$(aws_text autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$PROJECT" --query "$in_zones")
read -ra ids <<< "$(awk '$3 == "InService" { print $1 }' <<< "$servers" | xargs)"
((${#ids[@]})) || die "no server is in service; run make cloud-up first"

date
title "servers: zone, state, health"
echo "$servers"
title "launch to first traffic: start, end"
aws_text autoscaling describe-scaling-activities --auto-scaling-group-name "$PROJECT" \
  --query 'Activities[].[StartTime,EndTime,StatusCode,Description]'
title "servers replaced after a change in ansible/"
aws_text autoscaling describe-instance-refreshes --auto-scaling-group-name "$PROJECT" \
  --query 'InstanceRefreshes[].[StartTime,EndTime,Status,PercentageComplete]'
title "metadata service: tokens, hop limit"
aws_text ec2 describe-instances --instance-ids "${ids[@]}" \
  --query 'Reservations[].Instances[].[InstanceId,MetadataOptions.HttpTokens,MetadataOptions.HttpPutResponseHopLimit]'
title "database: Multi-AZ, zone, second zone, public, version"
aws_text rds describe-db-instances --db-instance-identifier "$PROJECT" \
  --query 'DBInstances[0].[MultiAZ,AvailabilityZone,SecondaryAvailabilityZone,PubliclyAccessible,EngineVersion]'
title "database events, last 3 hours"
aws_text rds describe-events --source-type db-instance --source-identifier "$PROJECT" --duration 180 --query 'Events[].[Date,Message]'
title "Valkey: failover, Multi-AZ, TLS, disk encryption, password"
aws_text elasticache describe-replication-groups \
  --query 'ReplicationGroups[].[ReplicationGroupId,AutomaticFailover,MultiAZ,TransitEncryptionEnabled,AtRestEncryptionEnabled,AuthTokenEnabled]'

read -r arn dns <<< "$(aws_text elbv2 describe-load-balancers --names "$PROJECT" --query 'LoadBalancers[0].[LoadBalancerArn,DNSName]')"
title "load balancer: port, protocol, policy, client certificate"
aws_text elbv2 describe-listeners --load-balancer-arn "$arn" --query 'Listeners[].[Port,Protocol,SslPolicy,MutualAuthentication.Mode]'
title "load balancer, not through Cloudflare (expected: timeout)"
curl --silent --show-error --max-time 10 --output /dev/null --write-out '%{http_code}\n' "https://$dns" 2>&1
title "a server's ports from the internet (expected: no answer)"
for ip in $(aws_text ec2 describe-instances --instance-ids "${ids[@]}" --query 'Reservations[].Instances[].PublicIpAddress'); do
  for port in 22 80 443; do
    timeout 5 bash -c "exec 3<> /dev/tcp/$ip/$port" 2> /dev/null && echo "$port open" || echo "$port no answer"
  done
done
title "shells on a server: who opened one, and the logs of what was typed"
aws_text cloudtrail lookup-events --lookup-attributes AttributeKey=EventName,AttributeValue=StartSession --max-results 5 \
  --query 'Events[].[EventTime,Username,EventName]'
aws s3 ls "s3://$PROJECT-audit-$(account_id)/session-manager/"

title "the site through Cloudflare"
curl --silent --show-error --head "https://$(host staging)" | grep -iE '^(HTTP|server|strict|content-security|x-frame)'
for environment in staging production; do
  for _ in {1..6}; do curl --silent --show-error "https://$(host "$environment")/api/version"; echo; done | sort | uniq -c
done

# On every server, as root, reading only. Your own address goes there to be counted and is not printed.
me=$(curl --ipv4 --silent --show-error https://checkip.amazonaws.com)
for _ in {1..10}; do curl --ipv4 --silent --show-error --output /dev/null "https://$(host staging)/api/version"; done
sleep 2
# shellcheck disable=SC2016 # the servers expand it
on_server='echo "listening:"; ss -Hltn | awk "{print \$4}" | sort -u
echo "live colours: production $(cat /etc/roombook/active/production), staging $(cat /etc/roombook/active/staging)"
docker ps --format "{{.Names}}  {{.Status}}" | sort
n=0; for c in $(docker ps --format "{{.Names}}" | grep "roombook-staging-.*-api-"); do n=$((n + $(docker logs --since 5m "$c" 2>&1 | grep -cF "\"ip\":\"ADDRESS\""))); done
echo "requests in the api log with my own address: $n"
free -m | sed -n 2p; df -h / | tail -1; cloud-init analyze show 2> /dev/null | tail -3'
command=$(aws_text ssm send-command --document-name AWS-RunShellScript --instance-ids "${ids[@]}" --query Command.CommandId \
  --parameters "$(jq --null-input --arg script "${on_server/ADDRESS/$me}" '{commands: [$script]}')")
for id in "${ids[@]}"; do
  aws ssm wait command-executed --command-id "$command" --instance-id "$id"
  title "on server $id"
  aws_text ssm get-command-invocation --command-id "$command" --instance-id "$id" --query '[StandardOutputContent,StandardErrorContent]'
done
