# The servers' IAM role. It lives here, not in platform/, so it already exists when the first
# server of a session launches: IAM is eventually consistent, and an instance profile created
# seconds earlier can make a launch fail.

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "server" {
  name                 = "${var.project}-server"
  description          = "RoomBook EC2 servers: Systems Manager and their own parameters"
  assume_role_policy   = data.aws_iam_policy_document.ec2_assume.json
  max_session_duration = 3600
  permissions_boundary = aws_iam_policy.boundary.arn
}

resource "aws_iam_instance_profile" "server" {
  name = "${var.project}-server"
  role = aws_iam_role.server.name
}

# Session Manager and Run Command instead of SSH: no open port, every session is an IAM identity.
resource "aws_iam_role_policy_attachment" "server_ssm" {
  role       = aws_iam_role.server.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "server" {
  statement {
    sid       = "ReadOwnParameters"
    actions   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    resources = [for env in var.environments : "${local.param_arn}/${env}/*"]
  }

  # AmazonSSMManagedInstanceCore allows GetParameter on every parameter in the account, the
  # Cloudflare edit token included. An explicit deny is the only way to take that back.
  statement {
    sid     = "NoOtherParameters"
    effect  = "Deny"
    actions = ["ssm:GetParameter", "ssm:GetParameters"]
    not_resources = concat(
      [for env in sort(tolist(var.environments)) : "${local.param_arn}/${env}/*"],
      ["arn:${local.partition}:ssm:${var.region}::parameter/aws/service/*"],
    )
  }

  # At the end of its first boot a server asks for traffic (platform/servers.tf).
  statement {
    sid       = "JoinTheGroup"
    actions   = ["autoscaling:CompleteLifecycleAction"]
    resources = ["arn:${local.partition}:autoscaling:${var.region}:${local.account_id}:autoScalingGroup:*:autoScalingGroupName/${var.project}"]
  }

  # The SSM agent uploads shell logs and deploy output. It can add a log, not read or delete one.
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["s3:PutObject"]
    resources = ["${local.audit_bucket_arn}/session-manager/*", "${local.audit_bucket_arn}/run-command/*"]
  }

  # The agent refuses to upload a shell log before it has seen that the bucket is encrypted.
  statement {
    sid       = "CheckLogEncryption"
    actions   = ["s3:GetEncryptionConfiguration"]
    resources = [local.audit_bucket_arn]
  }

  # SecureString values are encrypted with the AWS managed key aws/ssm. Its key policy already
  # lets any role in the account decrypt through Parameter Store, so no kms:Decrypt is needed.
  # Backups need no permission here either: RDS takes them itself.
}

resource "aws_iam_role_policy" "server" {
  name   = "own-parameters-and-logs"
  role   = aws_iam_role.server.id
  policy = data.aws_iam_policy_document.server.json
}
