# The bucket that holds the Terraform state of both stacks, the saved plans waiting for approval
# (plans/) and the CA certificate of the origin pulls (origin-pull/ca.pem, scripts/origin-cert.sh).
#
# Chicken and egg: this stack keeps its own state in this bucket. scripts/bootstrap.sh creates the
# bucket once with the AWS CLI; the import block below then adopts it, so from the first apply on
# Terraform owns its settings like any other resource. Importing an already-managed resource does
# nothing, so the block can stay.

locals {
  state_bucket = "${var.project}-tfstate-${local.account_id}"
}

import {
  to = aws_s3_bucket.state
  id = local.state_bucket
}

# trivy:ignore:AVD-AWS-0089 No access logging: a log bucket for a one-person project costs more attention than it gives; CloudTrail records who changed the bucket.
resource "aws_s3_bucket" "state" {
  bucket = local.state_bucket

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled" # a broken state file can be rolled back to the previous version
  }
}

# trivy:ignore:AVD-AWS-0132 SSE-S3 is enough: IAM decides who reads the state, and the state holds no secret values (they are write-only).
resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    object_ownership = "BucketOwnerEnforced" # no ACLs at all
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "old-state-versions"
    status = "Enabled"
    filter {}

    noncurrent_version_expiration {
      noncurrent_days           = 90
      newer_noncurrent_versions = 20
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  # A saved plan (scripts/plan-save.sh) is useless once the state has moved on.
  rule {
    id     = "saved-plans"
    status = "Enabled"
    filter {
      prefix = "plans/"
    }

    expiration {
      days = 7
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.tls_only.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}

# The bucket refuses any request that is not over TLS.
data "aws_iam_policy_document" "tls_only" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]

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
}
