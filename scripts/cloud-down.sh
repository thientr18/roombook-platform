#!/usr/bin/env bash
# make cloud-down: destroy everything that bills by the hour, then prove it with cost-check.
# RDS takes a final snapshot before it deletes the database; the next cloud-up restores it.
# foundation/ stays: state, roles, parameters, budget.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform

keep=3 # final snapshots: the newest, and two more in case the newest turns out bad
start=$(date +%s)
tf_env platform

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
