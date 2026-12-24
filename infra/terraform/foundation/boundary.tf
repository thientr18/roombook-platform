# The permissions boundary: the most that any roombook-* role can do, whatever policies it carries.
#
# Terraform in CI has to create roles, and whoever can create a role can normally give it more
# rights than they have themselves. The boundary closes that: the apply role can only create or
# change roles that carry this same boundary, and it cannot change the boundary.
#
# It also keeps three things out of CI's reach, so that a bad merge cannot remove its own guards:
# the boundary, the GitHub roles with their trust policies, and the audit trail. Those change only
# from your laptop (make foundation-apply); infra.yml says so when a plan touches them.

locals {
  iam_arn      = "arn:${local.partition}:iam::${local.account_id}"
  boundary_arn = "${local.iam_arn}:policy/${var.project}-boundary"
}

data "aws_iam_policy_document" "boundary" {
  # Like PowerUserAccess: every service except identities, the organization and the account.
  statement {
    sid         = "EverythingButIdentity"
    not_actions = ["iam:*", "organizations:*", "account:*"]
    resources   = ["*"]
  }

  statement {
    sid       = "ReadIdentity"
    actions   = ["iam:Get*", "iam:List*", "organizations:Describe*", "account:Get*", "account:List*"]
    resources = ["*"]
  }

  statement {
    sid     = "ProjectIdentity"
    actions = ["iam:*"]
    resources = [
      "${local.iam_arn}:role/${var.project}-*",
      "${local.iam_arn}:instance-profile/${var.project}-*",
      "${local.iam_arn}:policy/${var.project}-*",
    ]
  }

  # The load balancer, Auto Scaling, RDS and ElastiCache each create their own role on first use.
  statement {
    sid       = "ServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["${local.iam_arn}:role/aws-service-role/*"]
  }

  # A role without this boundary can be neither created nor given a policy.
  statement {
    sid    = "RolesCarryTheBoundary"
    effect = "Deny"
    actions = [
      "iam:CreateRole",
      "iam:PutRolePermissionsBoundary",
      "iam:AttachRolePolicy",
      "iam:PutRolePolicy",
    ]
    resources = ["*"]
    condition {
      test     = "StringNotEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.boundary_arn]
    }
  }

  statement {
    sid       = "BoundaryStaysOn"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary"]
    resources = ["*"]
  }

  # Every write, spelled by its verb: reads stay allowed, so a plan still works.
  statement {
    sid    = "GuardsChangeFromTheLaptop"
    effect = "Deny"
    actions = [
      "iam:Add*", "iam:Attach*", "iam:Create*", "iam:Delete*", "iam:Detach*", "iam:PassRole", "iam:Put*",
      "iam:Remove*", "iam:Set*", "iam:Tag*", "iam:Untag*", "iam:Update*",
    ]
    resources = [
      local.boundary_arn,
      "${local.iam_arn}:role/${var.project}-gha-*",
      "${local.iam_arn}:oidc-provider/${local.oidc_host}",
    ]
  }

  statement {
    sid    = "AuditTrailStaysOn"
    effect = "Deny"
    actions = [
      "cloudtrail:DeleteTrail",
      "cloudtrail:PutEventSelectors",
      "cloudtrail:StopLogging",
      "cloudtrail:UpdateTrail",
    ]
    resources = [local.trail_arn]
  }

  statement {
    sid    = "AuditBucketStaysAsItIs"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket*",
      "s3:DeleteObject*",
      "s3:PutBucket*",
      "s3:PutLifecycleConfiguration",
    ]
    resources = [local.audit_bucket_arn, "${local.audit_bucket_arn}/*"]
  }

  # Only the CloudTrail service itself writes its logs.
  statement {
    sid       = "NobodyWritesTrailLogs"
    effect    = "Deny"
    actions   = ["s3:PutObject*"]
    resources = ["${local.audit_bucket_arn}/AWSLogs/*"]
  }
}

resource "aws_iam_policy" "boundary" {
  name        = "${var.project}-boundary"
  description = "Permissions boundary of every ${var.project}-* role"
  policy      = data.aws_iam_policy_document.boundary.json
}
