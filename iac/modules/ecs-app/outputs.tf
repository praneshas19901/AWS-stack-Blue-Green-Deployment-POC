output "cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "blue_service_name" {
  value = aws_ecs_service.web["blue"].name
}

output "green_service_name" {
  value = aws_ecs_service.web["green"].name
}

output "maintenance_service_name" {
  value = aws_ecs_service.maintenance.name
}

output "security_group_id" {
  value = aws_security_group.tasks.id
}

output "task_role_arn" {
  value = aws_iam_role.task.arn
}
