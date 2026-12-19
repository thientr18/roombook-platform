#!/usr/bin/env bash
# Tests for check-app-freeze.sh: bash .github/scripts/check-app-freeze.test.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
failed=0

expect() { # expect <exit code> <ALLOW_APP_CHANGE> <name> <changed files...>
  local want=$1 allow=$2 name=$3; shift 3
  local got
  printf '%s\n' "$@" | ALLOW_APP_CHANGE=$allow bash "$here/check-app-freeze.sh" >/dev/null 2>&1
  got=$?
  if [[ $got == "$want" ]]; then echo "ok   $name"; else echo "FAIL $name: exit $got, want $want"; failed=1; fi
}

expect 0 false "infrastructure and docs only"      infra/terraform/platform/main.tf docs/adr/0001-hosting.md
expect 0 false "Dockerfiles are platform work"     backend/Dockerfile frontend/Dockerfile .dockerignore
expect 0 false "frozen names deeper in a path"     docs/backend/src-notes.md
expect 0 false "nothing changed"                   ""
expect 1 false "api source"                        docs/runbook.md backend/src/app.ts
expect 1 false "a new migration"                   backend/migrations/003_add_floor_plan.sql
expect 1 false "frontend source"                   frontend/src/App.tsx
expect 1 false "application dependencies"          backend/package-lock.json
expect 0 true  "allowed by the app-change label"   frontend/src/App.tsx

exit $failed
