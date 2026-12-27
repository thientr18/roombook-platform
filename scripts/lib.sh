# shellcheck shell=bash
# Shared by the scripts in this folder: settings, logging and the AWS and Terraform helpers.
# Works in Linux, macOS, WSL, Git Bash on Windows and GitHub Actions.

set -euo pipefail

# Git Bash turns arguments that start with / into Windows paths (/roombook/... would become
# C:/Program Files/Git/roombook/...). Parameter names and S3 keys must stay as they are.
export MSYS_NO_PATHCONV=1
export CHECKPOINT_DISABLE=1 # no update check from Terraform
# Another run may hold the state for a while, such as the plan on main: wait for it.
export TF_CLI_ARGS_plan=-lock-timeout=5m TF_CLI_ARGS_apply=-lock-timeout=5m TF_CLI_ARGS_destroy=-lock-timeout=5m

PROJECT=roombook
export AWS_REGION=${AWS_REGION:-ap-southeast-1}
export AWS_DEFAULT_REGION=$AWS_REGION
export AWS_PAGER=""

# A merge that changes one of these is a release: the same paths as in release.yml.
# shellcheck disable=SC2034 # used by release.sh and release-note.sh
RELEASE_PATHS=(backend frontend deploy .github/workflows/release.yml)

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" # Terraform gets relative paths only: Windows builds of terraform do not read /c/...

