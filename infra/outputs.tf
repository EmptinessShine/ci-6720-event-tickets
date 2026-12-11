output "vpc_id" {
  value = module.network.vpc_id
}

output "alb_dns_name" {
  value = module.cluster.alb_dns_name
}

output "alb_url" {
  value = "https://${module.cluster.alb_dns_name}"
}

output "ecr_repo_url" {
  value = module.storage.ecr_repo_url
}

output "s3_bucket_name" {
  value = module.storage.bucket_name
}

output "k3s_server_instance_id" {
  value = module.cluster.k3s_server_instance_id
}

output "k3s_server_private_ip" {
  value = module.cluster.k3s_server_private_ip
}

output "asg_name" {
  value = module.cluster.asg_name
}

output "db_primary_instance_id" {
  value = module.database.primary_instance_id
}

output "db_primary_private_ip" {
  value = module.database.primary_private_ip
}

output "db_replica_instance_id" {
  value = module.database.replica_instance_id
}

output "db_replica_private_ip" {
  value = module.database.replica_private_ip
}

output "sns_topic_arn" {
  value = module.monitoring.sns_topic_arn
}

output "cloudwatch_dashboard_name" {
  value = module.monitoring.dashboard_name
}
