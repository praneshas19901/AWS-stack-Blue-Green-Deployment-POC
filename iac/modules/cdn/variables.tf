variable "name" {
  type = string
}

variable "domain_name" {
  description = "Viewer domain, for example www.example.com."
  type        = string
}

variable "certificate_arn" {
  description = "ACM certificate in us-east-1 for the viewer domain."
  type        = string
}

variable "primary_origin_domain" {
  description = "Hostname that points at the primary region ALB."
  type        = string
}

variable "secondary_origin_domain" {
  description = "Hostname that points at the secondary region ALB."
  type        = string
}

variable "active_origin_domain" {
  description = "Hostname that points at the healthy region (DNS failover)."
  type        = string
}

variable "error_page_domain" {
  description = "Regional domain name of the S3 bucket with the error page."
  type        = string
}

variable "error_page_path" {
  description = "Path of the error page in the bucket, with a leading slash."
  type        = string
}
