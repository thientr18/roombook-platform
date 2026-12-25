#!/usr/bin/env bash
# What a release has brought to production, for the page of the run and, once the bot of the
# booking notifications is set up, for Telegram. release.yml runs it after the release.
#   scripts/release-note.sh <release before> <release>
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws curl git jq

previous=$1 tag=$2
[[ $previous != "$tag" ]] || {
  log "$tag again: nothing new"
  exit 0
}
range=(--max-count=20 "${previous#sha-}..${tag#sha-}")
[[ $previous == sha-* ]] || range=(--max-count=1 "${tag#sha-}")
note="RoomBook ${tag:4:7} is in production
$(git log --first-parent --format='- %s' "${range[@]}" -- "${RELEASE_PATHS[@]}")
https://$(sed -n 's/^PUBLIC_HOST=//p' deploy/env/production.env)"
echo "$note"
[[ -z ${GITHUB_STEP_SUMMARY-} ]] || printf '\n%s\n' "$note" >> "$GITHUB_STEP_SUMMARY"

bot=/$PROJECT/production/telegram
if ! token=$(parameter "$bot-bot-token") || ! chat=$(parameter "$bot-chat-id") || [[ $token == unset || $chat == unset ]]; then
  log "No Telegram message: the bot is not set up"
  exit
fi
[[ -z ${GITHUB_ACTIONS-} ]] || echo "::add-mask::$token"
message=$(jq --null-input --arg chat "$chat" --arg text "$note" '{chat_id: $chat, text: $text, link_preview_options: {is_disabled: true}}')
curl --fail --silent --show-error --max-time 10 --output /dev/null --json "$message" --config - \
  <<< "url = \"https://api.telegram.org/bot$token/sendMessage\"" || warn "Telegram did not take the message"
