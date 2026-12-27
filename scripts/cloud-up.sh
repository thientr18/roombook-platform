#!/usr/bin/env bash
# make cloud-up: build the environment from code, with the database from the newest final snapshot,
# and wait until both environments answer through Cloudflare.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform openssl git curl jq

start=$(date +%s)
tf_env platform

# A server gets its configuration from GitHub, and it takes no traffic until production runs. Find
# out now what would keep it from that, not after half an hour.
git fetch --quiet origin
[[ -n $(git branch --remotes --contains "$TF_VAR_server_commit") ]] ||
  die "the last commit of ansible/ is not on GitHub yet; push it"
[[ -z $(git status --porcelain -- ansible) ]] ||
  warn "ansible/ has changes that are not committed: the servers will not have them"
[[ $(parameter "/$PROJECT/production/release") == sha-* ]] ||
  die "production has no release yet. Run: make release env=production"
for environment in staging production; do
  release=$(parameter "/$PROJECT/$environment/release")
  [[ $release == none ]] || signed "$release" ||
    die "the servers would refuse the release of $environment. Run: make release env=staging, then: make release env=production"
done

# The load balancer accepts nobody but a holder of Cloudflare's client certificate.
bucket=$(state_bucket)
origin_ca=$(aws s3 cp "s3://$bucket/$ORIGIN_CA_KEY" - 2> /dev/null) ||
  die "Cloudflare has no client certificate yet. Run: make origin-cert"
openssl x509 -noout -checkend $((30 * 86400)) <<< "$origin_ca" > /dev/null ||
  warn "Cloudflare's client certificate expires within 30 days, and then the site stops answering. After make cloud-down, run: make origin-cert"

# A session that was never destroyed may have met the nightly stop: RDS stopped, no servers.
# terraform apply brings the servers back; the database has to be started first. After a cloud-up
# that broke off, RDS may still be creating it, and Terraform can replace it only when that is done:
# before, there is no final snapshot of it.
db=$(aws_text rds describe-db-instances --db-instance-identifier "$PROJECT" \
  --query 'DBInstances[0].DBInstanceStatus' 2> /dev/null) || db=none
case $db in
  none | available) ;;
  stopping | deleting) die "The database is still $db; run make cloud-up again in a few minutes" ;;
  *)
    if [[ $db == stopped ]]; then
      log "The database was stopped (nightly stop?), starting it"
      aws rds start-db-instance --db-instance-identifier "$PROJECT" > /dev/null
    else
      log "The database is $db, waiting for RDS"
    fi
    aws rds wait db-instance-available --db-instance-identifier "$PROJECT"
    ;;
esac

# Only used when the database is created. On the very first build there is none yet.
snapshot=$(aws_text rds describe-db-snapshots --snapshot-type manual \
  --query "reverse(sort_by(DBSnapshots[?starts_with(DBSnapshotIdentifier, '$PROJECT-final-') && Status=='available'], &SnapshotCreateTime))[0].DBSnapshotIdentifier")
[[ $snapshot == None ]] && snapshot=""

# The servers may create the databases (platform/first-build.tf) until both environments have
# answered once. From then on every snapshot contains them.
databases=/$PROJECT/operator/databases
first_build=true
[[ -n $snapshot && $(parameter "$databases" 2> /dev/null) == created ]] && first_build=false

if [[ $db == none ]]; then
  if [[ -n $snapshot ]]; then
    log "The database will be restored from $snapshot"
  else
    warn "No final snapshot yet: the database starts empty"
  fi
fi

# A run that broke off, because the laptop fell asleep or the login ended, can leave what nobody can
# use. This one builds it again:
# - a cache whose token is not in Parameter Store: only the run that built it knew the token
# - the name of the final snapshot, when a snapshot has it already: after a cloud-down that did not
#   see the end, or when Terraform did not see the end of the database's creation. Then it replaces
#   the database in any case, and that takes the name
state=$(tf platform show -json)
again=$(jq --raw-output --arg taken "${snapshot#"$PROJECT-final-"}" '[.values.root_module.resources[]?] as $built
  | [$built[] | select(.type == "aws_ssm_parameter" and .name == "valkey_auth_token").index] as $tokens
  | $built[]
  | if .address == "aws_db_instance.main" and .tainted then "random_id.final_snapshot"
    elif .address == "random_id.final_snapshot" and .values.hex == $taken then .address
    elif .type == "aws_elasticache_replication_group" and ([.index] - $tokens | length > 0) then .address
    else empty end' <<< "$state" | tr -d '\r')
replace=()
while read -r address; do
  [[ -z $address ]] || replace+=("-replace=$address")
done <<< "$again"
((${#replace[@]} == 0)) || warn "The last run broke off. Building again what it left half done"

log "terraform apply on platform/ (about 22 minutes: RDS and ElastiCache, then the servers' first boot). Keep the laptop awake"
tf platform apply -auto-approve -input=false -var "restore_snapshot=$snapshot" -var "first_build=$first_build" \
  ${replace[@]+"${replace[@]}"}
applied=$(date +%s)

log "Waiting for both environments to answer through Cloudflare"
deadline=$(($(date +%s) + 300))
answered=0
for environment in production staging; do
  if [[ $(parameter "/$PROJECT/$environment/release") == none ]]; then
    warn "$environment has no release yet. Run: make release env=$environment"
    continue
  fi
  url=https://$(sed -n 's/^PUBLIC_HOST=//p' "deploy/env/$environment.env")
  until curl --fail --silent --max-time 10 --output /dev/null "$url/api/readyz"; do
    (($(date +%s) < deadline)) || die "$url does not answer: $(curl --silent --show-error --max-time 10 "$url/api/readyz" 2>&1 | head -c 300)"
    sleep 5
  done
  log "$url runs $(curl --fail --silent --max-time 10 "$url/api/version" | jq --raw-output '"\(.commit) in \(.slot)"')"
  answered=$((answered + 1))
done
((answered < 2)) || aws ssm put-parameter --name "$databases" --type String --overwrite --value created > /dev/null

# The snapshot has to have every row that the last cloud-down counted. What has been booked since is
# newer than that count and does not disturb it.
counted=$(parameter "$ROW_COUNTS" 2> /dev/null) || counted="{}"
if [[ -n $snapshot && $(jq --raw-output .snapshot <<< "$counted") == "$snapshot" ]]; then
  read -ra ids <<< "$(servers)"
  found=$(on_server "${ids[0]}" count "$(jq --raw-output .time <<< "$counted")") || die "the restored rows cannot be counted"
  want=$(jq --compact-output --sort-keys .rows <<< "$counted") have=$(jq --compact-output --sort-keys .rows <<< "$found")
  [[ $have == "$want" ]] || die "the database is not what the last cloud-down left in $snapshot
  then: $want
  now:  $have
See docs/runbooks/snapshot-restore.md"
  log "Every table has the rows of the last cloud-down: $have"
elif [[ -n $snapshot ]]; then
  warn "nobody counted the rows of $snapshot, so there is nothing to compare"
fi

group=$(tf platform output -raw server_group | tr -d '\r')
log "cloud-up done in $(since "$start"): terraform $((applied - start)) s, then $(($(date +%s) - applied)) s until both environments answered"
tf platform output
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$group" --output table \
  --query 'AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]'
echo
echo "Shell on a server: make session (or make session id=<instance id>)"
echo "Timing row for docs/evidence/day-2/README.md:"
echo "| $(date +%F) | cloud-up | $((applied - start)) s | $(($(date +%s) - applied)) s | $(($(date +%s) - start)) s |"
