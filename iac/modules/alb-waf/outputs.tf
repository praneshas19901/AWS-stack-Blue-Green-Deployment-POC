output "dns_name" {
  value = aws_lb.this.dns_name
}

output "zone_id" {
  value = aws_lb.this.zone_id
}

output "security_group_id" {
  value = aws_security_group.alb.id
}

output "blue_target_group_arn" {
  value = aws_lb_target_group.blue.arn
}

output "green_target_group_arn" {
  value = aws_lb_target_group.green.arn
}

output "prod_listener_arn" {
  value = aws_lb_listener.prod.arn
}

output "test_listener_arn" {
  value = aws_lb_listener.test.arn
}

output "live_target_group_arn" {
  value = local.live_target_group_arn
}

output "maintenance_target_group_arn" {
  value = aws_lb_target_group.maintenance.arn
}

output "prod_target_group_arn" {
  value = local.prod_target_group_arn
}

output "standby_target_group_arn" {
  value = local.standby_target_group_arn
}
