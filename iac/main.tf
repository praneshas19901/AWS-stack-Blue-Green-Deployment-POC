locals {
  name = "${var.project}-${var.environment}"

  tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }

  # Hostnames that resolve to each regional ALB. CloudFront uses them as
  # origins, so the ALB certificate must match these names.
  primary_origin_host   = "origin-primary.${var.domain_name}"
  secondary_origin_host = "origin-secondary.${var.domain_name}"

  # Stable database names. A failover moves the writer record, so the tasks
  # never need a new host name.
  db_writer_host = var.db_writer_endpoint_override != "" ? var.db_writer_endpoint_override : module.database.primary_endpoint
}

# ---------------------------------------------------------------------------
# Network: one VPC with public (ALB) and private (ECS, Aurora) subnets per region
# Two NAT gateways per region so one failed zone does not stop egress.
# ---------------------------------------------------------------------------

module "network_primary" {
  source    = "./modules/network"
  providers = { aws = aws.primary }

  name              = "${local.name}-primary"
  cidr_block        = var.primary_vpc_cidr
  nat_gateway_count = var.nat_gateway_count
}

module "network_secondary" {
  source    = "./modules/network"
  providers = { aws = aws.secondary }

  name              = "${local.name}-secondary"
  cidr_block        = var.secondary_vpc_cidr
  nat_gateway_count = var.nat_gateway_count
}

# ---------------------------------------------------------------------------
# Certificates: one per region for each ALB, one in us-east-1 for CloudFront
# ---------------------------------------------------------------------------

module "acm_primary" {
  source    = "./modules/acm"
  providers = { aws = aws.primary }

  domain_name     = var.domain_name
  hosted_zone_id  = var.hosted_zone_id
  certificate_tag = "${local.name}-alb-primary"
}

module "acm_secondary" {
  source    = "./modules/acm"
  providers = { aws = aws.secondary }

  domain_name     = var.domain_name
  hosted_zone_id  = var.hosted_zone_id
  certificate_tag = "${local.name}-alb-secondary"
}

module "acm_cdn" {
  source    = "./modules/acm"
  providers = { aws = aws.cdn }

  domain_name     = var.domain_name
  hosted_zone_id  = var.hosted_zone_id
  certificate_tag = "${local.name}-cloudfront"
}

# ---------------------------------------------------------------------------
# Aurora PostgreSQL global database (writer in region 1, secondary in region 2)
# Each cluster has 2 instances in 2 availability zones.
# ---------------------------------------------------------------------------

module "database" {
  source = "./modules/aurora-global"
  providers = {
    aws.primary   = aws.primary
    aws.secondary = aws.secondary
  }

  name                         = local.name
  engine_version               = var.db_engine_version
  instance_class               = var.db_instance_class
  instance_count               = var.db_instance_count
  database_name                = var.db_name
  master_username              = var.db_master_username
  backup_retention_days        = var.db_backup_retention_days
  enable_deletion_protection   = var.enable_deletion_protection
  primary_vpc_cidr             = var.primary_vpc_cidr
  secondary_vpc_cidr           = var.secondary_vpc_cidr
  primary_private_subnet_ids   = module.network_primary.private_subnet_ids
  secondary_private_subnet_ids = module.network_secondary.private_subnet_ids
  primary_vpc_id               = module.network_primary.vpc_id
  secondary_vpc_id             = module.network_secondary.vpc_id
}

# ---------------------------------------------------------------------------
# Redis cache, one replication group per region (Multi-AZ, automatic failover)
# ---------------------------------------------------------------------------

module "cache_primary" {
  source    = "./modules/elasticache"
  providers = { aws = aws.primary }

  name               = "${local.name}-primary"
  vpc_id             = module.network_primary.vpc_id
  vpc_cidr           = var.primary_vpc_cidr
  private_subnet_ids = module.network_primary.private_subnet_ids
  node_type          = var.cache_node_type
  engine_version     = var.cache_engine_version
  replica_count      = var.cache_replica_count
}

module "cache_secondary" {
  source    = "./modules/elasticache"
  providers = { aws = aws.secondary }

