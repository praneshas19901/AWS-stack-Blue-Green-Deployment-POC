variable "name" {
  description = "Name of the cluster and prefix of its resources."
  type        = string
}

variable "kubernetes_version" {
  type = string
}

variable "private_subnet_ids" {
  description = "Subnets of the nodes and the pods."
  type        = list(string)
}

variable "alb_security_group_id" {
  type = string
}

variable "target_group_arns" {
  description = "Target groups that the cluster may register pods in."
  type        = list(string)
}

variable "app_port" {
  type = number
}

variable "maintenance_port" {
  type = number
}

variable "public_access_cidrs" {
  description = "Networks that may reach the Kubernetes API. IAM still checks every request."
  type        = list(string)
}

variable "admin_role_arns" {
  description = "IAM roles with full access to the cluster, next to the role that creates it."
  type        = list(string)
}

variable "log_retention_days" {
  type = number
}
