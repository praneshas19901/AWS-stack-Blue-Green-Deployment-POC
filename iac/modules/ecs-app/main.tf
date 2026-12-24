data "aws_region" "current" {}

locals {
  colors = {
    blue = {
      image            = var.image_blue
      target_group_arn = var.blue_target_group_arn
    }
    green = {
      image            = var.image_green
      target_group_arn = var.green_target_group_arn
    }
  }
}

# ---------------------------------------------------------------------------
# Cluster and logs
# ---------------------------------------------------------------------------

resource "aws_ecs_cluster" "this" {
  name = var.cluster_name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = { Name = var.cluster_name }
}

resource "aws_cloudwatch_log_group" "web" {
  for_each = local.colors

  name              = "/ecs/${var.name}-${each.key}"
  retention_in_days = var.log_retention_days

  tags = { Color = each.key }
}

# ---------------------------------------------------------------------------
# Network and IAM
# ---------------------------------------------------------------------------

resource "aws_security_group" "tasks" {
  name_prefix = "${var.name}-tasks-"
  description = "ECS tasks: ingress only from the ALB"
  vpc_id      = var.vpc_id

  ingress {
    description     = "App port from the ALB"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [var.alb_security_group_id]
  }

  egress {
    description = "Outbound for ECR, CloudWatch Logs and Aurora"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "${var.name}-tasks" }
}

data "aws_iam_policy_document" "ecs_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name               = "${var.name}-task-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume_role.json
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# ECS reads the database user and password from Secrets Manager and gives them
# to the container. The secret is in the same region as the tasks.
data "aws_iam_policy_document" "execution_extra" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.db_secret_arn]
  }
}

resource "aws_iam_role_policy" "execution_extra" {
  name   = "${var.name}-read-db-secret"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_extra.json
}

resource "aws_iam_role" "task" {
  name               = "${var.name}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume_role.json
}

# ---------------------------------------------------------------------------
# Task definitions, one per color
# Terraform writes the template (size, variables, secrets). The deploy script
# copies the newest revision, sets the image, and starts it. A change here
# reaches the containers with the next deployment.
# ---------------------------------------------------------------------------

resource "aws_ecs_task_definition" "web" {
  for_each = local.colors

  family                   = "${var.name}-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([
    {
      name      = "web"
      image     = each.value.image
      essential = true

      portMappings = [
        {
          containerPort = var.app_port
          protocol      = "tcp"
        }
      ]

      environment = [
        { name = "NODE_ENV", value = "production" },
        { name = "PORT", value = tostring(var.app_port) },
        { name = "COLOR", value = each.key },
        { name = "AWS_REGION", value = data.aws_region.current.name },
        { name = "DB_WRITER_HOST", value = var.db_writer_host },
        { name = "DB_READER_HOST", value = var.db_reader_host },
        { name = "DB_PORT", value = tostring(var.db_port) },
        { name = "DB_NAME", value = var.db_name },
        { name = "REDIS_HOST", value = var.redis_host },
        { name = "REDIS_PORT", value = tostring(var.redis_port) },
        { name = "REDIS_TLS", value = var.redis_tls ? "true" : "false" },
        { name = "REDIS_KEY_PREFIX", value = "${var.name}-${each.key}:" },
        { name = "CACHE_TTL_SECONDS", value = tostring(var.cache_ttl_seconds) },
      ]

      secrets = [
        { name = "DB_USER", valueFrom = "${var.db_secret_arn}:username::" },
        { name = "DB_PASSWORD", valueFrom = "${var.db_secret_arn}:password::" },
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.web[each.key].name
          "awslogs-region"        = data.aws_region.current.name
          "awslogs-stream-prefix" = "web"
        }
      }

      healthCheck = {
        command     = ["CMD-SHELL", "wget -q -O - http://127.0.0.1:${var.app_port}/health || exit 1"]
        interval    = 15
        timeout     = 5
        retries     = 3
        startPeriod = 15
      }
    }
  ])

  tags = { Color = each.key }
}

