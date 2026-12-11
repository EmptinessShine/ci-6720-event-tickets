variable "resource_prefix" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "account_id" {
  type = string
}

variable "s3_bucket_arn" {
  type = string
}

variable "ecr_repo_arn" {
  type = string
}

variable "password_min_length" {
  type = number
}

variable "monthly_budget_usd" {
  type = number
}

variable "budget_alert_email" {
  type = string
}

# --- Random secrets generated at apply time (stored in SSM Parameter Store) ---

resource "random_password" "db_admin" {
  length           = 20
  min_upper        = 3
  min_lower        = 3
  min_numeric      = 3
  min_special      = 3
  override_special = "!^*-_+="
}

resource "random_password" "db_app_rw" {
  length           = 20
  min_upper        = 3
  min_lower        = 3
  min_numeric      = 3
  min_special      = 3
  override_special = "!^*-_+="
}

resource "random_password" "db_app_ro" {
  length           = 20
  min_upper        = 3
  min_lower        = 3
  min_numeric      = 3
  min_special      = 3
  override_special = "!^*-_+="
}

resource "random_password" "db_repl" {
  length           = 20
  min_upper        = 3
  min_lower        = 3
  min_numeric      = 3
  min_special      = 3
  override_special = "!^*-_+="
}

resource "random_password" "app_secret_key" {
  length  = 48
  special = false
}

resource "random_password" "k3s_token" {
  length  = 40
  special = false
}

locals {
  ssm_params = {
    "db/admin_password"  = random_password.db_admin.result
    "db/app_rw_password" = random_password.db_app_rw.result
    "db/app_ro_password" = random_password.db_app_ro.result
    "db/repl_password"   = random_password.db_repl.result
    "app/secret_key"     = random_password.app_secret_key.result
    "k3s/token"          = random_password.k3s_token.result
  }
}

resource "aws_ssm_parameter" "secrets" {
  for_each = local.ssm_params
  name     = "/${var.resource_prefix}/${each.key}"
  type     = "SecureString"
  value    = each.value
}

# --- Self-signed TLS certificate imported to ACM ---

resource "tls_private_key" "alb" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "alb" {
  private_key_pem = tls_private_key.alb.private_key_pem

  subject {
    common_name  = "${var.resource_prefix}.local"
    organization = "CSS4005 Event Tickets"
  }

  dns_names = [
    "*.${var.aws_region}.elb.amazonaws.com",
    "${var.resource_prefix}.local",
  ]

  validity_period_hours = 720
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
}

resource "aws_acm_certificate" "alb" {
  private_key      = tls_private_key.alb.private_key_pem
  certificate_body = tls_self_signed_cert.alb.cert_pem

  tags = {
    Name = "${var.resource_prefix}-alb-cert"
  }
}

# --- Least-privilege IAM Roles & Instance Profiles ---

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# 1. k3s server role (also hosts CI/CD self-hosted runner)
resource "aws_iam_role" "k3s_server" {
  name               = "${var.resource_prefix}-k3s-server-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "k3s_server_ssm" {
  role       = aws_iam_role.k3s_server.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "k3s_server_least_priv" {
  name = "${var.resource_prefix}-k3s-server-policy"
  role = aws_iam_role.k3s_server.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadAppSecretsFromSSM"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:GetParameters"]
        Resource = "arn:aws:ssm:${var.aws_region}:${var.account_id}:parameter/${var.resource_prefix}/*"
      },
      {
        Sid      = "EcrAuthToken"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "EcrRepoPushPull"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage",
          "ecr:PutImage",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:DescribeImageScanFindings",
          "ecr:DescribeImages"
        ]
        Resource = var.ecr_repo_arn
      },
      {
        Sid      = "DescribeAlbForSmokeTest"
        Effect   = "Allow"
        Action   = ["elasticloadbalancing:DescribeLoadBalancers"]
        Resource = "*"
      },
      {
        Sid    = "S3AppPrefixReadWrite"
        Effect = "Allow"
        Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = [
          "${var.s3_bucket_arn}/items/*",
          "${var.s3_bucket_arn}/backups/*"
        ]
      },
      {
        Sid      = "S3BucketHeadList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = var.s3_bucket_arn
      },
      {
        Sid      = "CloudWatchLogsWrite"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams", "logs:DescribeLogGroups"]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "k3s_server" {
  name = "${var.resource_prefix}-k3s-server-profile"
  role = aws_iam_role.k3s_server.name
}

# 2. k3s agent role (worker nodes)
resource "aws_iam_role" "k3s_agent" {
  name               = "${var.resource_prefix}-k3s-agent-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "k3s_agent_ssm" {
  role       = aws_iam_role.k3s_agent.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "k3s_agent_least_priv" {
  name = "${var.resource_prefix}-k3s-agent-policy"
  role = aws_iam_role.k3s_agent.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadK3sTokenOnly"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = "arn:aws:ssm:${var.aws_region}:${var.account_id}:parameter/${var.resource_prefix}/k3s/token"
      },
      {
        Sid      = "EcrAuthToken"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "EcrReadOnlyPull"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage"
        ]
        Resource = var.ecr_repo_arn
      },
      {
        Sid      = "S3ItemsPrefixOnly"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${var.s3_bucket_arn}/items/*"
      },
      {
        Sid      = "S3BucketHead"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = var.s3_bucket_arn
      },
      {
        Sid      = "CloudWatchLogsWrite"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams", "logs:DescribeLogGroups"]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "k3s_agent" {
  name = "${var.resource_prefix}-k3s-agent-profile"
  role = aws_iam_role.k3s_agent.name
}

# 3. Database VM role
resource "aws_iam_role" "db" {
  name               = "${var.resource_prefix}-db-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "db_ssm" {
  role       = aws_iam_role.db.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "db_least_priv" {
  name = "${var.resource_prefix}-db-policy"
  role = aws_iam_role.db.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadDbSecretsOnly"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:GetParameters"]
        Resource = "arn:aws:ssm:${var.aws_region}:${var.account_id}:parameter/${var.resource_prefix}/db/*"
      },
      {
        Sid      = "S3BackupsPrefixOnly"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = "${var.s3_bucket_arn}/backups/*"
      },
      {
        Sid      = "S3BackupsList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = var.s3_bucket_arn
      },
      {
        Sid    = "CloudWatchLogsAndMetrics"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams",
          "cloudwatch:PutMetricData"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "db" {
  name = "${var.resource_prefix}-db-profile"
  role = aws_iam_role.db.name
}

# 4. DLM snapshot lifecycle role
data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  name               = "${var.resource_prefix}-dlm-role"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

# --- AWS Budget at variant cap ($25/month) ---

resource "aws_budgets_budget" "monthly" {
  name         = "${var.resource_prefix}-monthly-${var.monthly_budget_usd}usd"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_alert_email]
  }
}

output "k3s_server_instance_profile_name" {
  value = aws_iam_instance_profile.k3s_server.name
}

output "k3s_agent_instance_profile_name" {
  value = aws_iam_instance_profile.k3s_agent.name
}

output "db_instance_profile_name" {
  value = aws_iam_instance_profile.db.name
}

output "dlm_role_arn" {
  value = aws_iam_role.dlm.arn
}

output "acm_certificate_arn" {
  value = aws_acm_certificate.alb.arn
}