  name               = "${local.name}-secondary"
  vpc_id             = module.network_secondary.vpc_id
  vpc_cidr           = var.secondary_vpc_cidr
  private_subnet_ids = module.network_secondary.private_subnet_ids
  node_type          = var.cache_node_type
  engine_version     = var.cache_engine_version
  replica_count      = var.cache_replica_count
}

# ---------------------------------------------------------------------------
# Application load balancers, target groups, listeners and WAF (per region)
# ---------------------------------------------------------------------------

module "alb_primary" {
  source    = "./modules/alb-waf"
  providers = { aws = aws.primary }

  name                = "${local.name}-primary"
  vpc_id              = module.network_primary.vpc_id
  public_subnet_ids   = module.network_primary.public_subnet_ids
  certificate_arn     = module.acm_primary.certificate_arn
  app_port            = var.app_port
  live_color          = var.live_color
  maintenance_mode    = var.maintenance_mode
  maintenance_port    = var.maintenance_port
  prod_listener_port  = var.prod_listener_port
  test_listener_port  = var.test_listener_port
  deletion_protection = var.enable_deletion_protection
}

module "alb_secondary" {
  source    = "./modules/alb-waf"
  providers = { aws = aws.secondary }

  name                = "${local.name}-secondary"
  vpc_id              = module.network_secondary.vpc_id
  public_subnet_ids   = module.network_secondary.public_subnet_ids
  certificate_arn     = module.acm_secondary.certificate_arn
  app_port            = var.app_port
  live_color          = var.live_color
  maintenance_mode    = var.maintenance_mode
  maintenance_port    = var.maintenance_port
  prod_listener_port  = var.prod_listener_port
  test_listener_port  = var.test_listener_port
  deletion_protection = var.enable_deletion_protection
}

# ---------------------------------------------------------------------------
# ECS clusters and the blue and green services (per region)
# ---------------------------------------------------------------------------

module "ecs_primary" {
  source    = "./modules/ecs-app"
  providers = { aws = aws.primary }

  name                         = "${local.name}-primary"
  cluster_name                 = "${local.name}-primary"
  region                       = var.primary_region
  vpc_id                       = module.network_primary.vpc_id
  private_subnet_ids           = module.network_primary.private_subnet_ids
  alb_security_group_id        = module.alb_primary.security_group_id
  blue_target_group_arn        = module.alb_primary.blue_target_group_arn
  green_target_group_arn       = module.alb_primary.green_target_group_arn
  image_blue                   = "${module.ecr_primary.repository_url}:${var.image_tag_blue}"
  image_green                  = "${module.ecr_primary.repository_url}:${var.image_tag_green}"
  app_port                     = var.app_port
  task_cpu                     = var.ecs_task_cpu
  task_memory                  = var.ecs_task_memory
  min_tasks                    = var.ecs_min_tasks
  max_tasks                    = var.ecs_max_tasks
  cpu_target_utilization       = var.ecs_cpu_target_utilization
  db_host                      = "db.${var.domain_name}"
  db_port                      = module.database.port
  db_name                      = var.db_name
  db_master_username           = var.db_master_username
  db_secret_arn                = module.database.master_user_secret_arn
  redis_host                   = module.cache_primary.primary_endpoint
  redis_port                   = module.cache_primary.port
  redis_tls                    = true
  cache_ttl_seconds            = var.cache_ttl_seconds
  maintenance_image            = "${module.ecr_primary.repository_url}:${var.maintenance_image_tag}"
  maintenance_target_group_arn = module.alb_primary.maintenance_target_group_arn
  maintenance_port             = var.maintenance_port
  log_retention_days           = var.log_retention_days
}

module "ecs_secondary" {
  source    = "./modules/ecs-app"
  providers = { aws = aws.secondary }

