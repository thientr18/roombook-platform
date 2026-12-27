#!/usr/bin/env bash
# Runs on a server, not on your laptop: on_server in lib.sh sends it there through Run Command. It
# asks the database, which admits the servers only, as the role of one environment.
#
#   server.sh <function> [arguments...]
#
# Passwords come from Parameter Store and stay in this process: they are no arguments and no output.
set -euo pipefail
export PATH=/usr/local/bin:$PATH # the AWS CLI

set -a
# shellcheck source=/dev/null # AWS_REGION, written by Ansible
source /etc/roombook/server.env
set +a

parameter() { aws ssm get-parameter --name "$1" --with-decryption --query Parameter.Value --output text; }

# as <environment> [host]: whose database the next commands ask, and on which instance
as() {
  export PGUSER=roombook_$1 PGDATABASE=roombook_$1
  PGHOST=${2:-$(parameter "/roombook/$1/database-host")}
  PGPASSWORD=$(parameter "/roombook/$1/postgres-password")
  export PGHOST PGPASSWORD PGSSLMODE=verify-full PGSSLROOTCERT=/etc/roombook/rds-ca.pem PGCONNECT_TIMEOUT=10
}
database() { psql --no-psqlrc --quiet --tuples-only --no-align --set ON_ERROR_STOP=1 "$@"; }

# count [time]: how many rows had each table at that time? Without one: a minute ago, when nothing is
# in the middle of a transaction any more. RoomBook never deletes a row, and every table knows when
# each was made, so the answer stays the same however much is booked later.
count() {
  local time=${1:-$(date --utc --date '1 minute ago' +%FT%TZ)} environment rows='{}'
  for environment in staging production; do
    [[ $(parameter "/roombook/$environment/release") != none ]] || continue
    as "$environment"
    rows=$(jq --compact-output --arg environment "$environment" --slurpfile tables <(
      database --set "time=$time" << 'SQL'
SELECT json_object_agg(table_name, (xpath('/row/n/text()', query_to_xml(
         format('SELECT count(*) AS n FROM %I WHERE %I <= %L', table_name, column_name, :'time'), false, true, '')))[1]::text::int
       ORDER BY table_name)
FROM information_schema.columns
WHERE table_schema = 'public' AND column_name IN ('created_at', 'applied_at');
SQL
    ) '.[$environment] = $tables[0]' <<< "$rows")
  done
  jq --null-input --compact-output --arg time "$time" --argjson rows "$rows" '{$time, $rows}'
}

# --- drills ------------------------------------------------------------------------------------

# missing <environment> <room> <booking ID,...>: which of these bookings does the database not have?
# The last line: how many the room has in all.
missing() {
  as "$1"
  database --set "room=$2" --set "ids={$3}" << 'SQL'
SELECT id FROM unnest(:'ids'::bigint[]) AS id
EXCEPT SELECT b.id FROM bookings b JOIN rooms r ON r.id = b.room_id WHERE r.name = :'room' AND b.status = 'confirmed';
SELECT 'saved ' || count(*) FROM bookings b JOIN rooms r ON r.id = b.room_id WHERE r.name = :'room';
SQL
}

# notices <environment> <since>: what the programs on this server said about notifications
notices() {
  local name lines=""
  for name in $(docker ps --format '{{.Names}}' | grep -E "^roombook-$1-(blue|green)-(api|worker)-"); do
    lines+=$(docker logs --since "$2" "$name" 2>&1 | grep -oE 'could not queue notification|notification sent|moved to dead-letter list')$'\n' || true
  done
  sort <<< "$lines" | uniq --count | sed -n 's/^ *\([0-9]* [a-z].*\)/\1/p'
}

# meetings <environment> <room>: a room with 20 bookings, for somebody to delete
meetings() {
  as "$1"
  database --set "room=$2" << 'SQL'
WITH room AS (INSERT INTO rooms (name, floor, capacity) VALUES (:'room', 1, 1) RETURNING id)
INSERT INTO bookings (room_id, user_id, title, starts_at, ends_at)
SELECT room.id, (SELECT min(id) FROM users), 'Drill ' || n, start, start + interval '15 minutes'
FROM room, generate_series(1, 20) AS n, LATERAL (SELECT date_trunc('day', now()) + interval '2 days' + n * interval '1 hour' AS start);
SQL
}

