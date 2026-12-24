variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  description = "VPC CIDR allowed to connect to Redis."
  type        = string
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "node_type" {
  description = "ElastiCache node type."
  type        = string
}

variable "engine_version" {
  description = "Redis engine version."
  type        = string
}

variable "replica_count" {
  description = "Number of replicas next to the primary node. 1 or more for Multi-AZ failover."
  type        = number
  default     = 1

  validation {
    condition     = var.replica_count >= 1
    error_message = "replica_count must be 1 or more for automatic failover."
  }
}

variable "parameter_group_name" {
  type    = string
  default = "default.redis7"
}

variable "port" {
  type    = number
  default = 6379
}
