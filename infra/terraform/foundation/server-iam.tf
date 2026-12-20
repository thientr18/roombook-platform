# The server's IAM role. It lives here, not in platform/, because it must outlive the server:
# a bucket or key policy that names a role stores the role's unique ID, so a role re-created
# every session would no longer match it.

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
  description          = "RoomBook EC2 server: Systems Manager, its own secrets, the backup bucket"
  assume_role_policy   = data.aws_iam_policy_document.ec2_assume.json
  max_session_duration = 3600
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
    sid     = "ReadOwnParameters"
    actions = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    # Not /roombook/operator/*: the server never sees the Cloudflare token.
    resources = concat(
      [for env in var.environments : "${local.param_arn}/${env}/*"],
      ["${local.param_arn}/shared/*"],
    )
  }

  # SecureString values are encrypted with the AWS managed key aws/ssm. Its key policy already
  # lets any role in the account decrypt through Parameter Store, so no kms:Decrypt is needed.

  statement {
    sid       = "ListBackupBucket"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [aws_s3_bucket.backups.arn]
  }

  statement {
    sid       = "ReadWriteBackups"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.backups.arn}/*"]
  }
}

resource "aws_iam_role_policy" "server" {
  name   = "parameters-and-backups"
  role   = aws_iam_role.server.id
  policy = data.aws_iam_policy_document.server.json
}
