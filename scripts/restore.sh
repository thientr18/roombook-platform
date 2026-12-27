#!/usr/bin/env bash
# make restore-point: brings back rows that somebody has deleted (docs/runbooks/point-in-time-restore.md).
#   scripts/restore.sh <staging|production> <time> [yes]
#
# <time> is a moment when they were still there, such as 2026-12-28T10:41:00+07:00. RDS builds a copy
# of the database as it was then. What the copy has and the database has lost goes back, while people
# go on working, and the copy is deleted. It shows what it found and asks before it writes, unless the
# last word is yes. If it breaks off, run the same command again.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws jq

environment=${1-} asked=${2-} sure=${3-}
usage="usage: make restore-point env=staging|production time=2026-12-28T10:41:00+07:00 (with the time zone)"
[[ $environment =~ ^(staging|production)$ && $asked =~ (Z|[+-][0-9]{2}:?[0-9]{2})$ ]] || die "$usage"
time=$(date -u -d "$asked" +%FT%TZ) || die "$usage"
start=$(date +%s)
read -ra ids <<< "$(servers)"
((${#ids[@]})) || die "no server is in service; run make cloud-up first"

query() { aws_text rds describe-db-instances --db-instance-identifier "$1" --query "DBInstances[0].$2"; }

made_for=$(query "$COPY" "TagList[?Key=='RestoreTime'].Value | [0]" 2> /dev/null) || made_for=""
if [[ -n $made_for ]]; then
  [[ $made_for == "$time" ]] || die "there is a copy already, of $made_for. Go on with that time, or delete it:
  aws rds delete-db-instance --db-instance-identifier $COPY --skip-final-snapshot --delete-automated-backups"
  log "Going on with the copy that is there"
else
  # ISO times in UTC sort like text.
  first=$(aws_text rds describe-db-instance-automated-backups --db-instance-identifier "$PROJECT" \
    --query "DBInstanceAutomatedBackups[?Status=='active'] | [0].RestoreWindow.EarliestTime")
  [[ $first != None ]] || die "RDS has not finished its first backup of this session yet; try again in a few minutes"
  first=$(date -u -d "$first" +%FT%TZ)
  [[ ! $time < $first ]] || die "this database can go back to $first at most. Before that: docs/runbooks/snapshot-restore.md"
  # Ten minutes, because the clock of WSL falls behind when the laptop sleeps.
  [[ $time < $(date -u -d '10 minutes' +%FT%TZ) ]] || die "$time has not been yet"
  # RDS ships the log every five minutes, and can go no further than that.
  log "Waiting until RDS can restore $time (up to 5 minutes)"
  until last=$(date -u -d "$(query "$PROJECT" LatestRestorableTime)" +%FT%TZ) && [[ ! $last < $time ]]; do
    (($(date +%s) < start + 1200)) || die "RDS can restore no further than $last"
    sleep 15
  done

  log "Building a copy of the database as it was at $time (10 to 20 minutes). Keep the laptop awake"
  read -ra groups <<< "$(query "$PROJECT" 'VpcSecurityGroups[].VpcSecurityGroupId')"
  aws rds restore-db-instance-to-point-in-time --source-db-instance-identifier "$PROJECT" \
    --target-db-instance-identifier "$COPY" --restore-time "$time" \
    --db-subnet-group-name "$(query "$PROJECT" DBSubnetGroup.DBSubnetGroupName)" \
    --db-parameter-group-name "$(query "$PROJECT" 'DBParameterGroups[0].DBParameterGroupName')" \
    --vpc-security-group-ids "${groups[@]}" --no-multi-az --no-publicly-accessible \
    --tags "Key=Project,Value=$PROJECT" "Key=RestoreTime,Value=$time" > /dev/null
fi
aws rds wait db-instance-available --db-instance-identifier "$COPY"
copy=$(query "$COPY" Endpoint.Address)
log "The copy is there after $(since "$start"). What it has and $environment has lost:"
found=$(on_server "${ids[0]}" put_back "$environment" "$copy") || die "the copy cannot be compared: $found"
echo "$found"

if [[ $found =~ :\ [1-9] ]]; then
  if [[ $sure != yes ]]; then
    read -rp "Put these rows back into $environment? (yes/no) " sure || true
  fi
  [[ $sure == yes ]] || die "nothing has changed. The copy costs 0.03 USD an hour until make cloud-down, or until the same command with yes"
  on_server "${ids[0]}" put_back "$environment" "$copy" yes
  log "Done, $(since "$start") after the start"
else
  log "Nothing is missing. If rows were changed, not deleted, look at an earlier time"
fi
delete_copy