# ---------------------------------------------------------------------------
# Services: blue and green run in parallel.
# Only one color is attached to the production listener at a time. The other
# color is attached to the test listener, so it can be tested before the swap.
# ---------------------------------------------------------------------------

resource "aws_ecs_service" "web" {
  for_each = local.colors

  name            = "${var.name}-${each.key}"
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.web[each.key].arn
  desired_count   = var.min_tasks
  launch_type     = "FARGATE"
  propagate_tags  = "SERVICE"

  health_check_grace_period_seconds = 90

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = each.value.target_group_arn
    container_name   = "web"
    container_port   = var.app_port
  }

  lifecycle {
    # Auto scaling owns the task count after the first apply.
    # scripts/bluegreen.sh owns the task definition revision (the image).
    ignore_changes = [desired_count, task_definition]
  }

  tags = { Color = each.key }

  depends_on = [
    aws_iam_role_policy.execution_extra,
    aws_iam_role_policy_attachment.execution_managed,
  ]
}

# ---------------------------------------------------------------------------
# Maintenance page: one small static web app task per region, always warm.
# The production listener uses it only while maintenance mode is on.
# ---------------------------------------------------------------------------

resource "aws_security_group" "maintenance" {
  name_prefix = "${var.name}-maint-"
  description = "Static maintenance page: ingress only from the ALB"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Maintenance page port from the ALB"
    from_port       = var.maintenance_port
    to_port         = var.maintenance_port
    protocol        = "tcp"
    security_groups = [var.alb_security_group_id]
  }

  egress {
    description = "Outbound for ECR and CloudWatch Logs"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "${var.name}-maintenance" }
}

resource "aws_cloudwatch_log_group" "maintenance" {
  name              = "/ecs/${var.name}-maintenance"
  retention_in_days = var.log_retention_days

  tags = { Color = "maintenance" }
}

resource "aws_ecs_task_definition" "maintenance" {
  family                   = "${var.name}-maintenance"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([
    {
      name      = "maintenance"
      image     = var.maintenance_image
      essential = true

      portMappings = [
        {
          containerPort = var.maintenance_port
          protocol      = "tcp"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.maintenance.name
          "awslogs-region"        = data.aws_region.current.name
          "awslogs-stream-prefix" = "maintenance"
        }
      }

      healthCheck = {
        command     = ["CMD-SHELL", "wget -q -O /dev/null http://127.0.0.1:${var.maintenance_port}/ || exit 1"]
        interval    = 15
        timeout     = 5
        retries     = 3
        startPeriod = 10
      }
    }
  ])

  tags = { Color = "maintenance" }
}

resource "aws_ecs_service" "maintenance" {
  name            = "${var.name}-maintenance"
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.maintenance.arn
  desired_count   = var.maintenance_desired_count
  launch_type     = "FARGATE"
  propagate_tags  = "SERVICE"

  health_check_grace_period_seconds = 30

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.maintenance.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = var.maintenance_target_group_arn
    container_name   = "maintenance"
    container_port   = var.maintenance_port
  }

  lifecycle {
    # scripts/maintenance.sh publish owns the revision (the image).
    ignore_changes = [task_definition]
  }

  tags = { Color = "maintenance" }

  depends_on = [aws_iam_role_policy_attachment.execution_managed]
}

# ---------------------------------------------------------------------------
# Scale out: minimum 4 tasks, up to max_tasks, on average CPU
# ---------------------------------------------------------------------------

resource "aws_appautoscaling_target" "web" {
  for_each = local.colors

  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.this.name}/${aws_ecs_service.web[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = var.min_tasks
  max_capacity       = var.max_tasks
}

resource "aws_appautoscaling_policy" "cpu" {
  for_each = local.colors

  name               = "${var.name}-${each.key}-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = "ecs"
  resource_id        = aws_appautoscaling_target.web[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.web[each.key].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value = var.cpu_target_utilization

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }

    scale_in_cooldown  = 300
    scale_out_cooldown = 60
  }
}
