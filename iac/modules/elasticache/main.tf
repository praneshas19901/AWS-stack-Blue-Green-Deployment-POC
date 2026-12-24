# Redis cache layer, one replication group per region.
#
# The cache is not critical state: if it fails, the app reads PostgreSQL and
# the website keeps running. Two nodes in two availability zones with
# automatic failover keep a cache failure inside one zone from stopping reads.

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.100"
    }
  }
}

locals {
  id = substr("${var.name}-redis", 0, 40)
}

resource "aws_elasticache_subnet_group" "this" {
  name       = local.id
  subnet_ids = var.private_subnet_ids

  tags = { Name = local.id }
}

resource "aws_security_group" "this" {
  name_prefix = "${var.name}-redis-"
  description = "Redis access from the application subnets"
  vpc_id      = var.vpc_id

  ingress {
    description = "Redis from the VPC"
    from_port   = var.port
    to_port     = var.port
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "${var.name}-redis" }
}

resource "aws_elasticache_replication_group" "this" {
  replication_group_id = local.id
  description          = "Query cache in front of Aurora for ${var.name}"

  engine               = "redis"
  engine_version       = var.engine_version
  node_type            = var.node_type
  port                 = var.port
  parameter_group_name = var.parameter_group_name

  # 1 primary + replica_count replicas, spread over the availability zones.
  num_cache_clusters         = var.replica_count + 1
  automatic_failover_enabled = true
  multi_az_enabled           = true

  subnet_group_name  = aws_elasticache_subnet_group.this.name
  security_group_ids = [aws_security_group.this.id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true

  snapshot_retention_limit = 1
  snapshot_window          = "03:00-04:00"
  maintenance_window       = "sun:05:00-sun:06:00"

  apply_immediately = false

  tags = { Name = "${var.name}-redis" }
}
