# GitHub Actions gets short-lived AWS credentials through OIDC: no AWS key is stored anywhere.
# Each role trusts only this repository, and only the branch, event or environment that needs it
# (the token's sub claim). Without that pin, any GitHub repository could assume the role.
# And only one workflow (job_workflow_ref): release.yml has a token for main as well, to sign the
# images, and an action in it that turns bad must not read secrets with the role that plans.
#
#   roombook-gha-plan               pull requests: read-only and no secrets, for the plan comment
#   roombook-gha-plan-main          main: read-only, saves the plan that you approve
#   roombook-gha-apply              the infra environment, after your approval: terraform apply
#   roombook-gha-deploy-staging     the staging environment: deploy.sh staging on the servers
#   roombook-gha-deploy-production  the production environment: deploy.sh production
#
# All of them carry the permissions boundary (boundary.tf).

locals {
  oidc_host = "token.actions.githubusercontent.com"
  # repo:<owner>@<owner ID>/<name>@<repository ID>: GitHub's subject format for repositories created
  # after 15 July 2026. Someone who takes over the name later gets other IDs, so no access.
  repo_sub = format("repo:%s@%s/%s@%s",
    split("/", var.github_repository)[0], var.github_ids.owner,
    split("/", var.github_repository)[1], var.github_ids.repository,
  )
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
  # No thumbprint: AWS checks GitHub's certificate against its own trusted CAs.
}

data "aws_iam_policy_document" "github_trust" {
  for_each = merge(
    {
      # The workflow of a pull request is named after its number, so nothing to compare with.
      plan      = { sub = "${local.repo_sub}:pull_request", workflow = [] }
      plan-main = { sub = "${local.repo_sub}:ref:refs/heads/main", workflow = ["infra.yml"] }
      apply     = { sub = "${local.repo_sub}:environment:infra", workflow = ["infra.yml"] }
    },
    {
      for env in var.environments :
      "deploy-${env}" => { sub = "${local.repo_sub}:environment:${env}", workflow = ["release.yml"] }
    },
  )

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = [each.value.sub]
    }
    dynamic "condition" {
      for_each = each.value.workflow
      content {
        test     = "StringEquals"
        variable = "${local.oidc_host}:job_workflow_ref"
        values   = ["${var.github_repository}/.github/workflows/${condition.value}@refs/heads/main"]
      }
    }
  }
}

resource "aws_iam_role" "github" {
  for_each = data.aws_iam_policy_document.github_trust

  name                 = "${var.project}-gha-${each.key}"
  description          = "GitHub Actions (${var.github_repository}): ${each.key}"
  assume_role_policy   = each.value.json
  max_session_duration = 3600
  permissions_boundary = aws_iam_policy.boundary.arn
}

# --- plan: read everything, change nothing --------------------------------------------------
# ReadOnlyAccess can read every parameter, so what a plan role must not see is denied here.
# GetParametersByPath is denied altogether: AWS checks it against the path in the request only, so
# asking for /roombook would return the secrets below it whatever else is denied.
# The database admin password is in Secrets Manager, whose GetSecretValue is not in ReadOnlyAccess.

