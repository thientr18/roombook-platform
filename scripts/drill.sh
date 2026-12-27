#!/usr/bin/env bash
# make drill: something fails on purpose while people use RoomBook, and this says what they noticed.
#   scripts/drill.sh database [environment]   RDS fails over to the other zone (staging)
#   scripts/drill.sh cache                    Valkey fails over to its replica (production: staging has none)
#   scripts/drill.sh mistake [environment]    somebody deletes bookings; point-in-time restore (staging)
#
# The people are k6 (tests/k6/drill.js). They book a room that exists for the drill only and is gone
# after it. Staging and production share the database, so both of them feel its failover.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws docker jq

what=${1-} environment=${2-}
case $what in
  database | mistake) environment=${environment:-staging} ;;
  cache) environment=${environment:-production} ;;
esac
[[ $what =~ ^(database|cache|mistake)$ && $environment =~ ^(staging|production)$ ]] ||
  die "usage: make drill what=database|cache|mistake [env=staging|production]"
[[ $what != cache || $environment == production ]] || die "the cache of staging is a single node: nothing to fail over to"

read -ra ids <<< "$(servers)"
((${#ids[@]})) || die "no server is in service; run make cloud-up first"
room="Drill $(date -u '+%F %T')"

k6=""
clean_up() {
  if [[ -n $k6 ]]; then
    docker stop "$k6" > /dev/null || true
    docker rm "$k6" > /dev/null || true
  fi
  on_server "${ids[0]}" clean_up "$environment" "$room" || warn "the room \"$room\" is still there; close it as the admin"
}

if [[ $what == mistake ]]; then
  trap clean_up EXIT
  log "20 bookings in the room \"$room\", and then somebody deletes them"
  on_server "${ids[0]}" meetings "$environment" "$room"
  sleep 10
  moment=$(on_server "${ids[0]}" mistake "$environment" "$room")
  start=$(date +%s)
  log "They were there until $moment"
  scripts/restore.sh "$environment" "$moment" yes
  left=$(on_server "${ids[0]}" missing "$environment" "$room" 0 | sed -n 's/^saved //p')
  [[ $left == 20 ]] || die "$left of 20 bookings are back"
  log "All 20 bookings are back, $(since "$start") after they were deleted"
  echo "Row for docs/evidence/day-5/README.md:"
  echo "| $(date +%F) | $environment | 20 deleted, $left back | $(since "$start") |"
  exit
fi

docker info > /dev/null 2>&1 || die "Docker does not run, and k6 needs it (Windows: Docker Desktop, Settings, Resources, WSL integration)"
events() { # what AWS says about it, with its own times
  if [[ $what == database ]]; then
    aws_text rds describe-events --source-type db-instance --source-identifier "$PROJECT" --duration 15 --query 'Events[].[Date,Message]'
  else
    aws_text elasticache describe-events --duration 15 --query 'Events[].[Date,SourceIdentifier,Message]'
  fi
}
primary() { # the zone or the node that has the primary now
  if [[ $what == database ]]; then
    aws_text rds describe-db-instances --db-instance-identifier "$PROJECT" --query 'DBInstances[0].AvailabilityZone'
  else
    # shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
    aws_text elasticache describe-replication-groups --replication-group-id "$PROJECT-$environment" \
      --query 'ReplicationGroups[0].NodeGroups[0].NodeGroupMembers[?CurrentRole==`primary`].CacheClusterId'
  fi
}
# RDS says when a failover is over; its answer to where the primary is can lag minutes behind.
finished() { # how many failovers of the last hour are over
  aws_text rds describe-events --source-type db-instance --source-identifier "$PROJECT" --duration 60 \
    --query "length(Events[?contains(Message, 'failover completed')])"
}
before=$(primary) finished_before=0 node_group=""
if [[ $what == database ]]; then
  finished_before=$(finished)
else
  node_group=$(aws_text elasticache describe-replication-groups --replication-group-id "$PROJECT-$environment" \
    --query 'ReplicationGroups[0].NodeGroups[0].NodeGroupId')
fi
over() {
  if [[ $what == database ]]; then
    (($(finished) > finished_before))
  else
    after=$(primary) && [[ -n $after && $after != "$before" ]]
  fi
}

ADMIN_PASSWORD=$(parameter "/$PROJECT/$environment/admin-password")
export ADMIN_PASSWORD COMPOSE_PROGRESS=quiet
setting() { sed -n "s/^$1=//p" "deploy/env/$environment.env"; }
trap clean_up EXIT
# The password goes there by name only: ps and this script's output do not show it.
k6=$(docker compose run --detach --env ADMIN_PASSWORD k6 --log-format raw --env "URL=https://$(setting PUBLIC_HOST)" \
  --env "ADMIN_EMAIL=$(setting ADMIN_EMAIL)" --env "ROOM=$room" /tests/drill.js)
said() { docker logs "$k6" 2>&1 | grep -E '^[0-9]{13} (page|schedule|login|booking) (ok|failed) ' || true; }

log "People use $environment for 20 seconds, before anything happens"
sleep 20
[[ $(docker inspect --format '{{.State.Running}}' "$k6") == true ]] || die "k6 has stopped: $(docker logs "$k6" 2>&1 | tail -n 5)"
[[ -n $(said) && $(said) != *" failed "* ]] || die "$environment does not work even before the drill: $(said | grep ' failed ' | tail -n 5)"

since=$(date -u +%FT%TZ) begin=$(date +%s%3N)
if [[ $what == database ]]; then
  aws rds reboot-db-instance --db-instance-identifier "$PROJECT" --force-failover > /dev/null
else
  aws elasticache test-failover --replication-group-id "$PROJECT-$environment" --node-group-id "$node_group" > /dev/null
fi
log "The $what fails over (primary: $before). This takes a few minutes"

# Over when there is a new primary and nothing has failed for half a minute.
deadline=$((SECONDS + 900))
while sleep 5; do
  if ((SECONDS > deadline)); then
    warn "it is not over after 15 minutes; this is how far it got"
    break
  fi
  over || continue
  quiet=$(said | awk -v now="$(date +%s%3N)" -v begin="$begin" '
    BEGIN { last = begin } $3 == "failed" { last = $1 + $5 } END { print (now - last > 30000 ? "yes" : "no") }')
  [[ $quiet == no ]] || break
done
docker stop "$k6" > /dev/null
lines=$(said)

log "Primary: $before, now $(primary)"
events || true
echo
echo "$(date -u +%F), $what failover, seen in $environment. Seconds count from the command to AWS."
echo
echo "| Requests | All | Failed | First failure | Last failure answered | Slowest answer that was right |"
echo "| --- | --- | --- | --- | --- | --- |"
for kind in page schedule login booking; do
  awk -v kind=$kind -v begin="$begin" '
    function seconds(ms) { return sprintf("%.0f s", ms / 1000) }
    $2 == kind { all++ }
    $2 == kind && $3 == "failed" { failed++; if (!first) first = $1; if ($1 + $5 > last) last = $1 + $5 }
    $2 == kind && $3 == "ok" && $5 > slowest { slowest = $5 }
    END { printf "| %s | %d | %d | %s | %s | %d ms |\n", kind, all, failed,
          failed ? seconds(first - begin) : "", failed ? seconds(last - begin) : "", slowest }' <<< "$lines"
done
echo
awk -v begin="$begin" '$2 == "booking" && $3 == "failed" { back = ""; seen = 1 } $2 == "booking" && $3 == "ok" && !back { back = $1 }
  END { if (seen) printf "Bookings worked again after %.0f s.\n", (back - begin) / 1000; else print "No booking failed." }' <<< "$lines"

confirmed=$(awk '$2 == "booking" && $3 == "ok" { print $6 }' <<< "$lines" | paste -sd , -)
answer=$(on_server "${ids[0]}" missing "$environment" "$room" "$confirmed")
lost=$(grep -vc '^saved ' <<< "$answer" || true)
count=$(tr , '\n' <<< "$confirmed" | grep -c .)
echo "$count bookings confirmed, $lost of them lost. $(($(sed -n 's/^saved //p' <<< "$answer") - count + lost)) more were saved although their answer never came."
for id in "${ids[@]}"; do
  echo "Notifications, in the logs of $id:"
  on_server "$id" notices "$environment" "$since"
done
((lost == 0)) || die "bookings that were confirmed are gone"
