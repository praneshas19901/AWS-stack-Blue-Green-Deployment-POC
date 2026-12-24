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
  active_origin_host    = "origin-active.${var.domain_name}"

  # The container images start with this tag. It does not exist in ECR. The
  # deploy scripts replace it, and Terraform ignores the change.
  initial_image_tag = "bootstrap"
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
# Peering between the two VPCs. The tasks of one region reach the Aurora writer
# of the other region over it. The two CIDR blocks must not overlap.
# ---------------------------------------------------------------------------

resource "aws_vpc_peering_connection" "regions" {
  provider = aws.primary

  vpc_id      = module.network_primary.vpc_id
  peer_vpc_id = module.network_secondary.vpc_id
  peer_region = var.secondary_region
  auto_accept = false

  tags = { Name = "${local.name}-regions" }
}

resource "aws_vpc_peering_connection_accepter" "regions" {
  provider = aws.secondary

  vpc_peering_connection_id = aws_vpc_peering_connection.regions.id
  auto_accept               = true

  tags = { Name = "${local.name}-regions" }
}

resource "aws_route" "primary_to_secondary" {
  provider = aws.primary
  count    = var.nat_gateway_count

  route_table_id            = module.network_primary.private_route_table_ids[count.index]
  destination_cidr_block    = var.secondary_vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection_accepter.regions.vpc_peering_connection_id
}

resource "aws_route" "secondary_to_primary" {
  provider = aws.secondary
  count    = var.nat_gateway_count

  route_table_id            = module.network_secondary.private_route_table_ids[count.index]
  destination_cidr_block    = var.primary_vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection_accepter.regions.vpc_peering_connection_id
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
  secondary_region             = var.secondary_region
  master_password_version      = var.db_master_password_version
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
  maintenance_port    = var.maintenance_port
  prod_listener_port  = var.prod_listener_port
  test_listener_port  = var.test_listener_port
  domain_name         = var.domain_name
  allowed_cidrs       = var.alb_allowed_cidrs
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
  maintenance_port    = var.maintenance_port
  prod_listener_port  = var.prod_listener_port
  test_listener_port  = var.test_listener_port
  domain_name         = var.domain_name
  allowed_cidrs       = var.alb_allowed_cidrs
  deletion_protection = var.enable_deletion_protection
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

# The maintenance page has its own repositories, so the image lifecycle of the
# application never deletes it.
module "ecr_maintenance_primary" {
  source    = "./modules/ecr"
  providers = { aws = aws.primary }

  name = "${local.name}-maintenance"
}

module "ecr_maintenance_secondary" {
  source    = "./modules/ecr"
  providers = { aws = aws.secondary }

  name = "${local.name}-maintenance"
}

# ---------------------------------------------------------------------------
# Static web app: S3 bucket with a copy of the maintenance page and the error
# page that CloudFront shows when no region can answer
# ---------------------------------------------------------------------------

module "maintenance_page" {
  source    = "./modules/maintenance-page"
  providers = { aws = aws.primary }

  name            = local.name
  index_html_path = "${path.root}/../${var.maintenance_page_path}"
  error_html_path = "${path.root}/../app/error.html"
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
  active_origin_domain    = local.active_origin_host
  error_page_domain       = module.maintenance_page.bucket_regional_domain_name
  error_page_path         = module.maintenance_page.error_page_path
}

# ---------------------------------------------------------------------------
# DNS
#   origin-primary / origin-secondary: ALB of each region
#   origin-active: region 1, or region 2 while region 1 fails its health check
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
    evaluate_target_health = false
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
    evaluate_target_health = false
  }
}

# CloudFront origin groups accept only GET, HEAD and OPTIONS. The /api/* paths
# need every method, so they use this name, which fails over in DNS.
# The check reads the production listener. A broken standby color does not
# change it, which is why the records do not use evaluate_target_health.
resource "aws_route53_health_check" "primary" {
  provider = aws.primary

  fqdn              = local.primary_origin_host
  type              = "HTTPS"
  port              = var.prod_listener_port
  resource_path     = "/health"
  request_interval  = 10
  failure_threshold = 3

  tags = { Name = "${local.name}-primary" }
}

resource "aws_route53_record" "origin_active_primary" {
  provider = aws.primary

  zone_id         = var.hosted_zone_id
  name            = local.active_origin_host
  type            = "A"
  set_identifier  = "primary"
  health_check_id = aws_route53_health_check.primary.id

  failover_routing_policy {
    type = "PRIMARY"
  }

  alias {
    name                   = module.alb_primary.dns_name
    zone_id                = module.alb_primary.zone_id
    evaluate_target_health = false
  }
}

resource "aws_route53_record" "origin_active_secondary" {
  provider = aws.primary

  zone_id        = var.hosted_zone_id
  name           = local.active_origin_host
  type           = "A"
  set_identifier = "secondary"

  failover_routing_policy {
    type = "SECONDARY"
  }

  alias {
    name                   = module.alb_secondary.dns_name
    zone_id                = module.alb_secondary.zone_id
    evaluate_target_health = false
  }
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

# The distribution has IPv6 on, so the site name needs an AAAA record too.
resource "aws_route53_record" "site_ipv6" {
  provider = aws.primary

  zone_id = var.hosted_zone_id
  name    = var.domain_name
  type    = "AAAA"

  alias {
    name                   = module.cdn.domain_name
    zone_id                = module.cdn.hosted_zone_id
    evaluate_target_health = false
  }
}
