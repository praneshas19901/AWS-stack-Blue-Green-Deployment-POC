variable "name" {
  type = string
}

variable "engine_version" {
  type = string
}

variable "instance_class" {
  type = string
}

variable "instance_count" {
  description = "Instances per cluster, spread over the availability zones."
  type        = number
  default     = 2
}

variable "database_name" {
  type = string
}

variable "master_username" {
  type = string
}

variable "backup_retention_days" {
  type = number
}

variable "enable_deletion_protection" {
  type = bool
}

variable "primary_vpc_id" {
  type = string
}

variable "secondary_vpc_id" {
  type = string
}

variable "primary_private_subnet_ids" {
  type = list(string)
}

variable "secondary_private_subnet_ids" {
  type = list(string)
}

variable "primary_vpc_cidr" {
  description = "VPC CIDR allowed to connect to the writer."
  type        = string
}

variable "secondary_vpc_cidr" {
  description = "VPC CIDR allowed to connect to the secondary."
  type        = string
}

variable "port" {
  type    = number
  default = 5432
}

variable "replication_lag_alarm_ms" {
  description = "Alarm when cross-region replication lag passes this value."
  type        = number
  default     = 2000
}

variable "secondary_region" {
  description = "Region that gets a copy of the master secret."
  type        = string
}

variable "master_password_version" {
  description = "Raise this number to create and apply a new master password."
  type        = number
  default     = 1
}
