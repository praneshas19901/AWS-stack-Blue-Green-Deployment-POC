variable "domain_name" {
  type = string
}

variable "hosted_zone_id" {
  type = string
}

variable "certificate_tag" {
  description = "Name tag of the certificate. Also used as its CloudFormation name."
  type        = string
}

variable "subject_alternative_names" {
  description = "Extra names to add to the certificate."
  type        = list(string)
  default     = []
}
