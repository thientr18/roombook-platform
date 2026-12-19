#!/usr/bin/env bash
# The application code is frozen at the tag app-v1.1.0: from then on every change is infrastructure,
# pipeline or docs. Reads the paths a pull request changes on stdin, one per line, and exits 1 when
# any of them is application code, unless ALLOW_APP_CHANGE=true (the label app-change is set).
set -euo pipefail

frozen='^(backend/(src|migrations)/|frontend/(src|public)/|frontend/index\.html$|(backend|frontend)/package(-lock)?\.json$)'

hits=$(grep -E "$frozen" || true)
if [[ -z "$hits" ]]; then
  echo "No application code changed."
  exit 0
fi

echo "This pull request changes application code that is frozen at app-v1.1.0:"
echo "  ${hits//$'\n'/$'\n  '}"
if [[ "${ALLOW_APP_CHANGE:-false}" == "true" ]]; then
  echo "::warning title=Application code changed::Allowed by the label app-change. Say why in the pull request description."
  exit 0
fi
echo "::error title=Application code is frozen::Move the change out of these paths, or add the label app-change and explain why."
exit 1
