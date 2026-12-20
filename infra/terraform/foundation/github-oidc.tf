# GitHub Actions gets short-lived AWS credentials through OIDC: no AWS key is stored anywhere.
# Each role trusts only this repository, and only the branch, event or environment that needs it
# (the token's sub claim). Without that pin, any GitHub repository could assume the role.
#
#   roombook-gha-plan    pull requests and main: read-only, for terraform plan (infra.yml)
#   roombook-gha-apply   the infra environment only, after your approval: terraform apply
#   roombook-gha-deploy  the staging and production environments: Run Command on the server (Day 4)

locals {
  oidc_host = "token.actions.githubusercontent.com"
  repo_sub  = "repo:${var.github_repository}"
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
  # No thumbprint: AWS checks GitHub's certificate against its own trusted CAs.
}

data "aws_iam_policy_document" "github_trust" {
  for_each = {
    plan   = ["${local.repo_sub}:pull_request", "${local.repo_sub}:ref:refs/heads/main"]
    apply  = ["${local.repo_sub}:environment:infra"]
    deploy = [for env in sort(tolist(var.environments)) : "${local.repo_sub}:environment:${env}"]
  }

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
      values   = each.value
    }
  }
}

resource "aws_iam_role" "github" {
  for_each = data.aws_iam_policy_document.github_trust

  name                 = "${var.project}-gha-${each.key}"
  description          = "GitHub Actions (${var.github_repository}): ${each.key}"
  assume_role_policy   = each.value.json
  max_session_duration = 3600
}

# --- plan: read everything, change nothing --------------------------------------------------

resource "aws_iam_role_policy_attachment" "plan_read_only" {
  role       = aws_iam_role.github["plan"].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan" {
  statement {
    sid       = "StateLockFile"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/*.tflock"]
  }

  statement {
    sid       = "OperatorParameters"
    actions   = ["ssm:GetParameter"]
    resources = ["${local.param_arn}/operator/*"]
  }

  # ReadOnlyAccess can read every parameter. A pull request runs code from its branch, so the
  # app secrets and the origin key are explicitly out of reach of this role.
  statement {
    sid       = "NoAppSecrets"
    effect    = "Deny"
    actions   = ["ssm:GetParameter*"]
    resources = concat([for env in var.environments : "${local.param_arn}/${env}/*"], ["${local.param_arn}/shared/*"])
  }

  statement {
    sid       = "NoBackups"
    effect    = "Deny"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.backups.arn}/*"]
  }
}

resource "aws_iam_role_policy" "plan" {
  name   = "state-lock-and-limits"
  role   = aws_iam_role.github["plan"].id
  policy = data.aws_iam_policy_document.plan.json
}

# --- apply: change the infrastructure, behind your approval ---------------------------------
# PowerUserAccess covers every service except IAM and Organizations; IAM is limited to the
# project's own roles, policies and the GitHub OIDC provider. Honest limit: a role named
# roombook-* could still be given broad rights, so this role is only as safe as the review of
# the pull request and the approval in the infra environment.

resource "aws_iam_role_policy_attachment" "apply_power_user" {
  role       = aws_iam_role.github["apply"].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/PowerUserAccess"
}

data "aws_iam_policy_document" "apply" {
  statement {
    sid     = "ProjectIam"
    actions = ["iam:*"]
    resources = [
      "arn:${local.partition}:iam::${local.account_id}:role/${var.project}-*",
      "arn:${local.partition}:iam::${local.account_id}:instance-profile/${var.project}-*",
      "arn:${local.partition}:iam::${local.account_id}:policy/${var.project}-*",
      aws_iam_openid_connect_provider.github.arn,
    ]
  }

  statement {
    sid       = "ReadIam"
    actions   = ["iam:Get*", "iam:List*"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "apply" {
  name   = "project-iam"
  role   = aws_iam_role.github["apply"].id
  policy = data.aws_iam_policy_document.apply.json
}

# --- deploy: run deploy.sh on the RoomBook server, nothing else -----------------------------

data "aws_iam_policy_document" "deploy" {
  statement {
    sid       = "RunShellScriptDocument"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:${local.partition}:ssm:${var.region}::document/AWS-RunShellScript"]
  }

  statement {
    sid       = "OnTheRoomBookServerOnly"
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
    sid       = "DesiredRelease"
    actions   = ["ssm:GetParameter", "ssm:PutParameter"]
    resources = [for env in var.environments : "${local.param_arn}/${env}/release"]
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "run-command-on-roombook"
  role   = aws_iam_role.github["deploy"].id
  policy = data.aws_iam_policy_document.deploy.json
}
