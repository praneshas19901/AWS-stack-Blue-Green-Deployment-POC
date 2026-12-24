output "regions" {
  value = {
    primary   = var.primary_region
    secondary = var.secondary_region
  }
}

output "maintenance_page_url" {
  description = "S3 static website URL of the maintenance page."
  value       = module.maintenance_page.website_url
}

output "maintenance_bucket" {
  value = module.maintenance_page.bucket_name
}

output "site_url" {
  description = "Public website URL (CloudFront)."
  value       = "https://${var.domain_name}"
}

output "cloudfront_domain_name" {
  value = module.cdn.domain_name
}

output "test_listener_urls" {
  description = "ALB test listener of each region (standby color). The certificate is for the site domain, so use curl --connect-to. See README section 6."
  value = {
    primary   = "https://${module.alb_primary.dns_name}:${var.test_listener_port}"
    secondary = "https://${module.alb_secondary.dns_name}:${var.test_listener_port}"
  }
}

output "prod_listener_urls" {
  description = "ALB production listener of each region. The certificate is for the site domain, so use curl --connect-to."
  value = {
    primary   = "https://${module.alb_primary.dns_name}:${var.prod_listener_port}"
    secondary = "https://${module.alb_secondary.dns_name}:${var.prod_listener_port}"
  }
}

output "alb_dns_names" {
  value = {
    primary   = module.alb_primary.dns_name
    secondary = module.alb_secondary.dns_name
  }
}

output "compute_platform" {
  description = "ecs or eks. The same in both regions."
  value       = var.compute_platform
}

output "clusters" {
  description = "ECS or EKS cluster of each region."
  value = {
    primary   = one(concat(module.ecs_primary[*].cluster_name, module.eks_primary[*].cluster_name))
    secondary = one(concat(module.ecs_secondary[*].cluster_name, module.eks_secondary[*].cluster_name))
  }
}

output "ecr_repository_urls" {
  value = {
    primary               = module.ecr_primary.repository_url
    secondary             = module.ecr_secondary.repository_url
    maintenance_primary   = module.ecr_maintenance_primary.repository_url
    maintenance_secondary = module.ecr_maintenance_secondary.repository_url
  }
}

output "database_endpoints" {
  description = "global_writer follows a failover by itself. The readers are local to each region."
  value = {
    global_writer     = module.database.global_writer_endpoint
    reader_primary    = module.database.primary_reader_endpoint
    reader_secondary  = module.database.secondary_reader_endpoint
    global_cluster_id = module.database.global_cluster_id
    cluster_arns = {
      primary   = module.database.primary_cluster_arn
      secondary = module.database.secondary_cluster_arn
    }
  }
}

output "cache_endpoints" {
  description = "Redis endpoint of each region (TLS on port 6379)."
  value = {
    primary   = module.cache_primary.primary_endpoint
    secondary = module.cache_secondary.primary_endpoint
    readers = {
      primary   = module.cache_primary.reader_endpoint
      secondary = module.cache_secondary.reader_endpoint
    }
  }
}
