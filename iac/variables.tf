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
# ECS sizing
# ---------------------------------------------------------------------------

variable "ecs_min_tasks" {
  description = "Minimum ECS tasks per region. The requirement is 4 or more."
  type        = number
  default     = 4

  validation {
    condition     = var.ecs_min_tasks >= 4
    error_message = "ecs_min_tasks must be 4 or more."
  }
}

variable "ecs_max_tasks" {
  description = "Maximum ECS tasks per region when the service scales out."
  type        = number
  default     = 12

  validation {
    condition     = var.ecs_max_tasks >= var.ecs_min_tasks
    error_message = "ecs_max_tasks must be greater than or equal to ecs_min_tasks."
  }
}

variable "ecs_task_cpu" {
  description = "Fargate CPU units per task (1024 = 1 vCPU)."
  type        = number
  default     = 512
}

variable "ecs_task_memory" {
  description = "Fargate memory in MiB per task."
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
# Blue-green
# ---------------------------------------------------------------------------

variable "live_color" {
  description = "Target group that the production listener sends traffic to. The other color is the standby."
  type        = string
  default     = "blue"

  validation {
    condition     = contains(["blue", "green"], var.live_color)
    error_message = "live_color must be blue or green."
  }
}

variable "image_tag_blue" {
  description = "Container image tag deployed to the blue service."
  type        = string
  default     = "bootstrap"
}

variable "image_tag_green" {
  description = "Container image tag deployed to the green service."
  type        = string
  default     = "bootstrap"
}

# ---------------------------------------------------------------------------
# Maintenance page
# ---------------------------------------------------------------------------

variable "maintenance_mode" {
  description = "When true the production listener sends traffic to the static maintenance page instead of the live color."
  type        = bool
  default     = false
}

variable "maintenance_image_tag" {
  description = "Image tag of the maintenance page in the ECR repository."
  type        = string
  default     = "maintenance"
}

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

variable "db_writer_endpoint_override" {
  description = "Writer host name that the db.<domain> record points at. Set by scripts/db-failover.sh after a promotion. Leave empty for normal use."
  type        = string
  default     = ""
}

variable "db_engine_version" {
  description = "Aurora PostgreSQL engine version."
  type        = string
  default     = "15.4"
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
