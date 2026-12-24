output "primary_endpoint" {
  description = "Endpoint the application writes to. Fails over with the group."
  value       = aws_elasticache_replication_group.this.primary_endpoint_address
}

output "reader_endpoint" {
  value = aws_elasticache_replication_group.this.reader_endpoint_address
}

output "port" {
  value = aws_elasticache_replication_group.this.port
}

output "security_group_id" {
  value = aws_security_group.this.id
}

output "replication_group_id" {
  value = aws_elasticache_replication_group.this.replication_group_id
}
