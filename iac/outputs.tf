output "live_color" {
  description = "Color that the production listener sends traffic to."
  value       = var.live_color
}

output "image_tags" {
  description = "Image tag of each color service. The deploy pipeline reads this."
  value = {
    blue  = var.image_tag_blue
    green = var.image_tag_green
  }
}

output "regions" {
  value = {
    primary   = var.primary_region
    secondary = var.secondary_region
  }
}

output "maintenance_mode" {
  description = "True when the production listener sends traffic to the maintenance page."
  value       = var.maintenance_mode
}

output "maintenance_image_tag" {
  value = var.maintenance_image_tag
}

output "maintenance_page_url" {
  description = "S3 static website URL of the maintenance page."
  value       = module.maintenance_page.website_url
}

output "maintenance_bucket" {
  value = module.maintenance_page.bucket_name
}

output "maintenance_services" {
  description = "Name of the maintenance ECS service in each region."
  value = {
    primary   = module.ecs_primary.maintenance_service_name
    secondary = module.ecs_secondary.maintenance_service_name
  }
}

output "site_url" {
  description = "Public website URL (CloudFront)."
  value       = "https://${var.domain_name}"
}

output "cloudfront_domain_name" {
  value = module.cdn.domain_name
}

output "test_listener_urls" {
  description = "Use these URLs to test the standby color on the ALB test listener."
  value = {
    primary   = "https://${module.alb_primary.dns_name}:${var.test_listener_port}"
    secondary = "https://${module.alb_secondary.dns_name}:${var.test_listener_port}"
  }
}

output "prod_listener_urls" {
  description = "Production listener URLs of each ALB."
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

output "ecs_clusters" {
  value = {
    primary   = module.ecs_primary.cluster_name
    secondary = module.ecs_secondary.cluster_name
  }
}

output "ecs_services" {
  description = "Service names per region and per color."
  value = {
    primary = {
      blue  = module.ecs_primary.blue_service_name
      green = module.ecs_primary.green_service_name
    }
    secondary = {
      blue  = module.ecs_secondary.blue_service_name
      green = module.ecs_secondary.green_service_name
    }
  }
}

output "ecr_repository_urls" {
  value = {
    primary   = module.ecr_primary.repository_url
    secondary = module.ecr_secondary.repository_url
  }
}

output "database_endpoints" {
  value = {
    writer            = module.database.primary_endpoint
    secondary         = module.database.secondary_endpoint
    global_writer     = module.database.global_writer_endpoint
    global_cluster_id = module.database.global_cluster_id
    writer_host       = local.db_writer_host
    cluster_arns = {
      primary   = module.database.primary_cluster_arn
      secondary = module.database.secondary_cluster_arn
    }
  }
}

output "db_writer_endpoint" {
  description = "Host name the db.<domain> record points at. The failover script keeps it in sync."
  value       = local.db_writer_host
}

output "db_hostnames" {
  description = "Stable names the ECS tasks use."
  value = {
    primary   = "db.${var.domain_name}"
    secondary = "db-secondary.${var.domain_name}"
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
