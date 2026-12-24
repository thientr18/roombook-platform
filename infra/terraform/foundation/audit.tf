# Who did what, kept for a year in a bucket that no RoomBook role can empty (boundary.tf):
#
#   AWSLogs/          CloudTrail: every management call in the account, and every write to the
#                     Terraform state. The event history alone goes back only 90 days.
#   session-manager/  what was typed and shown in each Session Manager shell
#   run-command/      the full output of each deploy
#
# The first copy of management events is free; the rest is a few cents a month.

locals {
  audit_bucket     = "${var.project}-audit-${local.account_id}"
  audit_bucket_arn = "arn:${local.partition}:s3:::${local.audit_bucket}"
  trail_arn        = "arn:${local.partition}:cloudtrail:${var.region}:${local.account_id}:trail/${var.project}"
}

# trivy:ignore:AVD-AWS-0089 No access logging: this is the log bucket.
resource "aws_s3_bucket" "audit" {
  bucket = local.audit_bucket

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "audit" {
  bucket = aws_s3_bucket.audit.id
  versioning_configuration {
    status = "Enabled" # an overwritten log keeps its first version
  }
}

# trivy:ignore:AVD-AWS-0132 SSE-S3 is enough: IAM decides who reads the logs, and a customer managed key costs 1 USD a month.
resource "aws_s3_bucket_server_side_encryption_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "audit" {
  bucket                  = aws_s3_bucket.audit.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "audit" {
  bucket = aws_s3_bucket.audit.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id

  rule {
    id     = "one-year"
    status = "Enabled"
    filter {}

    expiration {
      days = 365
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

data "aws_iam_policy_document" "audit_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [local.audit_bucket_arn, "${local.audit_bucket_arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # CloudTrail, and only on behalf of this one trail.
  statement {
    sid       = "TrailChecksTheBucket"
    actions   = ["s3:GetBucketAcl"]
    resources = [local.audit_bucket_arn]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }

  statement {
    sid       = "TrailWritesItsLogs"
    actions   = ["s3:PutObject"]
    resources = ["${local.audit_bucket_arn}/AWSLogs/${local.account_id}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
  }
}

resource "aws_s3_bucket_policy" "audit" {
  bucket = aws_s3_bucket.audit.id
  policy = data.aws_iam_policy_document.audit_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.audit]
}

# trivy:ignore:AVD-AWS-0015 SSE-S3, like the bucket.
# trivy:ignore:AVD-AWS-0162 No CloudWatch Logs copy: nobody is paged on these events; they are read after the fact, from S3.
resource "aws_cloudtrail" "main" {
  name           = var.project
  s3_bucket_name = aws_s3_bucket.audit.id

  is_multi_region_trail         = true # IAM and sign-in events are recorded in us-east-1
  include_global_service_events = true
  enable_log_file_validation    = true # signed digests: a changed or missing log file shows

  advanced_event_selector {
    name = "Management events"
    field_selector {
      field  = "eventCategory"
      equals = ["Management"]
    }
  }

  advanced_event_selector {
    name = "Writes to the Terraform state"
    field_selector {
      field  = "eventCategory"
      equals = ["Data"]
    }
    field_selector {
      field  = "resources.type"
      equals = ["AWS::S3::Object"]
    }
    field_selector {
      field       = "resources.ARN"
      starts_with = ["${aws_s3_bucket.state.arn}/"]
    }
    field_selector {
      field  = "readOnly"
      equals = ["false"]
    }
  }

  depends_on = [aws_s3_bucket_policy.audit]
}

# Session Manager's preferences for the region. The name is fixed by AWS, so this applies to every
# shell, from make session, the CLI or the console. The log is uploaded when the session ends.
#
# Saving any Session Manager preference in the console creates this document too. scripts/tf.sh
# checks for it, and the import block then adopts it instead of failing on "already exists".
import {
  for_each = var.session_preferences_exist ? toset(["SSM-SessionManagerRunShell"]) : toset([])
  to       = aws_ssm_document.session_preferences
  id       = each.value
}

resource "aws_ssm_document" "session_preferences" {
  name            = "SSM-SessionManagerRunShell"
  document_type   = "Session"
  document_format = "JSON"

  content = jsonencode({
    schemaVersion = "1.0"
    description   = "Session Manager preferences: log every shell to S3"
    sessionType   = "Standard_Stream"
    inputs = {
      s3BucketName                = local.audit_bucket
      s3KeyPrefix                 = "session-manager"
      s3EncryptionEnabled         = true
      cloudWatchLogGroupName      = ""
      cloudWatchEncryptionEnabled = true
      cloudWatchStreamingEnabled  = false
      kmsKeyId                    = ""
      runAsEnabled                = false
      runAsDefaultUser            = ""
      idleSessionTimeout          = "20"
      maxSessionDuration          = ""
      shellProfile                = { linux = "", windows = "" }
    }
  })

  depends_on = [aws_s3_bucket_policy.audit]
}
