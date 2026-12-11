variable "resource_prefix" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "alb_arn_suffix" {
  type = string
}

variable "tg_arn_suffix" {
  type = string
}

variable "asg_name" {
  type = string
}

variable "alert_cpu_pct" {
  type = number
}

variable "alert_5xx_per_min" {
  type = number
}

variable "budget_alert_email" {
  type = string
}

# --- CloudWatch Log Groups (7-day retention to stay inside 5 GB Free Tier) ---

resource "aws_cloudwatch_log_group" "app_pods" {
  name              = "/${var.resource_prefix}/app/pods"
  retention_in_days = 7
}

resource "aws_cloudwatch_log_group" "ingress_traefik" {
  name              = "/${var.resource_prefix}/ingress/traefik"
  retention_in_days = 7
}

resource "aws_cloudwatch_log_group" "db_postgresql" {
  name              = "/${var.resource_prefix}/db/postgresql"
  retention_in_days = 7
}

# --- SNS Topic & Email Subscription for Alerts ---

resource "aws_sns_topic" "alerts" {
  name = "${var.resource_prefix}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.budget_alert_email
}

# --- 5 CloudWatch Alarms (including variant CPU > 80% and 5xx > 5/min) ---

resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${var.resource_prefix}-cpu-above-${var.alert_cpu_pct}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Average"
  threshold           = var.alert_cpu_pct
  alarm_description   = "k3s agent ASG average CPUUtilization > ${var.alert_cpu_pct}%"
  treat_missing_data  = "notBreaching"

  dimensions = {
    AutoScalingGroupName = var.asg_name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "alb_5xx_high" {
  alarm_name          = "${var.resource_prefix}-5xx-above-${var.alert_5xx_per_min}-per-min"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  alarm_description   = "ALB + Target 5xx errors > ${var.alert_5xx_per_min} per minute"
  treat_missing_data  = "notBreaching"

  metric_query {
    id          = "e1"
    expression  = "m1 + m2"
    label       = "Total5xxPerMin"
    return_data = true
  }

  metric_query {
    id = "m1"
    metric {
      metric_name = "HTTPCode_Target_5XX_Count"
      namespace   = "AWS/ApplicationELB"
      period      = 60
      stat        = "Sum"
      dimensions = {
        LoadBalancer = var.alb_arn_suffix
      }
    }
  }

  metric_query {
    id = "m2"
    metric {
      metric_name = "HTTPCode_ELB_5XX_Count"
      namespace   = "AWS/ApplicationELB"
      period      = 60
      stat        = "Sum"
      dimensions = {
        LoadBalancer = var.alb_arn_suffix
      }
    }
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "${var.resource_prefix}-unhealthy-targets"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 2
  metric_name         = "UnHealthyHostCount"
  namespace           = "AWS/ApplicationELB"
  period              = 60
  statistic           = "Maximum"
  threshold           = 1
  alarm_description   = "One or more k3s targets failing /readyz health check"
  treat_missing_data  = "notBreaching"

  dimensions = {
    TargetGroup  = var.tg_arn_suffix
    LoadBalancer = var.alb_arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "p95_latency_high" {
  alarm_name          = "${var.resource_prefix}-p95-latency-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "TargetResponseTime"
  namespace           = "AWS/ApplicationELB"
  period              = 60
  extended_statistic  = "p95"
  threshold           = 0.5
  alarm_description   = "ALB p95 latency > 500ms"
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "db_disk_high" {
  alarm_name          = "${var.resource_prefix}-db-disk-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "disk_used_percent"
  namespace           = "CI6720/Database"
  period              = 300
  statistic           = "Maximum"
  threshold           = 80
  alarm_description   = "PostgreSQL /mnt/pgdata disk usage > 80%"
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

# --- CloudWatch Dashboard ---

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.resource_prefix}-dashboard"
  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "ALB Requests & 5XX Errors (${var.resource_prefix})"
          region = var.aws_region
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix, { stat = "Sum" }],
            [".", "HTTPCode_Target_5XX_Count", ".", ".", { stat = "Sum" }],
            [".", "HTTPCode_ELB_5XX_Count", ".", ".", { stat = "Sum" }]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "ALB p95 Latency & Healthy Targets"
          region = var.aws_region
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p95" }],
            [".", "HealthyHostCount", "TargetGroup", var.tg_arn_suffix, "LoadBalancer", var.alb_arn_suffix, { stat = "Average" }],
            [".", "UnHealthyHostCount", ".", ".", ".", ".", { stat = "Maximum" }]
          ]
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 12
        height = 6
        properties = {
          title  = "k3s Agent ASG CPUUtilization (Alert > ${var.alert_cpu_pct}%)"
          region = var.aws_region
          period = 60
          metrics = [
            ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.asg_name, { stat = "Average" }]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 6
        width  = 12
        height = 6
        properties = {
          title  = "PostgreSQL /mnt/pgdata Disk Used %"
          region = var.aws_region
          period = 300
          metrics = [
            ["CI6720/Database", "disk_used_percent", "path", "/mnt/pgdata", { stat = "Maximum" }]
          ]
        }
      }
    ]
  })
}

# --- Saved CloudWatch Logs Insights Query for request_id tracing ---

resource "aws_cloudwatch_query_definition" "trace_request_id" {
  name = "${var.resource_prefix}-trace-request-id"

  log_group_names = [
    aws_cloudwatch_log_group.app_pods.name,
    aws_cloudwatch_log_group.ingress_traefik.name,
  ]

  query_string = <<-EOT
    fields @timestamp, @logStream, @message
    | filter @message like /request_id/
    | sort @timestamp desc
    | limit 50
  EOT
}

output "sns_topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "dashboard_name" {
  value = aws_cloudwatch_dashboard.main.dashboard_name
}