# mistake <environment> <room>: deletes its bookings, and says which second was the last with them
mistake() {
  as "$1"
  database --command "SELECT to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"')"
  sleep 2
  database --set "room=$2" <<< "DELETE FROM bookings WHERE room_id = (SELECT id FROM rooms WHERE name = :'room');"
}

# clean_up <environment> <room>: the room of a drill, with everything in it. No other room.
clean_up() {
  [[ $2 == "Drill "* ]] || exit 2
  as "$1"
  database --set "room=$2" << 'SQL'
DELETE FROM bookings WHERE room_id = (SELECT id FROM rooms WHERE name = :'room');
DELETE FROM rooms WHERE name = :'room';
SQL
}

# --- point-in-time restore ---------------------------------------------------------------------

# put_back <environment> <host of the copy> [yes]: the rows that the copy has and the database has
# lost. Only with "yes" does it write. A booking whose room has been given to somebody else since then
# stays out: the database refuses it, and so it is listed.
put_back() {
  local environment=$1 copy=$2 write=${3-} table columns
  for table in users rooms bookings; do # in this order: bookings point to the other two
    as "$environment" "$copy"
    # The copy is as old as its data, and so is its password.
    database --command 'SELECT' > /dev/null 2>&1 || older_password "$environment"
    # A migration since then may have added a column; the copy does not have it.
    columns=$(database --set "table=$table" <<< "SELECT string_agg(quote_ident(column_name), ', ' ORDER BY ordinal_position)
      FROM information_schema.columns WHERE table_schema = 'public' AND table_name = :'table';")
    database --command "\\copy $table ($columns) TO STDOUT" | (
      as "$environment"
      database --single-transaction \
        --command "CREATE TEMP TABLE old (LIKE $table INCLUDING DEFAULTS)" \
        --command "\\copy old ($columns) FROM PSTDIN" \
        --command "DELETE FROM old WHERE id IN (SELECT id FROM $table)" \
        --command "SELECT '$table: ' || count(*) || ' lost' FROM old" \
        ${write:+--command "INSERT INTO $table ($columns) OVERRIDING SYSTEM VALUE SELECT $columns FROM old ORDER BY id ON CONFLICT DO NOTHING"} \
        ${write:+--command "SELECT '$table: ' || count(*) || ' put back' FROM old WHERE id IN (SELECT id FROM $table)"} \
        ${write:+--command "SELECT '$table: ' || id || ' not put back, something else has taken its place' FROM old WHERE id NOT IN (SELECT id FROM $table)"}
    )
  done
}

# --- passwords ---------------------------------------------------------------------------------

# older_password <environment>: signs in with one of the last passwords before today's, which
# Parameter Store still has as earlier versions
older_password() {
  local name=/roombook/$1/postgres-password version old
  version=$(aws ssm get-parameter --name "$name" --query Parameter.Version --output text)
  for ((old = version - 1; old > 0 && old > version - 6; old--)); do
    PGPASSWORD=$(parameter "$name:$old")
    ! database --command 'SELECT' > /dev/null 2>&1 || return 0
  done
  echo "error: $PGHOST takes none of the last passwords in Parameter Store" >&2
  return 1
}

# new_password <environment>: gives the role the password that is in Parameter Store now. Safe to run
# again.
new_password() {
  as "$1"
  export NEW_ROLE_PASSWORD=$PGPASSWORD
  if database --command 'SELECT' > /dev/null 2>&1; then
    echo "the database has this password already"
    return
  fi
  older_password "$1"
  database << 'SQL'
\getenv password NEW_ROLE_PASSWORD
ALTER ROLE CURRENT_USER PASSWORD :'password';
SQL
  echo "the database has the new password"
}

"$@"
