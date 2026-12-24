variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "certificate_arn" {
  description = "ACM certificate in this region for the ALB listeners."
  type        = string
}

variable "app_port" {
  description = "Port the ECS tasks listen on."
  type        = number
}

variable "prod_listener_port" {
  type    = number
  default = 443
}

variable "test_listener_port" {
  type    = number
  default = 8443
}

variable "domain_name" {
  description = "Site domain. The maintenance preview uses a name below it."
  type        = string
}

variable "allowed_cidrs" {
  description = "Networks that may reach both listeners directly."
  type        = list(string)
  default     = []
}

variable "maintenance_port" {
  description = "Container port of the static maintenance page."
  type        = number
  default     = 80
}

variable "health_check_path" {
  type    = string
  default = "/health"
}

variable "deletion_protection" {
  type    = bool
  default = true
}
