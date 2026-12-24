#!/usr/bin/env bash
# Parameter Store values, set by you and never written to a file or shown on screen.
#   scripts/params.sh status            which RoomBook parameters still hold the placeholder
#   scripts/params.sh generate          fill the passwords and the JWT secret with random values
#   scripts/params.sh set <name>        type a value (hidden) for one parameter
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws

# Plain text, not secrets: the alert e-mail, the desired releases and the Telegram chat ID.
type_of() {
  case $1 in
    */alert-email | */release) echo String ;;
    *) echo SecureString ;;
  esac
}

put() { # put <name> <value>
  aws ssm put-parameter --name "$1" --type "$(type_of "$1")" --overwrite --value "$2" > /dev/null
}

case ${1:-status} in
  status)
    # shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
    # The comparison runs in the query, so no value ever reaches the screen.
    aws_text ssm get-parameters-by-path --path "/$PROJECT" --recursive --with-decryption \
      --query 'Parameters[].[Name, Type, Value==`unset` && `still unset` || `set`]' |
      sort | awk -F'\t' '{printf "%-45s %-13s %s\n", $1, $2, $3}'
    ;;
  generate)
    for env in staging production; do
      for name in postgres-password jwt-secret admin-password; do
        p=/$PROJECT/$env/$name
        current=$(parameter "$p") || die "$p does not exist yet; apply foundation/ first (make bootstrap)"
        if [[ $current == unset ]]; then
          # Hex only: safe inside a postgres:// URL without encoding.
          put "$p" "$(openssl rand -hex 24)"
          echo "generated $p"
        else
          echo "kept      $p (already set)"
        fi
      done
    done
    ;;
  set)
    name=${2:?usage: scripts/params.sh set /roombook/...}
    # From Git Bash, make.exe gets C:/Program Files/Git/roombook/... instead of /roombook/...
    [[ $name != [A-Za-z]:/*"/$PROJECT/"* ]] || name=/$PROJECT/${name#*"/$PROJECT/"}
    [[ $name == "/$PROJECT/"* ]] || die "the name must start with /$PROJECT/"
    read -rsp "Value for $name (hidden): " value
    echo
    [[ -n $value ]] || die "empty value, nothing changed"
    put "$name" "$value"
    echo "saved $name as $(type_of "$name")"
    ;;
  *) die "usage: scripts/params.sh status|generate|set <name>" ;;
esac
