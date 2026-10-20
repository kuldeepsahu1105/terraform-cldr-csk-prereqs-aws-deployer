locals {
  bucket_name = var.s3_bucket_name != "" ? lower("${var.prefix}-${var.s3_bucket_name}") : ""
}

resource "aws_s3_bucket" "csk" {
  count = var.create_s3_bucket && local.bucket_name != "" ? 1 : 0

  bucket        = local.bucket_name
  force_destroy = var.prereqs_force_destroy

  tags = merge(var.common_tags, {
    Name = local.bucket_name
  })
}

# ------- S3 Bucket hardening (optional) -------

resource "aws_s3_bucket_versioning" "csk" {
  count = var.create_s3_bucket && var.s3_bucket_advanced_features && local.bucket_name != "" ? 1 : 0

  bucket = aws_s3_bucket.csk[0].id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "csk" {
  count = var.create_s3_bucket && var.s3_bucket_advanced_features && local.bucket_name != "" ? 1 : 0

  bucket = aws_s3_bucket.csk[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "csk" {
  count = var.create_s3_bucket && var.s3_bucket_advanced_features && local.bucket_name != "" ? 1 : 0

  bucket = aws_s3_bucket.csk[0].id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "csk" {
  count = var.create_s3_bucket && var.s3_bucket_advanced_features && local.bucket_name != "" ? 1 : 0

  bucket = aws_s3_bucket.csk[0].id

  rule {
    id     = "expire-noncurrent-versions"
    status = "Enabled"

    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }

  depends_on = [aws_s3_bucket_versioning.csk]
}
