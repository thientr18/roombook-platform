# Parameter Store names. Terraform creates each name with a placeholder; you set the real value
# yourself (make params, docs/cloud.md), so no secret is ever typed into a file, a chat or a
# pull request.
#
# value_wo is write-only: Terraform sends the placeholder once and never stores or reads the
# value, so the state file holds no secret, and changing a value with put-parameter is not drift.
#
#   /roombook/<env>/...       the app secrets of staging and production; the server reads them
#   /roombook/shared/...      the Cloudflare origin certificate (Day 3); the server reads them
#   /roombook/<env>/release   the image digest each environment should run (Day 4)
#   /roombook/operator/...    for you and CI only, never the server: Cloudflare token, alert
#                             e-mail. Created by hand before the first apply (docs/cloud.md).

locals {
  placeholder = "unset"

  app_secrets = {
    "postgres-password"  = "PostgreSQL password of the roombook user"
    "redis-password"     = "Redis password"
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

  shared_secrets = {
    "/${var.project}/shared/origin-certificate" = "Cloudflare origin certificate (PEM), for both host names"
    "/${var.project}/shared/origin-private-key" = "Private key of the Cloudflare origin certificate (PEM)"
  }
}

resource "aws_ssm_parameter" "secret" {
  for_each = merge(local.env_secrets, local.shared_secrets)

  name        = each.key
  description = each.value
  type        = "SecureString" # encrypted with the AWS managed key aws/ssm
  tier        = "Standard"     # free; 4 KB is enough for a PEM certificate or an EC key

  value_wo         = local.placeholder
  value_wo_version = 1
}

resource "aws_ssm_parameter" "release" {
  for_each = var.environments

  name        = "/${var.project}/${each.key}/release"
  description = "${each.key}: image digest to run. Written by release.yml, read by cloud-up"
  type        = "String"
  tier        = "Standard"

  value_wo         = "none"
  value_wo_version = 1
}
