variable "name" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "alb_security_group_id" {
  type = string
}

variable "blue_target_group_arn" {
  type = string
}

variable "green_target_group_arn" {
  type = string
}

variable "image_blue" {
  type = string
}

variable "image_green" {
  type = string
}

variable "app_port" {
  type = number
}

variable "task_cpu" {
  type = number
}

variable "task_memory" {
  type = number
}

variable "min_tasks" {
  description = "Minimum task count per color. Must be 4 or more."
  type        = number

  validation {
    condition     = var.min_tasks >= 4
    error_message = "min_tasks must be 4 or more."
  }
}

variable "max_tasks" {
  type = number
}

variable "cpu_target_utilization" {
  type = number
}

variable "db_writer_host" {
  description = "Global writer endpoint. It follows a failover by itself."
  type        = string
}

variable "db_reader_host" {
  description = "Reader endpoint of the cluster in this region."
  type        = string
}

variable "db_port" {
  type = number
}

variable "db_name" {
  type = string
}

variable "db_secret_arn" {
  description = "Secret in this region with the JSON keys username and password."
  type        = string
}

variable "redis_host" {
  description = "Endpoint of the local Redis replication group."
  type        = string
}

variable "redis_port" {
  type = number
}

variable "redis_tls" {
  description = "ElastiCache uses in-transit encryption, so the app must use TLS."
  type        = bool
  default     = true
}

variable "cache_ttl_seconds" {
  description = "Default cache time to live for the application."
  type        = number
  default     = 30
}

variable "maintenance_image" {
  description = "Full image URI of the static maintenance page."
  type        = string
}

variable "maintenance_target_group_arn" {
  description = "Target group that the maintenance rule of the production listener uses."
  type        = string
}

variable "maintenance_port" {
  description = "Container port of the static maintenance page."
  type        = number
  default     = 80
}

variable "maintenance_desired_count" {
  description = "Task count of the maintenance service. Keep it warm at 1 or more."
  type        = number
  default     = 1
}

variable "log_retention_days" {
  type = number
}
