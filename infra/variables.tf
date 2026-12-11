variable "aws_region" {
  type        = string
  description = "Primary AWS region"
  default     = "ap-southeast-2"
}

variable "availability_zones" {
  type        = list(string)
  description = "Two availability zones for multi-AZ deployment"
  default     = ["ap-southeast-2a", "ap-southeast-2b"]
}

variable "resource_prefix" {
  type        = string
  description = "Personal variant resource prefix and Project tag"
}

variable "theme" {
  type        = string
  description = "Personal variant application theme (APP_NAME)"
}

variable "app_owner" {
  type        = string
  description = "Student ID shown on / and /info"
  default     = "S23070505"
}

variable "vpc_cidr" {
  type        = string
  description = "Personal variant VPC CIDR"
}

variable "traffic_pattern" {
  type        = string
  description = "Personal variant traffic pattern"
}

variable "rpo_minutes" {
  type        = number
  description = "Personal variant RPO in minutes"
}

variable "rto_hours" {
  type        = number
  description = "Personal variant RTO in hours"
}

variable "monthly_budget_usd" {
  type        = number
  description = "Personal variant monthly budget cap in USD"
}

variable "db_engine" {
  type        = string
  description = "Personal variant self-hosted DB engine"
}

variable "clickhouse_required" {
  type        = bool
  description = "Whether ClickHouse analytics is required"
}

variable "cluster_type" {
  type        = string
  description = "Personal variant Kubernetes cluster architecture"
}

variable "hpa_cpu_target" {
  type        = number
  description = "Personal variant HPA CPU target percentage"
}

variable "password_min_length" {
  type        = number
  description = "Personal variant minimum password length"
}

variable "password_require_symbol" {
  type        = bool
  description = "Personal variant symbol requirement for passwords"
}

variable "alert_cpu_pct" {
  type        = number
  description = "Personal variant CPU alarm threshold (%)"
}

variable "alert_5xx_per_min" {
  type        = number
  description = "Personal variant 5xx errors per minute alarm threshold"
}

variable "backup_retention_days" {
  type        = number
  description = "Personal variant backup and snapshot retention in days"
}

variable "budget_alert_email" {
  type        = string
  description = "Optional email for budget/alarm notifications"
  default     = "stockholm666p@gmail.com"
}
