provider "aws" {
  alias  = "primary"
  region = var.primary_region

  default_tags {
    tags = local.tags
  }
}

provider "aws" {
  alias  = "secondary"
  region = var.secondary_region

  default_tags {
    tags = local.tags
  }
}

# CloudFront viewer certificates and CloudFront WAF must live in us-east-1.
provider "aws" {
  alias  = "cdn"
  region = var.cdn_region

  default_tags {
    tags = local.tags
  }
}
