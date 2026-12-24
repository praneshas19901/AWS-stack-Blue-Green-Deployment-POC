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

variable "live_color" {
  description = "blue or green. The production listener forwards to this color."
  type        = string

  validation {
    condition     = contains(["blue", "green"], var.live_color)
    error_message = "live_color must be blue or green."
  }
}

variable "maintenance_mode" {
  description = "When true the production listener forwards to the maintenance target group."
  type        = bool
  default     = false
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
