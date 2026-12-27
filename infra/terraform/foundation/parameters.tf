# Parameter Store names. Terraform creates each name with a placeholder; you set the real value
# yourself (make params, docs/cloud.md), so no secret is ever typed into a file, a chat or a
# pull request.
#
# value_wo is write-only: Terraform sends the placeholder once and never stores or reads the
# value, so the state file holds no secret, and changing a value with put-parameter is not drift.
# The other side of it: to change anything else on one of these, such as a description, Terraform
# would have to send a value again, so the apply fails. Leave them as they are once they exist.
#
#   /roombook/<env>/...       the app secrets of staging and production; the servers read them
#   /roombook/<env>/release   the release each environment should run, sha-<commit> (make release)
#   /roombook/operator/...    for you and CI only, never the servers: the Cloudflare edit token
#                             (apply), the Cloudflare read token (plan) and the alert e-mail,
#                             created by hand before the first apply (docs/cloud.md), and
#                             "databases", which make cloud-up writes once both environments
#                             have answered: the end of the first build (platform/first-build.tf),
#                             and "row-counts", which make cloud-down writes for the next cloud-up
#
# platform/ adds, every session, what the servers need to reach the data services:
# /roombook/<env>/database-host, valkey-host and valkey-auth-token (platform/parameters.tf).

locals {
  placeholder = "unset"

  app_secrets = {
    "postgres-password"  = "Password of this environment's own PostgreSQL role on RDS"
    "jwt-secret"         = "JWT signing secret, 32 characters or more"
    "admin-password"     = "Password of the first admin, used by seed"
    "telegram-bot-token" = "Bot token for booking notifications (optional)"
    "telegram-chat-id"   = "Chat that receives booking notifications (optional)"
  }

  env_secrets = merge([
    for env in var.environments : {
      for name, description in local.app_secrets :
      "/${var.project}/${env}/${name}" => "${env}: ${description}"
    }
  ]...)
}

resource "aws_ssm_parameter" "secret" {
  for_each = local.env_secrets

  name        = each.key
  description = each.value
  type        = "SecureString" # encrypted with the AWS managed key aws/ssm
  tier        = "Standard"     # free, up to 4 KB a value

  value_wo         = local.placeholder
  value_wo_version = 1
}

resource "aws_ssm_parameter" "release" {
  for_each = var.environments

  name        = "/${var.project}/${each.key}/release"
  description = "${each.key}: image digest to run. Written by release.yml, read by every server at boot"
  type        = "String"
  tier        = "Standard"

  value_wo         = "none"
  value_wo_version = 1
}
