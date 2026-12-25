#!/usr/bin/env bash
# Tests for release.sh, on two servers that exist only in a folder: bash scripts/release.test.sh
#
# aws, curl and docker are replaced. What the servers run, what Parameter Store holds and which
# images are signed are files in $WORLD; every command that reaches a server is a line in its log.
set -uo pipefail
cd "$(dirname "$0")/.." || exit
lab=$(mktemp -d)
trap 'rm -rf "$lab"' EXIT
export WORLD=$lab/world
mkdir "$lab/bin"

cat > "$lab/bin/aws" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
option() { # option <name> <arguments...>: the value after that option
  while [[ $2 != "$1" ]]; do set -- "$1" "${@:3}"; done
  echo "$3"
}
parameter=$WORLD/parameters/$(basename "$(dirname "$(option --name "$@" 2> /dev/null || echo /)")")
case "$1 $2" in
  "sts get-caller-identity") echo 123456789012 ;;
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
  "ssm get-command-invocation") cat "$WORLD/command-$(option --command-id "$@")-$(option --instance-id "$@")" ;;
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
  *) exit 22 ;;
esac
EOF

# k6. The smoke test arrives on standard input; its first line says which release it belongs to.
cat > "$lab/bin/docker" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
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
chmod 755 "$lab"/bin/*
export PATH=$lab/bin:$PATH

# GitHub has three releases on main, each with its own smoke test. This clone has not heard of the
# newest one yet.
git init --quiet --initial-branch main "$lab/github"
mkdir -p "$lab/github/tests/k6" "$lab/github/deploy"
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
  mkdir -p "$WORLD/servers" "$WORLD/parameters"
  echo "i-1 i-2" | tee "$WORLD/running" > "$WORLD/online"
  echo "sha-$live" | tee "$WORLD/servers/i-1" "$WORLD/servers/i-2" "$WORLD/parameters/staging" > "$WORLD/parameters/production"
  printf 'sha-%s\n' "$old" "$live" "$new" | tee "$WORLD/signed" > "$WORLD/pushed"
  touch "$WORLD/broken" "$WORLD/log" "$WORLD/output"
}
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
saved() { sed "s/$old/old/; s/$live/live/; s/$new/new/; s/sha-//" "$WORLD/parameters/${1:-staging}"; }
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
echo "sha-$new" > "$WORLD/parameters/staging"
release production
expect "the servers run" "new new" "$(runs)"
expect "the next server starts with" new "$(saved production)"
done_testing

test_that "a release that is not ready on one server goes live on none"
echo "prepare sha-$new i-2" > "$WORLD/broken"
release staging "sha-$new"
expect "exit code" 1 $code
expect "the servers run" "live live" "$(runs)"
expect "the next server starts with" live "$(saved)"
expect "no server is told to switch" 0 "$(grep --count activate "$WORLD/log")"
expect "live, for the next job" "" "$(output live)"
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

test_that "a release that fails on the first server never reaches the second one"
echo "activate sha-$new i-1" > "$WORLD/broken"
release staging "sha-$new"
expect "exit code" 1 $code
expect "the servers run" "live live" "$(runs)"
expect "commands to the second server" "prepare new i-2 Success (100% at once)
activate live i-2 Success (100% at once)" "$(story | grep i-2)"
done_testing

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
unset GITHUB_OUTPUT GITHUB_STEP_SUMMARY
scripts/release.sh staging "sha-$old" > "$WORLD/said" 2>&1
expect "exit code" 0 $?
expect "the servers run" "old old" "$(runs)"
expect "the last line" "smoke test of old URL=https://rooms-staging.tran-thien.id.vn COMMIT=old" "$(story | tail -n 1)"
done_testing

exit $failed