  name                         = "${local.name}-secondary"
  cluster_name                 = "${local.name}-secondary"
  region                       = var.secondary_region
  vpc_id                       = module.network_secondary.vpc_id
  private_subnet_ids           = module.network_secondary.private_subnet_ids
  alb_security_group_id        = module.alb_secondary.security_group_id
  blue_target_group_arn        = module.alb_secondary.blue_target_group_arn
  green_target_group_arn       = module.alb_secondary.green_target_group_arn
  image_blue                   = "${module.ecr_secondary.repository_url}:${var.image_tag_blue}"
  image_green                  = "${module.ecr_secondary.repository_url}:${var.image_tag_green}"
  app_port                     = var.app_port
  task_cpu                     = var.ecs_task_cpu
  task_memory                  = var.ecs_task_memory
  min_tasks                    = var.ecs_min_tasks
  max_tasks                    = var.ecs_max_tasks
  cpu_target_utilization       = var.ecs_cpu_target_utilization
  db_host                      = "db-secondary.${var.domain_name}"
  db_port                      = module.database.port
  db_name                      = var.db_name
  db_master_username           = var.db_master_username
  db_secret_arn                = module.database.master_user_secret_arn
  redis_host                   = module.cache_secondary.primary_endpoint
  redis_port                   = module.cache_secondary.port
  redis_tls                    = true
  cache_ttl_seconds            = var.cache_ttl_seconds
  maintenance_image            = "${module.ecr_secondary.repository_url}:${var.maintenance_image_tag}"
  maintenance_target_group_arn = module.alb_secondary.maintenance_target_group_arn
  maintenance_port             = var.maintenance_port
  log_retention_days           = var.log_retention_days
}

# ---------------------------------------------------------------------------
# Image registries (one per region, close to the tasks)
# ---------------------------------------------------------------------------

module "ecr_primary" {
  source    = "./modules/ecr"
  providers = { aws = aws.primary }

  name = local.name
}

module "ecr_secondary" {
  source    = "./modules/ecr"
  providers = { aws = aws.secondary }

  name = local.name
}

# ---------------------------------------------------------------------------
# Static web app: S3 bucket with the maintenance page (S3 static website)
# ---------------------------------------------------------------------------

module "maintenance_page" {
  source    = "./modules/maintenance-page"
  providers = { aws = aws.primary }

  name            = local.name
  index_html_path = "${path.root}/../${var.maintenance_page_path}"
}

# ---------------------------------------------------------------------------
# CloudFront CDN with origin failover between the two regions
# ---------------------------------------------------------------------------

module "cdn" {
  source    = "./modules/cdn"
  providers = { aws = aws.cdn }

  name                    = local.name
  domain_name             = var.domain_name
  certificate_arn         = module.acm_cdn.certificate_arn
  primary_origin_domain   = local.primary_origin_host
  secondary_origin_domain = local.secondary_origin_host
  log_retention_days      = var.log_retention_days
}

# ---------------------------------------------------------------------------
# DNS
#   origin-primary / origin-secondary: ALB of each region
#   db: current Aurora writer (moved by scripts/db-failover.sh)
#   db-secondary: local reader of region 2
#   site: CloudFront
# ---------------------------------------------------------------------------

resource "aws_route53_record" "origin_primary" {
  provider = aws.primary

  zone_id = var.hosted_zone_id
  name    = local.primary_origin_host
  type    = "A"

  alias {
    name                   = module.alb_primary.dns_name
    zone_id                = module.alb_primary.zone_id
    evaluate_target_health = true
  }
}

resource "aws_route53_record" "origin_secondary" {
  provider = aws.primary

  zone_id = var.hosted_zone_id
  name    = local.secondary_origin_host
  type    = "A"

  alias {
    name                   = module.alb_secondary.dns_name
    zone_id                = module.alb_secondary.zone_id
    evaluate_target_health = true
  }
}

# Short TTL so a failover moves the writer in about one minute.
resource "aws_route53_record" "db_writer" {
  provider = aws.primary

  zone_id = var.hosted_zone_id
  name    = "db.${var.domain_name}"
  type    = "CNAME"
  ttl     = 60
  records = [local.db_writer_host]
}

resource "aws_route53_record" "db_secondary" {
  provider = aws.primary

  zone_id = var.hosted_zone_id
  name    = "db-secondary.${var.domain_name}"
  type    = "CNAME"
  ttl     = 60
  records = [module.database.secondary_endpoint]
}

resource "aws_route53_record" "site" {
  provider = aws.primary

  zone_id = var.hosted_zone_id
  name    = var.domain_name
  type    = "A"

  alias {
    name                   = module.cdn.domain_name
    zone_id                = module.cdn.hosted_zone_id
    evaluate_target_health = false
  }
}
