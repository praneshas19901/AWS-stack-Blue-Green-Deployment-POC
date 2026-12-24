# ---------------------------------------------------------------------------
# Compute platform: ECS on Fargate or EKS Auto Mode. var.compute_platform is one
# switch for both regions, so the two are never mixed.
#
# Both run behind the same ALB, listeners and target groups, so blue-green, the
# maintenance page, WAF, CloudFront and the failover are the same.
# ---------------------------------------------------------------------------

locals {
  ecs_count = var.compute_platform == "ecs" ? 1 : 0
  eks_count = var.compute_platform == "eks" ? 1 : 0

  # What the release scripts need to build the Kubernetes objects. ECS has the
  # same values in its task definition.
  kubernetes_settings = {
    app_port         = var.app_port
    maintenance_port = var.maintenance_port
    cpu              = "${floor(var.ecs_task_cpu * 1000 / 1024)}m"
    memory           = "${var.ecs_task_memory}Mi"
    min_pods         = var.ecs_min_tasks
    max_pods         = var.ecs_max_tasks
    cpu_target       = var.ecs_cpu_target_utilization
  }

  kubernetes_env = {
    NODE_ENV          = "production"
    PORT              = tostring(var.app_port)
    DB_WRITER_HOST    = module.database.global_writer_endpoint
    DB_PORT           = tostring(module.database.port)
    DB_NAME           = var.db_name
    REDIS_TLS         = "true"
    CACHE_TTL_SECONDS = tostring(var.cache_ttl_seconds)
  }
}

module "ecs_primary" {
  source    = "./modules/ecs-app"
  count     = local.ecs_count
  providers = { aws = aws.primary }

  name                         = "${local.name}-primary"
  cluster_name                 = "${local.name}-primary"
  vpc_id                       = module.network_primary.vpc_id
  private_subnet_ids           = module.network_primary.private_subnet_ids
  alb_security_group_id        = module.alb_primary.security_group_id
  blue_target_group_arn        = module.alb_primary.blue_target_group_arn
  green_target_group_arn       = module.alb_primary.green_target_group_arn
  image_blue                   = "${module.ecr_primary.repository_url}:${local.initial_image_tag}"
  image_green                  = "${module.ecr_primary.repository_url}:${local.initial_image_tag}"
  app_port                     = var.app_port
  task_cpu                     = var.ecs_task_cpu
  task_memory                  = var.ecs_task_memory
  min_tasks                    = var.ecs_min_tasks
  max_tasks                    = var.ecs_max_tasks
  cpu_target_utilization       = var.ecs_cpu_target_utilization
  db_writer_host               = module.database.global_writer_endpoint
  db_reader_host               = module.database.primary_reader_endpoint
  db_port                      = module.database.port
  db_name                      = var.db_name
  db_secret_arn                = module.database.master_secret_arn_primary
  redis_host                   = module.cache_primary.primary_endpoint
  redis_port                   = module.cache_primary.port
  redis_tls                    = true
  cache_ttl_seconds            = var.cache_ttl_seconds
  maintenance_image            = "${module.ecr_maintenance_primary.repository_url}:${local.initial_image_tag}"
  maintenance_target_group_arn = module.alb_primary.maintenance_target_group_arn
  maintenance_port             = var.maintenance_port
  log_retention_days           = var.log_retention_days
}

module "ecs_secondary" {
  source    = "./modules/ecs-app"
  count     = local.ecs_count
  providers = { aws = aws.secondary }

  name                         = "${local.name}-secondary"
  cluster_name                 = "${local.name}-secondary"
  vpc_id                       = module.network_secondary.vpc_id
  private_subnet_ids           = module.network_secondary.private_subnet_ids
  alb_security_group_id        = module.alb_secondary.security_group_id
  blue_target_group_arn        = module.alb_secondary.blue_target_group_arn
  green_target_group_arn       = module.alb_secondary.green_target_group_arn
  image_blue                   = "${module.ecr_secondary.repository_url}:${local.initial_image_tag}"
  image_green                  = "${module.ecr_secondary.repository_url}:${local.initial_image_tag}"
  app_port                     = var.app_port
  task_cpu                     = var.ecs_task_cpu
  task_memory                  = var.ecs_task_memory
  min_tasks                    = var.ecs_min_tasks
  max_tasks                    = var.ecs_max_tasks
  cpu_target_utilization       = var.ecs_cpu_target_utilization
  db_writer_host               = module.database.global_writer_endpoint
  db_reader_host               = module.database.secondary_reader_endpoint
  db_port                      = module.database.port
  db_name                      = var.db_name
  db_secret_arn                = module.database.master_secret_arn_secondary
  redis_host                   = module.cache_secondary.primary_endpoint
  redis_port                   = module.cache_secondary.port
  redis_tls                    = true
  cache_ttl_seconds            = var.cache_ttl_seconds
  maintenance_image            = "${module.ecr_maintenance_secondary.repository_url}:${local.initial_image_tag}"
  maintenance_target_group_arn = module.alb_secondary.maintenance_target_group_arn
  maintenance_port             = var.maintenance_port
  log_retention_days           = var.log_retention_days
}

