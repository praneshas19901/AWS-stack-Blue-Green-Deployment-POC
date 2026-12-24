output "cluster_name" {
  value = aws_eks_cluster.this.name

  # A release needs all of these.
  depends_on = [
    aws_eks_addon.metrics_server,
    aws_eks_pod_identity_association.load_balancer_controller,
    aws_iam_role_policy.load_balancer_controller,
    aws_vpc_security_group_ingress_rule.from_alb,
  ]
}

output "cluster_security_group_id" {
  value = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}
