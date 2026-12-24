output "global_cluster_id" {
  value = aws_rds_global_cluster.this.id
}

output "port" {
  value = var.port
}

output "primary_reader_endpoint" {
  value = aws_rds_cluster.primary.reader_endpoint
}

output "secondary_reader_endpoint" {
  description = "The writer endpoint of a secondary cluster is inactive, so reads use this one."
  value       = aws_rds_cluster.secondary.reader_endpoint
}

output "global_writer_endpoint" {
  description = "Writer of the global database. AWS moves it after a failover or a switchover."
  value       = aws_rds_global_cluster.this.endpoint

  # The name works only when the writer exists.
  depends_on = [aws_rds_cluster_instance.primary]
}

output "primary_cluster_arn" {
  description = "Used by scripts/db-failover.sh."
  value       = aws_rds_cluster.primary.arn
}

output "secondary_cluster_arn" {
  description = "Target of the promotion in scripts/db-failover.sh."
  value       = aws_rds_cluster.secondary.arn
}

output "master_secret_arn_primary" {
  description = "Secret with the keys username and password in region 1."
  value       = aws_secretsmanager_secret.master.arn

  depends_on = [aws_secretsmanager_secret_version.master]
}

# A replica has the same ARN as its source, except for the region.
output "master_secret_arn_secondary" {
  description = "Copy of the secret in region 2."
  value       = replace(aws_secretsmanager_secret.master.arn, "/^(arn:[^:]+:secretsmanager):[^:]+:/", "$1:${var.secondary_region}:")

  depends_on = [aws_secretsmanager_secret_version.master]
}

output "security_group_id_primary" {
  value = aws_security_group.primary.id
}

output "security_group_id_secondary" {
  value = aws_security_group.secondary.id
}
