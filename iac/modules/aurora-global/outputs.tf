output "global_cluster_id" {
  value = aws_rds_global_cluster.this.id
}

output "port" {
  value = var.port
}

output "primary_endpoint" {
  description = "Writer endpoint in the primary region."
  value       = aws_rds_cluster.primary.endpoint
}

output "primary_reader_endpoint" {
  value = aws_rds_cluster.primary.reader_endpoint
}

output "secondary_endpoint" {
  description = "Read endpoint in the secondary region."
  value       = aws_rds_cluster.secondary.endpoint
}

output "global_writer_endpoint" {
  description = "Writer endpoint the applications use. Writes go to the primary region."
  value       = aws_rds_cluster.primary.endpoint
}

output "primary_cluster_arn" {
  description = "Used by scripts/db-failover.sh."
  value       = aws_rds_cluster.primary.arn
}

output "secondary_cluster_arn" {
  description = "Target of the promotion in scripts/db-failover.sh."
  value       = aws_rds_cluster.secondary.arn
}

output "master_user_secret_arn" {
  value = one(aws_rds_cluster.primary.master_user_secret[*].secret_arn)
}

output "security_group_id_primary" {
  value = aws_security_group.primary.id
}

output "security_group_id_secondary" {
  value = aws_security_group.secondary.id
}
