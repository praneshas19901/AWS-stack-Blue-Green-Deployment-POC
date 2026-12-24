output "bucket_name" {
  value = aws_s3_bucket.this.id
}

output "bucket_arn" {
  value = aws_s3_bucket.this.arn
}

output "website_url" {
  description = "S3 static website endpoint of the maintenance page."
  value       = "http://${aws_s3_bucket_website_configuration.this.website_endpoint}"
}

output "bucket_regional_domain_name" {
  value = aws_s3_bucket.this.bucket_regional_domain_name
}

output "error_page_path" {
  description = "Path of the error page, with a leading slash."
  value       = "/${aws_s3_object.error.key}"
}
