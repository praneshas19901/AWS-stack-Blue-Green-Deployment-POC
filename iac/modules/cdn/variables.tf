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

variable "log_retention_days" {
  type = number
}
