#!/usr/bin/env bash
# Once per AWS account: create the Terraform state bucket, check the operator parameters, make
# Cloudflare's client certificate, then plan and apply foundation/ (Terraform asks for yes after
# showing the plan).
# Safe to run again: every step checks first.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws terraform

arn=$(aws_text sts get-caller-identity --query Arn) || die "AWS does not know you. Run: aws login --profile roombook"
[[ $arn == *":root" ]] && die "you are signed in as the root user; use your IAM user (aws login --profile roombook)"
log "Account $(account_id), signed in as $arn, region $AWS_REGION"

bucket=$(state_bucket)
if aws s3api head-bucket --bucket "$bucket" 2> /dev/null; then
  log "State bucket $bucket exists"
else
  log "Creating state bucket $bucket"
  aws s3api create-bucket --bucket "$bucket" --create-bucket-configuration "LocationConstraint=$AWS_REGION" > /dev/null
  aws s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  aws s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
  aws s3api put-bucket-encryption --bucket "$bucket" --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
  # From here on foundation/ owns the bucket's settings (import block in state.tf).
fi

missing=0
for name in cloudflare-api-token cloudflare-read-token alert-email; do
  if ! aws ssm get-parameter --name "/$PROJECT/operator/$name" > /dev/null 2>&1; then
    warn "missing: make param-set name=/$PROJECT/operator/$name"
    missing=1
  fi
done
((missing == 0)) || die "set the parameters above, then run make bootstrap again"

if aws s3api head-object --bucket "$bucket" --key "$ORIGIN_CA_KEY" > /dev/null 2>&1; then
  log "Cloudflare's client certificate exists"
else
  "$ROOT/scripts/origin-cert.sh"
fi

log "terraform apply on foundation/ (read the plan, then answer yes)"
"$ROOT/scripts/tf.sh" foundation apply
