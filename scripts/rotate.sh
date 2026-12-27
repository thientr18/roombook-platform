#!/usr/bin/env bash
# make rotate: a new secret for one environment, and a release of the same version that runs with it
# (docs/runbooks/rotate-secrets.md).
#   scripts/rotate.sh database <staging|production>   the password of the environment's database role
#   scripts/rotate.sh jwt <staging|production>        the key that signs logins: everybody logs in again
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws jq openssl

what=${1-} environment=${2-}
[[ $what =~ ^(database|jwt)$ && $environment =~ ^(staging|production)$ ]] || die "usage: make rotate what=database|jwt env=staging|production"
case $what in
  database) name=/$PROJECT/$environment/postgres-password ;;
  jwt) name=/$PROJECT/$environment/jwt-secret ;;
esac
save() { aws ssm put-parameter --name "$name" --type SecureString --overwrite --value "$1" > /dev/null; }

read -ra ids <<< "$(servers)"
((${#ids[@]})) || die "no server is in service; run make cloud-up first"
release=$(parameter "/$PROJECT/$environment/release")
old=$(parameter "$name")

save "$(openssl rand -hex 24)" # hex only: safe in a postgres:// URL
if [[ $what == database ]] && ! on_server "${ids[0]}" new_password "$environment"; then
  save "$old"
  die "the database has kept its password, and Parameter Store has it back"
fi
log "$environment gets the new secret with a release of what it runs already"
"$ROOT/scripts/release.sh" "$environment" "$release"
