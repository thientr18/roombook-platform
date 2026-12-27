#!/usr/bin/env bash
# Tests for release.sh and release-note.sh, and for what cloud-up.sh looks at before it builds, on
# two servers that exist only in a folder:
#   bash scripts/release.test.sh
#
# aws, curl and docker are replaced. What the servers run, what Parameter Store holds and which
# images are signed are files in $WORLD; every command that reaches a server is a line in its log.
set -uo pipefail
unset GITHUB_ACTIONS GITHUB_OUTPUT GITHUB_STEP_SUMMARY # a test says itself when it plays GitHub Actions
cd "$(dirname "$0")/.." || exit
lab=$(mktemp -d)
trap 'rm -rf "$lab"' EXIT
export WORLD=$lab/world
mkdir "$lab/bin"

cat > "$lab/bin/aws" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
option() { # option <name> <arguments...>: the value after that option, if it is there
  while (($# > 1)); do
    [[ $2 != "$1" ]] || echo "$3"
    set -- "$1" "${@:3}"
  done
}
parameter=$WORLD/parameters$(option --name "$@")
case "$1 $2" in
  "sts get-caller-identity") echo 123456789012 ;;
  "configure get") echo "a credential process" ;;
  "s3 cp") echo "the certificate of Cloudflare" ;;
  "rds describe-db-instances") cat "$WORLD/database" 2> /dev/null ;;
  "rds describe-db-snapshots") cat "$WORLD/snapshot" 2> /dev/null || echo None ;;
  "rds start-db-instance" | "rds wait") echo "$1 $2" >> "$WORLD/log" ;;
  "ssm get-parameter") cat "$parameter" ;;
  "ssm put-parameter")
    # A server that began to boot a moment ago, with the release that was saved until now.
    if [[ -e $WORLD/boots ]]; then
      cp "$parameter" "$WORLD/servers/$(cat "$WORLD/boots")"
      cat "$WORLD/boots" >> "$WORLD/online"
      rm "$WORLD/boots"
    fi
    option --value "$@" > "$parameter"
    ;;
  "ec2 describe-instances") cat "$WORLD/running" ;;
  "ssm describe-instance-information") cat "$WORLD/online" ;;
  "ssm send-command")
    settings=$(option --parameters "$@") at_once=$(option --max-concurrency "$@")
    tag=${settings#Tag=} step=${settings#*Step=}
    tag=${tag%%,*}
    while [[ $1 != --instance-ids ]]; do shift; done
    shift
    id=$(($(cat "$WORLD/commands" 2> /dev/null || echo 0) + 1))
    echo "$id" > "$WORLD/commands"
    echo Success > "$WORLD/command-$id"
    for server in "$@"; do
      [[ $server != --* ]] || break
      cp "$WORLD/not-sent" "$WORLD/command-$id-$server"
    done
    while [[ $1 != --* ]]; do
      result=Success
      if grep --quiet --line-regexp "$step $tag $1" "$WORLD/broken"; then
        result=Failed
        echo Failed > "$WORLD/command-$id"
      elif [[ $step == activate ]]; then
        echo "$tag" > "$WORLD/servers/$1"
      fi
      echo "$step $tag $1 $result ($at_once at once)" >> "$WORLD/log"
      jq --null-input --arg status $result --arg text "$step $tag: $result" '{Status: $status, StandardOutputContent: $text}' > "$WORLD/command-$id-$1"
      [[ $result == Success || $at_once != 1 ]] || break # --max-errors 0: the others never get it
      shift
    done
    echo "$id"
    ;;
  "ssm list-commands") cat "$WORLD/command-$(option --command-id "$@")" ;;
  "ssm get-command-invocation")
    # A server that needs longer than the others: the first time somebody asks, it is still at work.
    if grep --quiet --line-regexp "$(option --instance-id "$@")" "$WORLD/slow" 2> /dev/null; then
      rm "$WORLD/slow"
      echo '{"Status": "InProgress"}'
      exit
    fi
    cat "$WORLD/command-$(option --command-id "$@")-$(option --instance-id "$@")"
    ;;
  *) echo "aws $*?" >&2; exit 1 ;;
