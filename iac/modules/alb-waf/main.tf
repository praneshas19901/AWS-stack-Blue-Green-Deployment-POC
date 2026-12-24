# ---------------------------------------------------------------------------
# Security group
# ---------------------------------------------------------------------------

resource "aws_security_group" "alb" {
  name_prefix = "${var.name}-alb-"
  description = "ALB ingress for production and test listeners"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP, used to redirect to HTTPS"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Production listener"
    from_port   = var.prod_listener_port
    to_port     = var.prod_listener_port
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Test listener, standby color"
    from_port   = var.test_listener_port
    to_port     = var.test_listener_port
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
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

  tags = { Name = "${var.name}-alb" }
}

# ---------------------------------------------------------------------------
# Load balancer
# ---------------------------------------------------------------------------

resource "aws_lb" "this" {
  name               = substr("${var.name}-alb", 0, 32)
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.public_subnet_ids

  enable_deletion_protection = var.deletion_protection
  drop_invalid_header_fields = true
  idle_timeout               = 60

  tags = { Name = "${var.name}-alb" }
}

# ---------------------------------------------------------------------------
# Two target groups: blue (live) and green (staging or replacement)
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
# The production listener forwards to it while maintenance mode is on.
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

locals {
  live_target_group_arn    = var.live_color == "blue" ? aws_lb_target_group.blue.arn : aws_lb_target_group.green.arn
  standby_target_group_arn = var.live_color == "blue" ? aws_lb_target_group.green.arn : aws_lb_target_group.blue.arn

  # The single switch of the maintenance mode: what the production listener
  # forwards to. Blue-green does not change here.
  prod_target_group_arn = var.maintenance_mode ? aws_lb_target_group.maintenance.arn : local.live_target_group_arn
  prod_color            = var.maintenance_mode ? "maintenance" : var.live_color
}

# ---------------------------------------------------------------------------
# Two listeners
#   443  production listener -> live target group
#   8443 test listener       -> standby target group
# ---------------------------------------------------------------------------

resource "aws_lb_listener" "prod" {
  load_balancer_arn = aws_lb.this.arn
  port              = var.prod_listener_port
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = local.prod_target_group_arn
  }

  tags = {
    Name  = "${var.name}-prod"
    Color = local.prod_color
  }
}

resource "aws_lb_listener" "test" {
  load_balancer_arn = aws_lb.this.arn
  port              = var.test_listener_port
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = local.standby_target_group_arn
  }

  tags = {
    Name  = "${var.name}-test"
    Color = var.live_color == "blue" ? "green" : "blue"
  }
}

resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = tostring(var.prod_listener_port)
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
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
