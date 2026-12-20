# Backups of both databases (pgBackRest, Day 5) and the row counts cloud-down records next to
# them. Kept between sessions: this bucket is what lets make cloud-up bring yesterday's bookings back.

# trivy:ignore:AVD-AWS-0089 No access logging: a log bucket for a one-person project costs more attention than it gives; CloudTrail records who changed the bucket.
resource "aws_s3_bucket" "backups" {
  bucket = "${var.project}-backups-${local.account_id}"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "backups" {
  bucket = aws_s3_bucket.backups.id
  versioning_configuration {
    status = "Enabled" # an overwritten or deleted backup file can still be recovered
  }
}

# trivy:ignore:AVD-AWS-0132 SSE-S3 plus pgBackRest's own repository encryption (Day 5); a customer managed KMS key costs 1 USD a month and adds nothing here.
resource "aws_s3_bucket_server_side_encryption_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "backups" {
  bucket                  = aws_s3_bucket.backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "backups" {
  bucket = aws_s3_bucket.backups.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id

  rule {
    id     = "expire-replaced-backup-files"
    status = "Enabled"
    filter {}

    # pgBackRest expires its own backups (two full backups kept, Day 5); this only cleans up the
    # older versions that S3 versioning keeps of files pgBackRest replaced or deleted.
    noncurrent_version_expiration {
      noncurrent_days = 14
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

resource "aws_s3_bucket_policy" "backups" {
  bucket = aws_s3_bucket.backups.id
  policy = data.aws_iam_policy_document.tls_only["backups"].json

  depends_on = [aws_s3_bucket_public_access_block.backups]
}
