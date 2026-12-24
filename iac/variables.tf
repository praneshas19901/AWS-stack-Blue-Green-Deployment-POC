variable "project" {
  description = "Short project name used in resource names."
  type        = string
  default     = "webapp"
}

variable "environment" {
  description = "Environment name (for example prod, staging)."
  type        = string
  default     = "prod"
}

variable "primary_region" {
  description = "First AWS region (live cluster and Aurora writer)."
  type        = string
  default     = "eu-west-1"
}

variable "secondary_region" {
  description = "Second AWS region (standby cluster and Aurora secondary)."
  type        = string
  default     = "us-west-2"
}

variable "cdn_region" {
  description = "Region for CloudFront certificate and CloudFront WAF. Keep us-east-1."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = var.cdn_region == "us-east-1"
    error_message = "CloudFront certificates and CloudFront WAF must be in us-east-1."
  }
}

variable "domain_name" {
  description = "Public domain of the website (for example www.example.com)."
  type        = string
}

variable "hosted_zone_id" {
  description = "Route 53 hosted zone ID that holds domain_name."
  type        = string
}

variable "primary_vpc_cidr" {
  description = "VPC CIDR block for the primary region."
  type        = string
  default     = "10.10.0.0/16"
}

variable "secondary_vpc_cidr" {
  description = "VPC CIDR block for the secondary region."
  type        = string
  default     = "10.20.0.0/16"
}

variable "nat_gateway_count" {
  description = "NAT gateways per region. 2 puts one in each availability zone, so one zone failure does not stop egress."
  type        = number
  default     = 2

  validation {
    condition     = var.nat_gateway_count >= 1 && var.nat_gateway_count <= 2
    error_message = "nat_gateway_count must be 1 or 2."
  }
}

# ---------------------------------------------------------------------------
# Compute platform
# ---------------------------------------------------------------------------

variable "compute_platform" {
  description = "Where the containers run in both regions: ecs (ECS on Fargate) or eks (EKS Auto Mode). It has no default on purpose. In CI, scripts/choose-platform.sh sets it."
  type        = string

  validation {
    condition     = contains(["ecs", "eks"], var.compute_platform)
    error_message = "compute_platform must be ecs or eks."
  }
}

variable "eks_kubernetes_version" {
  description = "Kubernetes version of the EKS clusters. Raise it one minor version at a time."
  type        = string
  default     = "1.36"
}

variable "eks_public_access_cidrs" {
  description = "Networks that may reach the Kubernetes API. The GitLab runners need it. IAM still checks every request."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "eks_admin_role_arns" {
  description = "IAM roles that get full access to the EKS clusters, for example your administrators. Do not list the role that runs iac:apply. It has access already."
  type        = list(string)
  default     = []
}

# ---------------------------------------------------------------------------
# Container sizing. The names start with ecs_, but the values are used for the
# pods on EKS too.
# ---------------------------------------------------------------------------

variable "ecs_min_tasks" {
  description = "Minimum tasks (ECS) or pods (EKS) per color and region. The requirement is 4 or more."
  type        = number
  default     = 4

  validation {
    condition     = var.ecs_min_tasks >= 4
    error_message = "ecs_min_tasks must be 4 or more."
  }
}

variable "ecs_max_tasks" {
  description = "Maximum tasks (ECS) or pods (EKS) per color and region when the service scales out."
  type        = number
  default     = 12

  validation {
    condition     = var.ecs_max_tasks >= var.ecs_min_tasks
    error_message = "ecs_max_tasks must be greater than or equal to ecs_min_tasks."
  }
}

variable "ecs_task_cpu" {
  description = "CPU units per task or pod (1024 = 1 vCPU)."
  type        = number
  default     = 512
}

variable "ecs_task_memory" {
  description = "Memory in MiB per task or pod."
  type        = number
  default     = 1024
}

variable "app_port" {
  description = "TCP port the Node.js app listens on."
  type        = number
  default     = 3000
}

variable "ecs_cpu_target_utilization" {
  description = "Average CPU percent that triggers scale out."
  type        = number
  default     = 60
}

# ---------------------------------------------------------------------------
# Listeners and maintenance page
# The live color, the image tags and the maintenance switch are not Terraform
# variables. The scripts in scripts/ own them, so an apply never changes them.
# ---------------------------------------------------------------------------

variable "maintenance_port" {
  description = "Container port of the static maintenance page."
  type        = number
  default     = 80
}

variable "maintenance_page_path" {
  description = "Path of the static maintenance page that Terraform uploads to S3."
  type        = string
  default     = "maintenance/index.html"
}

variable "test_listener_port" {
  description = "ALB port of the test listener (standby target group)."
  type        = number
  default     = 8443
}

variable "prod_listener_port" {
  description = "ALB port of the production listener (live target group)."
  type        = number
  default     = 443
}

variable "alb_allowed_cidrs" {
  description = "Extra networks that may reach both ALB listeners directly, for example an office or a self-hosted runner. CloudFront, Route 53 health checks and the CI runner of a running job do not need an entry."
  type        = list(string)
  default     = []
}

# ---------------------------------------------------------------------------
# Database
# ---------------------------------------------------------------------------

variable "db_name" {
  description = "Initial database name."
  type        = string
  default     = "appdb"
}

variable "db_master_username" {
  description = "Master user name of the Aurora cluster. The password is held in Secrets Manager."
  type        = string
  default     = "appadmin"
}

variable "db_instance_class" {
  description = "Aurora instance class."
  type        = string
  default     = "db.r6g.large"
}

variable "db_instance_count" {
  description = "Aurora instances per cluster, spread over the availability zones. 2 or more keeps the database up when one zone fails."
  type        = number
  default     = 2

  validation {
    condition     = var.db_instance_count >= 2
    error_message = "db_instance_count must be 2 or more for zone failover."
  }
}

variable "db_master_password_version" {
  description = "Raise this number to create and apply a new master password."
  type        = number
  default     = 1
}

variable "db_engine_version" {
  description = "Aurora PostgreSQL engine version. 15.10 is the long term support release of version 15."
  type        = string
  default     = "15.10"
}

variable "db_backup_retention_days" {
  description = "Aurora automated backup retention in days."
  type        = number
  default     = 35
}

variable "enable_deletion_protection" {
  description = "Turn on deletion protection for ALB, Aurora and global cluster."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention in days."
  type        = number
  default     = 30
}

# ---------------------------------------------------------------------------
# Redis cache
# ---------------------------------------------------------------------------

variable "cache_node_type" {
  description = "ElastiCache Redis node type."
  type        = string
  default     = "cache.r7g.large"
}

variable "cache_engine_version" {
  description = "Redis engine version."
  type        = string
  default     = "7.1"
}

variable "cache_replica_count" {
  description = "Redis replicas next to the primary node in each region. 1 or more for Multi-AZ failover."
  type        = number
  default     = 1
}

variable "cache_ttl_seconds" {
  description = "Default cache time to live for the application."
  type        = number
  default     = 30
}