esac
EOF

# The registry, where a signature is an entry under the tag sha256-<digest>, and the public address,
# where the servers answer in turn.
cat > "$lab/bin/curl" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
url=${*: -1}
case $url in
  https://ghcr.io/token*) echo '{"token": "anonymous"}' ;;
  https://ghcr.io/v2/*/manifests/sha-*)
    grep --quiet "${url##*/}" "$WORLD/pushed"
    printf 'HTTP/2 200\r\ndocker-content-digest: sha256:%s\r\n' "${url##*/sha-}"
    ;;
  https://ghcr.io/v2/*/manifests/sha256-*)
    grep --quiet "sha-${url##*/sha256-}" "$WORLD/signed"
    echo '{"manifests": [{"digest": "sha256:signature"}]}'
    ;;
  https://*/api/version)
    answers=("$WORLD"/servers/*)
    visit=$(($(cat "$WORLD/visits" 2> /dev/null || echo 0) + 1))
    echo "$visit" > "$WORLD/visits"
    tag=$(cat "${answers[visit % ${#answers[@]}]}")
    [[ ! -e $WORLD/unreachable ]] || tag=sha-elsewhere
    jq --null-input --arg commit "${tag#sha-}" '{commit: $commit}'
    ;;
  -) # the address comes with --config, so that nobody finds the token in ps
    [[ ! -e $WORLD/telegram-is-down ]] || exit 22
    cat > "$WORLD/telegram-address"
    while [[ $1 != --json ]]; do shift; done
    jq --raw-output '"to \(.chat_id): \(.text)"' <<< "$2" > "$WORLD/telegram"
    ;;
  *) exit 22 ;;
esac
EOF

# k6. The smoke test arrives on standard input; its first line says which release it belongs to.
cat > "$lab/bin/docker" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ ! -e $WORLD/no-docker ]] || exit 1
case "$*" in
  info*) ;;
  *"/tests/visitors.js") echo visitors ;;
  "stop"*) ;;
  "logs"*) echo "1234 requests, 0 failed" ;;
  "rm"*) ;;
  "compose run"*) read -r _ test
    echo "smoke test of $test: $*" | grep -o 'smoke test of [a-z]*\|COMMIT=[0-9a-f]*\|URL=[^ ]*' | xargs >> "$WORLD/log"
    [[ ! -e $WORLD/smoke-fails ]] || exit 99 ;;
  *) echo "docker $*?" >&2; exit 1 ;;
esac
EOF
printf '#!/bin/sh\n' > "$lab/bin/sleep"
# As far as cloud-up.sh gets in these tests. What it builds again is part of the story.
cat > "$lab/bin/terraform" << 'EOF'
#!/bin/sh
case "$*" in
  *" show -json") cat "$WORLD/state" 2> /dev/null || echo '{"format_version": "1.0"}' ;;
  *" apply "*)
    { echo "terraform apply"; printf '%s\n' "$@" | grep '^-replace='; } >> "$WORLD/log"
    exit 1
    ;;
  *" destroy "*) echo "terraform destroy" >> "$WORLD/log" ;;
esac
EOF
chmod 755 "$lab"/bin/*
export PATH=$lab/bin:$PATH

# GitHub has three releases on main, each with its own smoke test. This clone has not heard of the
# newest one yet.
git init --quiet --initial-branch main "$lab/github"
mkdir -p "$lab/github/tests/k6" "$lab/github/deploy" "$lab/github/ansible" "$lab/github/infra/terraform/platform"
touch "$lab/github/ansible/server.yml" "$lab/github/infra/terraform/platform/main.tf"
cp -r scripts compose.yaml "$lab/github/"
cp -r deploy/env "$lab/github/deploy/"
commit() {
  cd "$lab/github" || exit
  echo "// $1" > tests/k6/smoke.js
  echo "$1" > deploy/release
  git add --all
  git -c user.name=test -c user.email=test@example.com commit --quiet --message "$1"
  git rev-parse HEAD
}
old=$(commit old) live=$(commit live)
git clone --quiet "$lab/github" "$lab/laptop"
new=$(commit new)
cd "$lab/laptop" || exit

# world: two servers that run the release "live"; all three releases are signed
world() {
  rm -rf "$WORLD"
  parameters=$WORLD/parameters/roombook
  mkdir -p "$WORLD/servers" "$parameters/staging" "$parameters/production" "$parameters/operator"
  echo "i-1 i-2" | tee "$WORLD/running" > "$WORLD/online"
  echo "sha-$live" | tee "$WORLD/servers/i-1" "$WORLD/servers/i-2" "$parameters/staging/release" > "$parameters/production/release"
  echo "123:token" > "$parameters/production/telegram-bot-token"
  echo "-100" > "$parameters/production/telegram-chat-id"
  echo "token" > "$parameters/operator/cloudflare-api-token"
  printf 'sha-%s\n' "$old" "$live" "$new" | tee "$WORLD/signed" > "$WORLD/pushed"
  touch "$WORLD/broken" "$WORLD/log" "$WORLD/output"
  not_sent Pending Pending
}
# not_sent <Status> <StatusDetails>: what AWS says about a server that has not got a command
not_sent() { jq --null-input '{Status: $ARGS.positional[0], StatusDetails: $ARGS.positional[1], StandardOutputContent: ""}' --args "$@" > "$WORLD/not-sent"; }
# release <arguments...>: as release.yml runs it; the exit code goes to $code
release() {
  GITHUB_ACTIONS=true GITHUB_OUTPUT=$WORLD/output GITHUB_STEP_SUMMARY=$WORLD/summary \
    scripts/release.sh "$@" > "$WORLD/said" 2>&1
  code=$?
}

failed=0 name=""
test_that() {
  name=$1
  world
  problems=0
}
expect() { # expect <what> <want> <got>
  [[ $2 == "$3" ]] && return
  printf 'FAIL %s\n  %s\n    want: %s\n    got:  %s\n' "$name" "$1" "${2//$'\n'/$'\n'          }" "${3//$'\n'/$'\n'          }"
  problems=1 failed=1
}
done_testing() {
  if ((problems)); then sed 's/^/  | /' "$WORLD/said"; else echo "ok   $name"; fi
}
runs() { cat "$WORLD/servers/i-1" "$WORLD/servers/i-2" | sed "s/$old/old/; s/$live/live/; s/$new/new/; s/sha-//" | xargs; }
saved() { sed "s/$old/old/; s/$live/live/; s/$new/new/; s/sha-//" "$parameters/${1:-staging}/release"; }
story() { sed "s/$old/old/; s/$live/live/; s/$new/new/; s/sha-//" "$WORLD/log"; }
output() { sed -n "s/^$1=//p" "$WORLD/output"; }

test_that "a release goes to all servers at once, then live on one after the other, then it is tested"
release staging "sha-$new"
expect "exit code" 0 $code
expect "the story" "prepare new i-1 Success (100% at once)
prepare new i-2 Success (100% at once)
activate new i-1 Success (1 at once)
activate new i-2 Success (1 at once)
smoke test of new URL=https://rooms-staging.tran-thien.id.vn COMMIT=new" "$(story)"
expect "the servers run" "new new" "$(runs)"
expect "the next server starts with" new "$(saved)"
expect "live, for the next job" true "$(output live)"
expect "the release before, for the release note" "sha-$live" "$(output previous)"
expect "the summary counts the visitors' requests" 1 "$(grep --count '1234 requests, 0 failed' "$WORLD/summary")"
done_testing

test_that "without a tag: staging takes the newest release of main"
release staging
expect "the servers run" "new new" "$(runs)"
done_testing

test_that "without a tag: production takes what staging runs"
echo "sha-$new" > "$parameters/staging/release"
release production
expect "the servers run" "new new" "$(runs)"
expect "the next server starts with" new "$(saved production)"
done_testing

test_that "production has nothing to take before staging has its first release"
echo none > "$parameters/staging/release"
release production
expect "exit code" 1 $code
expect "the story" "" "$(story)"
expect "it says what comes first" 1 "$(grep --count "make release env=staging" "$WORLD/said")"
done_testing

test_that "a release is possible without Docker, and says that nothing has tested it"
touch "$WORLD/no-docker"
release staging "sha-$new"
expect "exit code" 0 $code
expect "the servers run" "new new" "$(runs)"
expect "it says so" 1 "$(grep --count "no smoke test" "$WORLD/said")"
done_testing

test_that "a release that is not ready on one server goes live on none"
echo "prepare sha-$new i-2" > "$WORLD/broken"
release staging "sha-$new"
expect "exit code" 1 $code
expect "the servers run" "live live" "$(runs)"
expect "the next server starts with" live "$(saved)"
expect "no server is told to switch" 0 "$(grep --count activate "$WORLD/log")"
expect "live, for the next job" "" "$(output live)"
expect "the summary counts the visitors' requests" 1 "$(grep --count '1234 requests, 0 failed' "$WORLD/summary")"
done_testing

test_that "a release that is ready nowhere: every server says why, the slower one too"
printf 'prepare sha-%s %s\n' "$new" i-1 "$new" i-2 > "$WORLD/broken"
echo i-2 > "$WORLD/slow"
release staging "sha-$new"
expect "exit code" 1 $code
expect "what both servers said is there" "--- i-1
prepare sha-$new: Failed
--- i-2
prepare sha-$new: Failed" "$(grep --after-context 1 '^---' "$WORLD/said")"
done_testing

test_that "a release that fails on the second server is taken back from the first one"
echo "activate sha-$new i-2" > "$WORLD/broken"
release staging "sha-$new"
expect "exit code" 1 $code
expect "the servers run" "live live" "$(runs)"
expect "the next server starts with" live "$(saved)"
expect "the last two commands" "activate live i-1 Success (100% at once)
activate live i-2 Success (100% at once)" "$(story | tail -n 2)"
expect "what the server said is there" 1 "$(grep --count "activate sha-$new: Failed" "$WORLD/said")"
done_testing

# AWS takes a moment to call the rest off.
for state in "Pending Pending" "Cancelled Terminated"; do
  test_that "a release that fails on the first server never reaches the second one ($state)"
  # shellcheck disable=SC2086 # two words, two arguments
  not_sent $state
  echo "activate sha-$new i-1" > "$WORLD/broken"
  release staging "sha-$new"
  expect "exit code" 1 $code
  expect "the servers run" "live live" "$(runs)"
  expect "commands to the second server" "prepare new i-2 Success (100% at once)
activate live i-2 Success (100% at once)" "$(story | grep i-2)"
  expect "it says so" 1 "$(grep --count -- "--- i-2: not started" "$WORLD/said")"
  done_testing
done

test_that "a release that the public address does not show is taken back"
touch "$WORLD/unreachable"
release staging "sha-$new"
expect "exit code" 1 $code
expect "the servers run" "live live" "$(runs)"
expect "the next server starts with" live "$(saved)"
done_testing

test_that "a release that fails the smoke test is taken back"
touch "$WORLD/smoke-fails"
release staging "sha-$new"
expect "exit code" 1 $code
expect "the servers run" "live live" "$(runs)"
expect "the next server starts with" live "$(saved)"
done_testing

test_that "a server that boots during the release gets it too"
rm "$WORLD/servers/i-2"
echo i-1 > "$WORLD/online"
echo i-2 > "$WORLD/boots"
release staging "sha-$new"
expect "exit code" 0 $code
expect "the servers run" "new new" "$(runs)"
done_testing

test_that "a release that fails on a server that boots during it is taken back everywhere"
rm "$WORLD/servers/i-2"
echo i-1 > "$WORLD/online"
echo i-2 > "$WORLD/boots"
echo "activate sha-$new i-2" > "$WORLD/broken"
release staging "sha-$new"
expect "exit code" 1 $code
expect "the servers run" "live live" "$(runs)"
expect "the next server starts with" live "$(saved)"
done_testing

test_that "while the environment is parked, the release is saved and nothing else happens"
echo > "$WORLD/running"
release staging "sha-$new"
expect "exit code" 0 $code
expect "the story" "" "$(story)"
expect "the next make cloud-up starts with" new "$(saved)"
expect "live, for the next job" false "$(output live)"
done_testing

test_that "a release without a signature reaches no server"
grep --invert-match "$new" "$WORLD/pushed" > "$WORLD/signed"
release staging "sha-$new"
expect "exit code" 1 $code
expect "the story" "" "$(story)"
expect "the next server starts with" live "$(saved)"
expect "it says why" 1 "$(grep --count 'not signed' "$WORLD/said")"
done_testing

test_that "GitHub Actions never goes back to an older release"
release staging "sha-$old"
expect "exit code" 1 $code
expect "the story" "" "$(story)"
expect "it says how to do it" 1 "$(grep --count "make release env=staging tag=sha-$old" "$WORLD/said")"
done_testing

test_that "a rollback by hand, with the smoke test of that time"
scripts/release.sh staging "sha-$old" > "$WORLD/said" 2>&1
expect "exit code" 0 $?
expect "the servers run" "old old" "$(runs)"
expect "the last line" "smoke test of old URL=https://rooms-staging.tran-thien.id.vn COMMIT=old" "$(story | tail -n 1)"
done_testing

test_that "make cloud-up builds nothing for a release that the servers would refuse"
grep --invert-match "$live" "$WORLD/pushed" > "$WORLD/signed"
echo "sha-$new" > "$parameters/production/release"
scripts/cloud-up.sh > "$WORLD/said" 2>&1
expect "exit code" 1 $?
expect "the story" "" "$(story)"
expect "it says how to go on" 1 "$(grep --count "make release env=staging" "$WORLD/said")"
done_testing

test_that "make cloud-up builds with signed releases, also before staging has its first"
echo none > "$parameters/staging/release"
scripts/cloud-up.sh > "$WORLD/said" 2>&1
expect "the story" "terraform apply" "$(story)"
done_testing

# state <resource...>: what Terraform knows; "tainted:" before one whose creation it gave up on
state() {
  jq --null-input '{values: {root_module: {resources: [$ARGS.positional[]
    | ltrimstr("tainted:") as $address
    | {address: $address, tainted: startswith("tainted:"), values: {hex: "0a1b2c3d"}}
      + ($address | capture("^(?<type>\\w+)\\.(?<name>\\w+)(\\[\"(?<index>\\w+)\"\\])?$"))]}}}' --args "$@" > "$WORLD/state"
}
cache=aws_elasticache_replication_group.cache token=aws_ssm_parameter.valkey_auth_token

test_that "after a cloud-up that broke off, make cloud-up builds again what cannot be used"
state random_id.final_snapshot tainted:aws_db_instance.main "${cache}[\"staging\"]" "tainted:${cache}[\"production\"]"
scripts/cloud-up.sh > "$WORLD/said" 2>&1
expect "the story" "terraform apply
-replace=random_id.final_snapshot
-replace=${cache}[\"staging\"]
-replace=${cache}[\"production\"]" "$(story)"
done_testing

test_that "after a cloud-up that came to its end, make cloud-up builds nothing again"
state random_id.final_snapshot aws_db_instance.main "${cache}[\"production\"]" "${cache}[\"staging\"]" \
  "${token}[\"production\"]" "${token}[\"staging\"]"
scripts/cloud-up.sh > "$WORLD/said" 2>&1
expect "the story" "terraform apply" "$(story)"
done_testing

test_that "after a cloud-down that broke off, the next final snapshot gets a name of its own"
echo roombook-final-0a1b2c3d > "$WORLD/snapshot"
state random_id.final_snapshot aws_db_instance.main
scripts/cloud-up.sh > "$WORLD/said" 2>&1
expect "the story" "terraform apply
-replace=random_id.final_snapshot" "$(story)"
done_testing

test_that "make cloud-up waits for a database that RDS is still creating"
echo creating > "$WORLD/database"
scripts/cloud-up.sh > "$WORLD/said" 2>&1
expect "the story" "rds wait
terraform apply" "$(story)"
done_testing

test_that "make cloud-up starts the database that the nightly stop has stopped"
echo stopped > "$WORLD/database"
scripts/cloud-up.sh > "$WORLD/said" 2>&1
expect "the story" "rds start-db-instance
rds wait
terraform apply" "$(story)"
done_testing

test_that "make cloud-up does not build on a database that is going away"
echo deleting > "$WORLD/database"
scripts/cloud-up.sh > "$WORLD/said" 2>&1
expect "exit code" 1 $?
expect "the story" "" "$(story)"
done_testing

for script in cloud-up cloud-down; do
  test_that "make $script does nothing before the state that could not be saved is back"
  touch infra/terraform/platform/errored.tfstate
  "scripts/$script.sh" > "$WORLD/said" 2>&1
  expect "exit code" 1 $?
  expect "the story" "" "$(story)"
  expect "it says how to go on" 1 "$(grep --count "scripts/tf.sh platform state push errored.tfstate" "$WORLD/said")"
  rm infra/terraform/platform/errored.tfstate
  done_testing
done

# note <release before> <release>: as release.yml runs it
note() {
  GITHUB_ACTIONS=true GITHUB_STEP_SUMMARY=$WORLD/summary scripts/release-note.sh "$@" > "$WORLD/said" 2>&1
  code=$?
}
told() { sed "s/${new:0:7}/new/" "$WORLD/telegram" 2> /dev/null; }

test_that "Telegram gets the titles of what is new in production"
note "sha-$old" "sha-$new"
expect "exit code" 0 $code
expect "the message" "to -100: RoomBook new is in production
- new
- live
https://rooms.tran-thien.id.vn" "$(told)"
expect "the address" 'url = "https://api.telegram.org/bot123:token/sendMessage"' "$(cat "$WORLD/telegram-address")"
expect "the only line with the token tells GitHub to hide it" "::add-mask::123:token" "$(grep 123:token "$WORLD/said")"
expect "the summary has the message too" 1 "$(grep --count "is in production" "$WORLD/summary")"
done_testing

test_that "the first release ever has nothing to compare with"
note none "sha-$new"
expect "the message" "to -100: RoomBook new is in production
- new
https://rooms.tran-thien.id.vn" "$(told)"
done_testing

test_that "the same release again is no news"
note "sha-$new" "sha-$new"
expect "exit code" 0 $code
expect "the message" "" "$(told)"
done_testing

test_that "without a bot there is no message, and that is fine"
echo unset > "$parameters/production/telegram-bot-token"
note "sha-$live" "sha-$new"
expect "exit code" 0 $code
expect "the message" "" "$(told)"
done_testing

test_that "a release does not fail because Telegram does"
touch "$WORLD/telegram-is-down"
note "sha-$live" "sha-$new"
expect "exit code" 0 $code
expect "it says so" 1 "$(grep --count warning "$WORLD/said")"
done_testing

exit $failed
