terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.100"
    }
  }
}

# ---------------------------------------------------------------------------
# Static web app: an S3 bucket with static website hosting.
# The page file is uploaded by Terraform from maintenance/index.html, so the
# repository file is the source. You can also replace the object yourself.
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "this" {
  bucket_prefix = "${var.name}-maintenance-"
  force_destroy = var.force_destroy

  tags = { Name = "${var.name}-maintenance" }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket = aws_s3_bucket.this.id

  block_public_acls       = true
  block_public_policy     = false
  ignore_public_acls      = true
  restrict_public_buckets = false
}

resource "aws_s3_bucket_website_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  index_document { suffix = "index.html" }
  error_document { key = "index.html" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

data "aws_iam_policy_document" "public_read" {
  statement {
    sid       = "PublicReadOfMaintenancePage"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.this.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

resource "aws_s3_bucket_policy" "public_read" {
  bucket = aws_s3_bucket.this.id
  policy = data.aws_iam_policy_document.public_read.json

  depends_on = [aws_s3_bucket_public_access_block.this]
}

resource "aws_s3_object" "index" {
  bucket       = aws_s3_bucket.this.id
  key          = "index.html"
  source       = var.index_html_path
  etag         = filemd5(var.index_html_path)
  content_type = "text/html; charset=utf-8"

  tags = { Name = "maintenance-page" }
}

# Error page for CloudFront. It must not depend on a running region.
resource "aws_s3_object" "error" {
  bucket        = aws_s3_bucket.this.id
  key           = "_static/error.html"
  source        = var.error_html_path
  etag          = filemd5(var.error_html_path)
  content_type  = "text/html; charset=utf-8"
  cache_control = "public, max-age=300"

  tags = { Name = "error-page" }
}
