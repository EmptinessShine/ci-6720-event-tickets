data "aws_caller_identity" "current" {}

module "network" {
  source             = "./modules/network"
  resource_prefix    = var.resource_prefix
  vpc_cidr           = var.vpc_cidr
  availability_zones = var.availability_zones
}

module "storage" {
  source                = "./modules/storage"
  resource_prefix       = var.resource_prefix
  account_id            = data.aws_caller_identity.current.account_id
  backup_retention_days = var.backup_retention_days
}

module "security" {
  source              = "./modules/security"
  resource_prefix     = var.resource_prefix
  aws_region          = var.aws_region
  account_id          = data.aws_caller_identity.current.account_id
  s3_bucket_arn       = module.storage.bucket_arn
  ecr_repo_arn        = module.storage.ecr_repo_arn
  password_min_length = var.password_min_length
  monthly_budget_usd  = var.monthly_budget_usd
  budget_alert_email  = var.budget_alert_email
}

module "database" {
  source                = "./modules/database"
  resource_prefix       = var.resource_prefix
  aws_region            = var.aws_region
  availability_zones    = var.availability_zones
  db_subnet_ids         = module.network.db_subnet_ids
  db_sg_id              = module.network.sg_db_id
  db_instance_profile   = module.security.db_instance_profile_name
  dlm_role_arn          = module.security.dlm_role_arn
  s3_bucket_name        = module.storage.bucket_name
  password_min_length   = var.password_min_length
  backup_retention_days = var.backup_retention_days
  rpo_minutes           = var.rpo_minutes

  depends_on = [module.network, module.security, module.storage]
}

module "cluster" {
  source               = "./modules/cluster"
  resource_prefix      = var.resource_prefix
  aws_region           = var.aws_region
  vpc_id               = module.network.vpc_id
  availability_zones   = var.availability_zones
  public_subnet_ids    = module.network.public_subnet_ids
  app_subnet_ids       = module.network.app_subnet_ids
  sg_alb_id            = module.network.sg_alb_id
  sg_app_id            = module.network.sg_app_id
  k3s_server_profile   = module.security.k3s_server_instance_profile_name
  k3s_agent_profile    = module.security.k3s_agent_instance_profile_name
  acm_certificate_arn  = module.security.acm_certificate_arn
  alert_cpu_pct        = var.alert_cpu_pct
  ecr_repo_url         = module.storage.ecr_repo_url
  s3_bucket_name       = module.storage.bucket_name
  db_primary_privateip = module.database.primary_private_ip

  depends_on = [module.network, module.security, module.storage, module.database]
}

module "monitoring" {
  source             = "./modules/monitoring"
  resource_prefix    = var.resource_prefix
  aws_region         = var.aws_region
  alb_arn_suffix     = module.cluster.alb_arn_suffix
  tg_arn_suffix      = module.cluster.tg_arn_suffix
  asg_name           = module.cluster.asg_name
  alert_cpu_pct      = var.alert_cpu_pct
  alert_5xx_per_min  = var.alert_5xx_per_min
  budget_alert_email = var.budget_alert_email
}
