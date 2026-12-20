#!/usr/bin/env bash
# make cloud-down: destroy everything that bills by the hour, then prove it with cost-check.
# foundation/ stays: state, roles, backup bucket, parameters, budget.
# Day 5 adds the final backup and row counts before the destroy; Day 6 pauses the checks.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform

start=$(date +%s)
tf_env platform

log "terraform destroy on platform/"
tf platform destroy -auto-approve -input=false
destroyed=$(date +%s)

"$ROOT/scripts/cost-check.sh"

log "cloud-down done in $(since "$start")"
echo "Timing row for docs/evidence/day-2/README.md:"
echo "| $(date +%F) | cloud-down | $((destroyed - start)) s | | $(($(date +%s) - start)) s |"