resource "aws_iam_role_policy_attachment" "github_plan_read_only" {
  for_each = toset(["plan", "plan-main"])

  role       = aws_iam_role.github[each.key].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "github_plan_common" {
  statement {
    sid       = "StateLockFile"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/*.tflock"]
  }

  statement {
    sid       = "NoParametersByPath"
    effect    = "Deny"
    actions   = ["ssm:GetParametersByPath"]
    resources = ["*"]
  }

  # Shell logs hold whatever was typed or shown.
  statement {
    sid       = "NoAuditLogs"
    effect    = "Deny"
    actions   = ["s3:GetObject*"]
    resources = ["${local.audit_bucket_arn}/*"]
  }
}

# A pull request runs code from its branch, before anyone has read it. So this role reads only the
# parameters named here: anything new is out of its reach until someone adds it.
# Refreshing an aws_ssm_parameter reads its value, so the pull request plan runs with
# -refresh=false (infra.yml): it compares the code with the state, and the plan on main, which
# you approve, also compares it with AWS.
data "aws_iam_policy_document" "github_plan" {
  source_policy_documents = [data.aws_iam_policy_document.github_plan_common.json]

  statement {
    sid     = "OnlyTheseParameters"
    effect  = "Deny"
    actions = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParameterHistory"]
    not_resources = [
      "${local.param_arn}/operator/alert-email",
      "${local.param_arn}/operator/cloudflare-read-token",
      "arn:${local.partition}:ssm:${var.region}::parameter/aws/service/*",
    ]
  }
}

# Merged code only. It refreshes every resource, and it writes the plan that the apply job runs.
data "aws_iam_policy_document" "github_plan_main" {
  source_policy_documents = [data.aws_iam_policy_document.github_plan_common.json]

  statement {
    sid       = "SavedPlans"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.state.arn}/plans/*"]
  }

  statement {
    sid       = "NoCloudflareEditToken"
    effect    = "Deny"
    actions   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParameterHistory"]
    resources = ["${local.param_arn}/operator/cloudflare-api-token"]
  }
}

resource "aws_iam_role_policy" "github_plan" {
  for_each = {
    plan      = data.aws_iam_policy_document.github_plan.json
    plan-main = data.aws_iam_policy_document.github_plan_main.json
  }

  name   = "plan-limits"
  role   = aws_iam_role.github[each.key].id
  policy = each.value
}

# --- apply: change the infrastructure, behind your approval ---------------------------------
# PowerUserAccess covers every service except IAM and Organizations; IAM is limited to the
# project's own names. The boundary does the rest: this role can neither create a role stronger
# than itself nor change the GitHub roles, the boundary or the audit trail.

resource "aws_iam_role_policy_attachment" "github_apply_power_user" {
  role       = aws_iam_role.github["apply"].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/PowerUserAccess"
}

data "aws_iam_policy_document" "github_apply" {
  statement {
    sid     = "ProjectIam"
    actions = ["iam:*"]
    resources = [
      "${local.iam_arn}:role/${var.project}-*",
      "${local.iam_arn}:instance-profile/${var.project}-*",
      "${local.iam_arn}:policy/${var.project}-*",
    ]
  }

  statement {
    sid       = "ReadIam"
    actions   = ["iam:Get*", "iam:List*"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "github_apply" {
  name   = "project-iam"
  role   = aws_iam_role.github["apply"].id
  policy = data.aws_iam_policy_document.github_apply.json
}

# --- deploy: one role and one command per environment ---------------------------------------
# Each role can send exactly one SSM document, its own (deploy.tf), so the staging job can neither
# deploy to production nor run any other command on the servers. The ARNs are spelled out: taken
# from the resources, they turn unknown whenever those change, and every such plan would also
# "change" these policies, which CI may not do.

data "aws_iam_policy_document" "github_deploy" {
  for_each = var.environments

  statement {
    sid       = "OwnDeployDocument"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:${local.partition}:ssm:${var.region}:${local.account_id}:document/${var.project}-deploy-${each.key}"]
  }

  statement {
    sid       = "OnRoomBookServersOnly"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:${local.partition}:ec2:${var.region}:${local.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Project"
      values   = [var.project]
    }
  }

  statement {
    sid = "FollowTheCommand"
    actions = [
      "ssm:GetCommandInvocation",
      "ssm:ListCommandInvocations",
      "ssm:ListCommands",
      "ssm:DescribeInstanceInformation",
      "ec2:DescribeInstances",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "OwnRelease"
    actions   = ["ssm:GetParameter", "ssm:PutParameter"]
    resources = ["${local.param_arn}/${each.key}/release"]
  }

  # Production tells Telegram what is new (scripts/release-note.sh).
  dynamic "statement" {
    for_each = each.key == "production" ? ["ReleaseNote"] : []
    content {
      sid     = statement.value
      actions = ["ssm:GetParameter"]
      resources = [
        "${local.param_arn}/${each.key}/telegram-bot-token",
        "${local.param_arn}/${each.key}/telegram-chat-id",
      ]
    }
  }
}

resource "aws_iam_role_policy" "github_deploy" {
  for_each = var.environments

  name   = "deploy-${each.key}"
  role   = aws_iam_role.github["deploy-${each.key}"].id
  policy = data.aws_iam_policy_document.github_deploy[each.key].json
}
