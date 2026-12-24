# ---------------------------------------------------------------------------
# Security groups
# Only CloudFront, the Route 53 health checks, the CI runner of a running job and
# var.allowed_cidrs reach the ALB. A managed prefix list counts with its full
# weight (CloudFront 55) against the limit of 60 rules per group, so each list
# has its own group.
# ---------------------------------------------------------------------------

data "aws_region" "current" {}

data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

data "aws_ec2_managed_prefix_list" "health_checks" {
  name = "com.amazonaws.${data.aws_region.current.name}.route53-healthchecks"
}

resource "aws_security_group" "alb" {
  name_prefix = "${var.name}-alb-"
  description = "ALB: production listener from CloudFront"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Production listener from CloudFront"
    from_port       = var.prod_listener_port
    to_port         = var.prod_listener_port
    protocol        = "tcp"
    prefix_list_ids = [data.aws_ec2_managed_prefix_list.cloudfront.id]
  }

  egress {
    description = "To the ECS tasks"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "${var.name}-alb" }
}

resource "aws_security_group" "health_checks" {
  name_prefix = "${var.name}-alb-direct-"
  description = "ALB: Route 53 health checks and the allowed networks"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Production listener from the Route 53 health checks"
    from_port       = var.prod_listener_port
    to_port         = var.prod_listener_port
    protocol        = "tcp"
    prefix_list_ids = [data.aws_ec2_managed_prefix_list.health_checks.id]
  }

  dynamic "ingress" {
    for_each = length(var.allowed_cidrs) > 0 ? [var.prod_listener_port, var.test_listener_port] : []

    content {
      description = "Listener from the allowed networks"
      from_port   = ingress.value
      to_port     = ingress.value
      protocol    = "tcp"
      cidr_blocks = var.allowed_cidrs
    }
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "${var.name}-alb-direct" }
}

# The CI scripts add the address of the runner here for the time of one job.
# There are no rules in Terraform on purpose, so an apply does not remove them.
resource "aws_security_group" "ci" {
  name        = "${var.name}-alb-ci"
  description = "ALB: temporary access for the CI runner"
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name}-alb-ci" }
}

# ---------------------------------------------------------------------------
# Load balancer
# ---------------------------------------------------------------------------

resource "aws_lb" "this" {
  name               = substr("${var.name}-alb", 0, 32)
  load_balancer_type = "application"
  internal           = false
  security_groups = [
    aws_security_group.alb.id,
    aws_security_group.health_checks.id,
    aws_security_group.ci.id,
  ]
  subnets = var.public_subnet_ids

  enable_deletion_protection = var.deletion_protection
  drop_invalid_header_fields = true
  idle_timeout               = 60

  tags = { Name = "${var.name}-alb" }
}

# ---------------------------------------------------------------------------
# Two target groups: blue and green. One is live, the other is the standby.
# ---------------------------------------------------------------------------

resource "aws_lb_target_group" "blue" {
  name        = substr("${var.name}-blue", 0, 32)
  port        = var.app_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  deregistration_delay = 30

  health_check {
    enabled             = true
    path                = var.health_check_path
    port                = "traffic-port"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = {
    Name  = "${var.name}-blue"
    Color = "blue"
  }
}

resource "aws_lb_target_group" "green" {
  name        = substr("${var.name}-green", 0, 32)
  port        = var.app_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  deregistration_delay = 30

  health_check {
    enabled             = true
    path                = var.health_check_path
    port                = "traffic-port"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = {
    Name  = "${var.name}-green"
    Color = "green"
  }
}

# ---------------------------------------------------------------------------
# Maintenance target group: the static maintenance page runs in ECS here.
# A rule of the production listener sends every request to it while maintenance
# mode is on.
# ---------------------------------------------------------------------------

resource "aws_lb_target_group" "maintenance" {
  name        = substr("${var.name}-maint", 0, 32)
  port        = var.maintenance_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  deregistration_delay = 10

  health_check {
    enabled             = true
    path                = "/"
    port                = "traffic-port"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = {
    Name  = "${var.name}-maintenance"
    Color = "maintenance"
  }
}

# ---------------------------------------------------------------------------
# Two listeners
#   443  production listener -> live target group
#   8443 test listener       -> standby target group
#
# Terraform creates them with blue live and green standby. From then on
# scripts/bluegreen.sh owns the target, so an apply never moves traffic.
# ---------------------------------------------------------------------------

resource "aws_lb_listener" "prod" {
  load_balancer_arn = aws_lb.this.arn
  port              = var.prod_listener_port
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.blue.arn
  }

  lifecycle {
    ignore_changes = [default_action]
  }

  tags = { Name = "${var.name}-prod" }
}

resource "aws_lb_listener" "test" {
  load_balancer_arn = aws_lb.this.arn
  port              = var.test_listener_port
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.green.arn
  }

  lifecycle {
    ignore_changes = [default_action]
  }

  tags = { Name = "${var.name}-test" }
}

# The maintenance switch. The rule is always there, so the target group always
# belongs to the ALB and its health checks always run.
#   off: the rule matches only maintenance-preview.<domain>
#   on:  the rule matches every path
# scripts/maintenance.sh owns the condition.
resource "aws_lb_listener_rule" "maintenance" {
  listener_arn = aws_lb_listener.prod.arn
  priority     = 1

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.maintenance.arn
  }

  condition {
    host_header {
      values = ["maintenance-preview.${var.domain_name}"]
    }
  }

  lifecycle {
    ignore_changes = [condition]
  }

  tags = { Name = "${var.name}-maintenance" }
}

# ---------------------------------------------------------------------------
# WAF on the ALB (regional scope)
# The rules always run before traffic reaches a target group, so both the
# production and the test listener are protected.
# ---------------------------------------------------------------------------

resource "aws_wafv2_web_acl" "this" {
  name        = "${var.name}-waf"
  description = "Managed rule set for ${var.name}"
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  dynamic "rule" {
    for_each = local.managed_rules

    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        none {}
      }

      statement {
        managed_rule_group_statement {
          name        = rule.value.rule
          vendor_name = "AWS"
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = rule.value.name
        sampled_requests_enabled   = true
      }
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name}-waf"
    sampled_requests_enabled   = true
  }

  tags = { Name = "${var.name}-waf" }
}

locals {
  managed_rules = [
    { name = "common-rule-set", priority = 1, rule = "AWSManagedRulesCommonRuleSet" },
    { name = "known-bad-inputs", priority = 2, rule = "AWSManagedRulesKnownBadInputsRuleSet" },
    { name = "sql-injection", priority = 3, rule = "AWSManagedRulesSQLiRuleSet" },
    { name = "ip-reputation", priority = 4, rule = "AWSManagedRulesAmazonIpReputationList" },
  ]
}

resource "aws_wafv2_web_acl_association" "this" {
  resource_arn = aws_lb.this.arn
  web_acl_arn  = aws_wafv2_web_acl.this.arn
}
