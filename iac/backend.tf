# Remote state in S3 with an S3 lock file (no DynamoDB table needed).
# The bucket and region come from -backend-config in the CI pipeline.
# See README.md (section 4.1) to create the bucket.
terraform {
  backend "s3" {
    key          = "bluegreen/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
