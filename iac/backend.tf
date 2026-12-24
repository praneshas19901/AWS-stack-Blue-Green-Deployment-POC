# Remote state in S3 with a DynamoDB lock table.
# The bucket, table and region come from -backend-config in the CI pipeline.
# See README.md (step 1) to create them.
terraform {
  backend "s3" {
    key     = "bluegreen/terraform.tfstate"
    encrypt = true
  }
}
