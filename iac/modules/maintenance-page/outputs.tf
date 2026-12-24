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