module "eks_primary" {
  source    = "./modules/eks-app"
  count     = local.eks_count
  providers = { aws = aws.primary }

  name                  = "${local.name}-primary"
  kubernetes_version    = var.eks_kubernetes_version
  private_subnet_ids    = module.network_primary.private_subnet_ids
  alb_security_group_id = module.alb_primary.security_group_id
  app_port              = var.app_port
  maintenance_port      = var.maintenance_port
  public_access_cidrs   = var.eks_public_access_cidrs
  admin_role_arns       = var.eks_admin_role_arns
  log_retention_days    = var.log_retention_days
  target_group_arns = [
    module.alb_primary.blue_target_group_arn,
    module.alb_primary.green_target_group_arn,
    module.alb_primary.maintenance_target_group_arn,
  ]
}

module "eks_secondary" {
  source    = "./modules/eks-app"
  count     = local.eks_count
  providers = { aws = aws.secondary }

  name                  = "${local.name}-secondary"
  kubernetes_version    = var.eks_kubernetes_version
  private_subnet_ids    = module.network_secondary.private_subnet_ids
  alb_security_group_id = module.alb_secondary.security_group_id
  app_port              = var.app_port
  maintenance_port      = var.maintenance_port
  public_access_cidrs   = var.eks_public_access_cidrs
  admin_role_arns       = var.eks_admin_role_arns
  log_retention_days    = var.log_retention_days
  target_group_arns = [
    module.alb_secondary.blue_target_group_arn,
    module.alb_secondary.green_target_group_arn,
    module.alb_secondary.maintenance_target_group_arn,
  ]
}

# ---------------------------------------------------------------------------
# The release scripts read this parameter to know the platform. A release always
# goes to the platform that exists.
# ---------------------------------------------------------------------------

resource "aws_ssm_parameter" "compute_primary" {
  provider = aws.primary

  name        = "/${local.name}-primary/compute"
  description = "Compute platform and settings for the release scripts"
  type        = "String"

  value = var.compute_platform == "ecs" ? jsonencode({
    platform = "ecs"
    cluster  = one(module.ecs_primary[*].cluster_name)
    }) : jsonencode(merge(local.kubernetes_settings, {
      platform   = "eks"
      cluster    = one(module.eks_primary[*].cluster_name)
      vpc_id     = module.network_primary.vpc_id
      secret_arn = module.database.master_secret_arn_primary
      env = merge(local.kubernetes_env, {
        DB_READER_HOST = module.database.primary_reader_endpoint
        REDIS_HOST     = module.cache_primary.primary_endpoint
        REDIS_PORT     = tostring(module.cache_primary.port)
      })
  }))
}

resource "aws_ssm_parameter" "compute_secondary" {
  provider = aws.secondary

  name        = "/${local.name}-secondary/compute"
  description = "Compute platform and settings for the release scripts"
  type        = "String"

  value = var.compute_platform == "ecs" ? jsonencode({
    platform = "ecs"
    cluster  = one(module.ecs_secondary[*].cluster_name)
    }) : jsonencode(merge(local.kubernetes_settings, {
      platform   = "eks"
      cluster    = one(module.eks_secondary[*].cluster_name)
      vpc_id     = module.network_secondary.vpc_id
      secret_arn = module.database.master_secret_arn_secondary
      env = merge(local.kubernetes_env, {
        DB_READER_HOST = module.database.secondary_reader_endpoint
        REDIS_HOST     = module.cache_secondary.primary_endpoint
        REDIS_PORT     = tostring(module.cache_secondary.port)
      })
  }))
}