log() { printf '\033[1m==> %s\033[0m\n' "$*" >&2; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die() {
  printf '\033[31merror:\033[0m %s\n' "$*" >&2
  exit 1
}

# aws.exe on Windows ends every line with \r\n; strip it so comparisons work everywhere.
aws_text() { aws "$@" --output text | tr -d '\r'; }

require() {
  local tool
  for tool in "$@"; do
    command -v "$tool" > /dev/null || die "$tool is not installed (docs/cloud.md, Before you start)"
  done
}

# Seconds since an epoch value, as "4m 12s".
since() {
  local s=$(($(date +%s) - $1))
  printf '%dm %02ds' $((s / 60)) $((s % 60))
}

_account_id=""
account_id() {
  if [[ -z $_account_id ]]; then
    _account_id=$(aws_text sts get-caller-identity --query Account) ||
      die "AWS does not know you. Run: aws login --profile roombook"
  fi
  echo "$_account_id"
}

# signed <sha-commit>: does GitHub's registry have both images of this release, with a signature?
# Asked without a password, like the servers do. Who signed them is for the servers to find out
# (ansible/roles/roombook/files/verify.sh); this only says early what they would refuse.
signed() {
  local image registry token digest place
  for image in thientr18/roombook-backend thientr18/roombook-web; do
    registry=https://ghcr.io/v2/$image
    token=$(curl --fail --silent "https://ghcr.io/token?scope=repository:$image:pull" | jq --raw-output .token) || return 1
    ask() {
      curl --fail --silent --header "Authorization: Bearer $token" \
        --header "Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json" "$@"
    }
    digest=$(ask --head "$registry/manifests/$1" | tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" {print $2}') || {
      warn "$image:$1 is not in GitHub's registry; see the run of release.yml"
      return 1
    }
    # cosign lists the signatures of an image as its referrers or, in a registry without that API
    # like this one today, under a tag made of the digest.
    for place in "referrers/$digest" "manifests/${digest/:/-}"; do
      ask "$registry/$place" | jq --exit-status '.manifests | length > 0' > /dev/null && continue 2
    done
    warn "$image:$1 is not signed"
    return 1
  done
}

state_bucket() { echo "$PROJECT-tfstate-$(account_id)"; }

parameter() { aws_text ssm get-parameter --name "$1" --with-decryption --query Parameter.Value; }

# servers: the IDs of those that take traffic
servers() {
  # shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
  aws_text autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$PROJECT" \
    --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId' | sed 's/^None$//' | xargs
}

# on_server <instance ID> <function> [arguments...]: runs a function of scripts/server.sh there, as
# root, and prints what it prints. RDS admits the servers only, so everything that asks the database
# goes this way. AWS keeps the arguments in the history of Run Command: never pass a secret.
on_server() {
  local id=$1 script command answer status=""
  shift
  script="bash -c \"\$(printf %s '$(base64 < "$ROOT/scripts/server.sh" | tr -d '\r\n')' | base64 --decode)\" server.sh $(printf '%q ' "$@")"
  command=$(aws_text ssm send-command --document-name AWS-RunShellScript --instance-ids "$id" --query Command.CommandId \
    --parameters "$(jq --null-input --arg script "$script" '{commands: [$script]}')") || return 1
  while [[ $status =~ ^(|None|Pending|InProgress|Delayed)$ ]]; do
    sleep 2
    status=$(aws_text ssm get-command-invocation --command-id "$command" --instance-id "$id" --query Status 2> /dev/null) || status=""
  done
  answer=$(aws ssm get-command-invocation --command-id "$command" --instance-id "$id" --output json) || return 1
  jq --raw-output '.StandardErrorContent | select(. != "")' <<< "$answer" | tr -d '\r' >&2
  jq --raw-output '.StandardOutputContent | select(. != "") | rtrimstr("\n")' <<< "$answer" | tr -d '\r'
  [[ $status == Success ]]
}

# The copy of the database that scripts/restore.sh makes, for as long as it takes.
COPY=$PROJECT-restore
delete_copy() {
  log "Deleting $COPY, the copy that a point-in-time restore has made"
  aws rds delete-db-instance --db-instance-identifier "$COPY" --skip-final-snapshot --delete-automated-backups > /dev/null
}

# Which rows each table had at the last cloud-down, and the name of the snapshot with them.
# shellcheck disable=SC2034 # used by cloud-down.sh and cloud-up.sh
ROW_COUNTS=/$PROJECT/operator/row-counts

# Two Cloudflare tokens: one that edits (your laptop and the apply job) and one that only reads,
# for the plan jobs, which set CLOUDFLARE_TOKEN_NAME=cloudflare-read-token (infra.yml).
CLOUDFLARE_TOKEN_NAME=${CLOUDFLARE_TOKEN_NAME:-cloudflare-api-token}

# The CA certificate that the load balancer checks Cloudflare against (scripts/origin-cert.sh).
export ORIGIN_CA_KEY=origin-pull/ca.pem

# Terraform cannot read `aws login` credentials yet. On a laptop it uses the profile
# roombook-tf, whose credential_process asks the AWS CLI for the current login credentials
# (make aws-profile creates it). CI has OIDC credentials in the environment instead.
TF_PROFILE=${TF_AWS_PROFILE:-roombook-tf}
use_tf_profile() {
  [[ -z ${GITHUB_ACTIONS:-} && -z ${AWS_ACCESS_KEY_ID:-} ]]
}

# Everything a stack needs before Terraform runs: the Cloudflare token, the alert e-mail and
# the anomaly monitor, read from AWS so that nothing secret sits in a file or a CI variable.
tf_env() {
  local stack=$1
  if use_tf_profile; then
    aws configure get credential_process --profile "$TF_PROFILE" > /dev/null ||
      die "AWS profile $TF_PROFILE is missing. Run: make aws-profile"
  fi
  if [[ -z ${CLOUDFLARE_API_TOKEN:-} ]]; then
    CLOUDFLARE_API_TOKEN=$(parameter "/$PROJECT/operator/$CLOUDFLARE_TOKEN_NAME") ||
      die "No Cloudflare token. Set it once with: make param-set name=/$PROJECT/operator/$CLOUDFLARE_TOKEN_NAME"
    export CLOUDFLARE_API_TOKEN
  fi
  if [[ $stack == platform ]]; then
    # The servers configure themselves from this commit (platform/servers.tf). In a shallow clone
    # git can name a newer one, and then every server would be replaced for nothing.
    TF_VAR_server_commit=$(git log -1 --format=%H -- ansible)
    export TF_VAR_server_commit
    [[ $(git rev-parse --is-shallow-repository) == false ]] ||
      warn "this clone has no history, so $TF_VAR_server_commit may not be the last commit of ansible/ (git fetch --unshallow)"
  fi
  if [[ $stack == foundation ]]; then
    if [[ -z ${TF_VAR_alert_email:-} ]]; then
      TF_VAR_alert_email=$(parameter "/$PROJECT/operator/alert-email") ||
        die "No alert e-mail. Set it once with: make param-set name=/$PROJECT/operator/alert-email"
      export TF_VAR_alert_email
    fi
    # An account can have only one AWS services anomaly monitor, and AWS creates one in many
    # new accounts. Reuse it if it exists; otherwise foundation creates roombook-services.
    local arn
    arn=$(aws_text ce get-anomaly-monitors --region us-east-1 \
      --query "AnomalyMonitors[?MonitorType=='DIMENSIONAL' && MonitorDimension=='SERVICE' && MonitorName!='$PROJECT-services'].MonitorArn | [0]")
    [[ $arn == None ]] && arn=""
    export TF_VAR_existing_anomaly_monitor_arn=$arn
    # Saving a Session Manager preference in the console creates this document; then adopt it.
    export TF_VAR_session_preferences_exist=false
    if [[ -n $(aws_text ssm list-documents --filters Key=Name,Values=SSM-SessionManagerRunShell Key=Owner,Values=Self \
      --query 'DocumentIdentifiers[].Name') ]]; then
      TF_VAR_session_preferences_exist=true
    fi
  fi
}

# tf <stack> <terraform arguments...>: init against the state bucket, then run Terraform.
tf() {
  local stack=$1
  shift
  local dir=infra/terraform/$stack
  [[ -d $dir ]] || die "no stack $stack"
  # Terraform leaves the state here when it cannot save it, because the login has ended. Without it
  # the next run would not know what this one built: cloud-down would leave the database running.
  [[ ! -f $dir/errored.tfstate || $1 == state || $1 == force-unlock ]] ||
    die "the last run could not save its state. First: scripts/tf.sh $stack state push errored.tfstate, then: rm $dir/errored.tfstate"
  local -a env=()
  use_tf_profile && env=(env "AWS_PROFILE=$TF_PROFILE")
  local bucket
  bucket=$(state_bucket)
  if [[ ! -f $dir/.terraform/terraform.tfstate ]] || ! grep -q "$bucket" "$dir/.terraform/terraform.tfstate"; then
    ${env[@]+"${env[@]}"} terraform -chdir="$dir" init -input=false -reconfigure -backend-config="bucket=$bucket" > /dev/null
  fi
  ${env[@]+"${env[@]}"} terraform -chdir="$dir" "$@"
}
