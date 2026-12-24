terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = "~> 5.100"
      configuration_aliases = [aws.primary, aws.secondary]
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}

locals {
  family               = "aurora-postgresql${split(".", var.engine_version)[0]}"
  global_id            = "${var.name}-global"
  primary_cluster_id   = "${var.name}-primary"
  secondary_cluster_id = "${var.name}-secondary"
}

# ---------------------------------------------------------------------------
# Network access
# ---------------------------------------------------------------------------

resource "aws_security_group" "primary" {
  provider = aws.primary

  name_prefix = "${var.name}-aurora-primary-"
  description = "Aurora writer access"
  vpc_id      = var.primary_vpc_id

  ingress {
    description = "PostgreSQL from both VPCs"
    from_port   = var.port
    to_port     = var.port
    protocol    = "tcp"
    cidr_blocks = [var.primary_vpc_cidr, var.secondary_vpc_cidr]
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

  tags = { Name = "${var.name}-aurora-primary" }
}

resource "aws_security_group" "secondary" {
  provider = aws.secondary

  name_prefix = "${var.name}-aurora-secondary-"
  description = "Aurora secondary access"
  vpc_id      = var.secondary_vpc_id

  ingress {
    description = "PostgreSQL from both VPCs"
    from_port   = var.port
    to_port     = var.port
    protocol    = "tcp"
    cidr_blocks = [var.primary_vpc_cidr, var.secondary_vpc_cidr]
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

  tags = { Name = "${var.name}-aurora-secondary" }
}

resource "aws_db_subnet_group" "primary" {
  provider = aws.primary

  name       = "${var.name}-primary"
  subnet_ids = var.primary_private_subnet_ids

  tags = { Name = "${var.name}-primary" }
}

resource "aws_db_subnet_group" "secondary" {
  provider = aws.secondary

  name       = "${var.name}-secondary"
  subnet_ids = var.secondary_private_subnet_ids

  tags = { Name = "${var.name}-secondary" }
}

# ---------------------------------------------------------------------------
# Instance parameter groups.
# synchronous_commit = on makes every local commit wait for the writer's log.
# Cross-region replication is storage based (see README).
# ---------------------------------------------------------------------------

resource "aws_db_parameter_group" "primary" {
  provider = aws.primary

  name_prefix = "${var.name}-primary-"
  family      = local.family
  description = "Aurora writer parameters"

  parameter {
    name  = "synchronous_commit"
    value = "on"
  }

  parameter {
    name  = "log_min_duration_statement"
    value = "1000"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_db_parameter_group" "secondary" {
  provider = aws.secondary

  name_prefix = "${var.name}-secondary-"
  family      = local.family
  description = "Aurora secondary parameters"

  parameter {
    name  = "synchronous_commit"
    value = "on"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Master password
# RDS cannot manage the password of a cluster in a global database, so the
# secret is made here and copied to region 2. The password goes through
# ephemeral values and write-only arguments. It is not in the state or the plan.
# ---------------------------------------------------------------------------

ephemeral "random_password" "master" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "master" {
  provider = aws.primary

  name_prefix = "${var.name}-db-master-"
  description = "Aurora master user of ${var.name}"

  replica {
    region = var.secondary_region
  }
}

resource "aws_secretsmanager_secret_version" "master" {
  provider = aws.primary

  secret_id = aws_secretsmanager_secret.master.id
  secret_string_wo = jsonencode({
    username = var.master_username
    password = ephemeral.random_password.master.result
  })
  secret_string_wo_version = var.master_password_version
}

# Read the stored password back, so a repeated apply after an error uses the
# same password for the cluster as the secret has.
ephemeral "aws_secretsmanager_secret_version" "master" {
  provider = aws.primary

  secret_id = aws_secretsmanager_secret_version.master.secret_id
}

# ---------------------------------------------------------------------------
# Encryption keys. An encrypted cross-region cluster needs a key of its region.
# ---------------------------------------------------------------------------

resource "aws_kms_key" "primary" {
  provider = aws.primary

  description         = "Aurora storage of ${local.primary_cluster_id}"
  enable_key_rotation = true
}

resource "aws_kms_key" "secondary" {
  provider = aws.secondary

  description         = "Aurora storage of ${local.secondary_cluster_id}"
  enable_key_rotation = true
}

# ---------------------------------------------------------------------------
# Global cluster: one writer in the primary region, one secondary in region 2
# ---------------------------------------------------------------------------

resource "aws_rds_global_cluster" "this" {
  provider = aws.primary

  global_cluster_identifier = local.global_id
  engine                    = "aurora-postgresql"
  engine_version            = var.engine_version
  database_name             = var.database_name
  storage_encrypted         = true
  deletion_protection       = var.enable_deletion_protection
}

resource "aws_rds_cluster" "primary" {
  provider = aws.primary

  cluster_identifier         = local.primary_cluster_id
  global_cluster_identifier  = aws_rds_global_cluster.this.id
  engine                     = aws_rds_global_cluster.this.engine
  engine_version             = aws_rds_global_cluster.this.engine_version
  engine_mode                = "provisioned"
  database_name              = var.database_name
  master_username            = var.master_username
  master_password_wo         = jsondecode(ephemeral.aws_secretsmanager_secret_version.master.secret_string)["password"]
  master_password_wo_version = var.master_password_version

  port                   = var.port
  db_subnet_group_name   = aws_db_subnet_group.primary.name
  vpc_security_group_ids = [aws_security_group.primary.id]

  backup_retention_period      = var.backup_retention_days
  preferred_backup_window      = "02:00-03:00"
  preferred_maintenance_window = "sun:04:00-sun:05:00"

  storage_encrypted               = true
  kms_key_id                      = aws_kms_key.primary.arn
  deletion_protection             = var.enable_deletion_protection
  skip_final_snapshot             = false
  final_snapshot_identifier       = "${local.primary_cluster_id}-final"
  copy_tags_to_snapshot           = true
  enabled_cloudwatch_logs_exports = ["postgresql"]

  apply_immediately = false

  lifecycle {
    # A failover changes the role of the cluster. Terraform must not undo it.
    ignore_changes = [global_cluster_identifier, replication_source_identifier]
  }
}

resource "aws_rds_cluster_instance" "primary" {
  provider = aws.primary

  count = var.instance_count

  identifier                   = "${local.primary_cluster_id}-${count.index}"
  cluster_identifier           = aws_rds_cluster.primary.id
  engine                       = aws_rds_cluster.primary.engine
  engine_version               = aws_rds_cluster.primary.engine_version
  instance_class               = var.instance_class
  db_parameter_group_name      = aws_db_parameter_group.primary.name
  promotion_tier               = count.index
  publicly_accessible          = false
  auto_minor_version_upgrade   = false
  performance_insights_enabled = true
}

resource "aws_rds_cluster" "secondary" {
  provider = aws.secondary

  cluster_identifier        = local.secondary_cluster_id
  global_cluster_identifier = aws_rds_global_cluster.this.id
  engine                    = "aurora-postgresql"
  engine_version            = aws_rds_global_cluster.this.engine_version
  engine_mode               = "provisioned"

  port                   = var.port
  db_subnet_group_name   = aws_db_subnet_group.secondary.name
  vpc_security_group_ids = [aws_security_group.secondary.id]

  backup_retention_period = var.backup_retention_days
  storage_encrypted       = true
  kms_key_id              = aws_kms_key.secondary.arn
  deletion_protection     = var.enable_deletion_protection
  skip_final_snapshot     = true

  lifecycle {
    ignore_changes = [global_cluster_identifier, replication_source_identifier]
  }

  depends_on = [aws_rds_cluster_instance.primary]
}

resource "aws_rds_cluster_instance" "secondary" {
  provider = aws.secondary

  count = var.instance_count

  identifier                   = "${local.secondary_cluster_id}-${count.index}"
  cluster_identifier           = aws_rds_cluster.secondary.id
  engine                       = aws_rds_cluster.secondary.engine
  engine_version               = aws_rds_cluster.secondary.engine_version
  instance_class               = var.instance_class
  db_parameter_group_name      = aws_db_parameter_group.secondary.name
  promotion_tier               = count.index
  publicly_accessible          = false
  auto_minor_version_upgrade   = false
  performance_insights_enabled = true
}

# ---------------------------------------------------------------------------
# Hourly backup with a cross-region copy, plus a daily backup kept for longer
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "backup_assume_role" {
  provider = aws.primary

  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "backup" {
  provider = aws.primary

  name               = "${var.name}-backup"
  assume_role_policy = data.aws_iam_policy_document.backup_assume_role.json
}

resource "aws_iam_role_policy_attachment" "backup" {
  provider = aws.primary

  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}

resource "aws_iam_role_policy_attachment" "restore" {
  provider = aws.primary

  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForRestores"
}

resource "aws_backup_vault" "primary" {
  provider = aws.primary

  name = "${var.name}-primary-vault"
}

resource "aws_backup_vault" "secondary" {
  provider = aws.secondary

  name = "${var.name}-secondary-vault"
}

resource "aws_backup_plan" "this" {
  provider = aws.primary

  name = "${var.name}-aurora-backup"

  # Every hour, on the hour.
  rule {
    rule_name         = "hourly"
    target_vault_name = aws_backup_vault.primary.name
    schedule          = "cron(0 * * * ? *)"
    start_window      = 60
    completion_window = 180

    lifecycle {
      delete_after = 7
    }

    copy_action {
      destination_vault_arn = aws_backup_vault.secondary.arn

      lifecycle {
        delete_after = 7
      }
    }
  }

  # Daily backup kept for 35 days.
  rule {
    rule_name         = "daily"
    target_vault_name = aws_backup_vault.primary.name
    schedule          = "cron(30 3 * * ? *)"
    start_window      = 60
    completion_window = 180

    lifecycle {
      delete_after = 35
    }
  }
}

resource "aws_backup_selection" "this" {
  provider = aws.primary

  name         = "${var.name}-aurora"
  iam_role_arn = aws_iam_role.backup.arn
  plan_id      = aws_backup_plan.this.id

  resources = [aws_rds_cluster.primary.arn]
}

# ---------------------------------------------------------------------------
# Watch the cross-region replication lag
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "replication_lag" {
  provider = aws.secondary

  alarm_name          = "${var.name}-aurora-replication-lag"
  alarm_description   = "Aurora global database replication lag is above ${var.replication_lag_alarm_ms} ms"
  namespace           = "AWS/RDS"
  metric_name         = "AuroraGlobalDBReplicationLag"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.replication_lag_alarm_ms

  # Some accounts report this metric with an extra Role dimension. If the alarm
  # stays in "no data", add Role = "Primary" to the dimensions.
  dimensions = {
    DBClusterIdentifier = aws_rds_cluster.secondary.cluster_identifier
  }
}
