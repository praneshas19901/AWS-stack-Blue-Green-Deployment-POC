output "dns_name" {
  value = aws_lb.this.dns_name
}

output "zone_id" {
  value = aws_lb.this.zone_id
}

output "security_group_id" {
  value = aws_security_group.alb.id
}

# ECS rejects a service whose target group has no load balancer yet. The
# depends_on lines make the services wait for the listeners.
output "blue_target_group_arn" {
  value = aws_lb_target_group.blue.arn

  depends_on = [aws_lb_listener.prod, aws_lb_listener.test]
}

output "green_target_group_arn" {
  value = aws_lb_target_group.green.arn

  depends_on = [aws_lb_listener.prod, aws_lb_listener.test]
}

output "prod_listener_arn" {
  value = aws_lb_listener.prod.arn
}

output "test_listener_arn" {
  value = aws_lb_listener.test.arn
}

output "maintenance_target_group_arn" {
  value = aws_lb_target_group.maintenance.arn

  depends_on = [aws_lb_listener_rule.maintenance]
}
