#!/usr/bin/env bash
# make cloud-down: destroy everything that bills by the hour, then prove it with cost-check.
# RDS takes a final snapshot before it deletes the database; the next cloud-up restores it, and
# compares how many rows each table has with what is counted here.
# foundation/ stays: state, roles, parameters, budget.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform jq

keep=3 # final snapshots: the newest, and two more in case the newest turns out bad
start=$(date +%s)
tf_env platform

# A restore that broke off: the copy uses the subnets, so they could not go.
copy=$(aws_text rds describe-db-instances --db-instance-identifier "$COPY" --query 'DBInstances[0].DBInstanceStatus' 2> /dev/null) || copy=none
if [[ $copy != none ]]; then
  [[ $copy == deleting ]] || delete_copy
  aws rds wait db-instance-deleted --db-instance-identifier "$COPY"
fi

# Without a server, after the nightly stop for example, nobody can ask the database. The snapshot
# comes all the same, and the next cloud-up says that it has nothing to compare.
hex=$(tf platform show -json | jq --raw-output '.values.root_module.resources[]? | select(.address == "random_id.final_snapshot").values.hex' | tr -d '\r')
read -ra ids <<< "$(servers)"
if [[ -n $hex ]] && ((${#ids[@]})) && rows=$(on_server "${ids[0]}" count) &&
  rows=$(jq --compact-output --arg snapshot "$PROJECT-final-$hex" '{$snapshot} + .' <<< "$rows"); then
  aws ssm put-parameter --name "$ROW_COUNTS" --type String --overwrite --value "$rows" > /dev/null
  log "Rows that the next cloud-up has to find: $(jq --compact-output .rows <<< "$rows")"
elif [[ -n $hex ]]; then
  warn "the rows are not counted, so the next cloud-up cannot compare them"
fi

log "terraform destroy on platform/ (about 15 minutes, most of it the final snapshot). Keep the laptop awake"
tf platform destroy -auto-approve -input=false
destroyed=$(date +%s)

# Oldest first. One still being created is not listed, so it is never deleted.
read -ra snapshots <<< "$(aws_text rds describe-db-snapshots --snapshot-type manual \
  --query "sort_by(DBSnapshots[?starts_with(DBSnapshotIdentifier, '$PROJECT-final-') && Status=='available'], &SnapshotCreateTime)[].DBSnapshotIdentifier")"
if ((${#snapshots[@]} > keep)); then
  for old in "${snapshots[@]:0:${#snapshots[@]}-keep}"; do
    log "Deleting the old final snapshot $old"
    aws rds delete-db-snapshot --db-snapshot-identifier "$old" > /dev/null
  done
fi

"$ROOT/scripts/cost-check.sh"

log "cloud-down done in $(since "$start")"
echo "Timing row for docs/evidence/day-2/README.md:"
echo "| $(date +%F) | cloud-down | $((destroyed - start)) s | | $(($(date +%s) - start)) s |"
