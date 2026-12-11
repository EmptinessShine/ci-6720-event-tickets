variable "resource_prefix" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "availability_zones" {
  type = list(string)
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "app_subnet_ids" {
  type = list(string)
}

variable "sg_alb_id" {
  type = string
}

variable "sg_app_id" {
  type = string
}

variable "k3s_server_profile" {
  type = string
}

variable "k3s_agent_profile" {
  type = string
}

variable "acm_certificate_arn" {
  type = string
}

variable "alert_cpu_pct" {
  type = number
}

variable "ecr_repo_url" {
  type = string
}

variable "s3_bucket_name" {
  type = string
}

variable "db_primary_privateip" {
  type = string
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# --- Application Load Balancer (2 AZs, HTTP->HTTPS redirect, /readyz health check) ---

resource "aws_lb" "this" {
  name                       = "${var.resource_prefix}-alb"
  internal                   = false
  load_balancer_type         = "application"
  security_groups            = [var.sg_alb_id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
  enable_deletion_protection = false

  tags = {
    Name = "${var.resource_prefix}-alb"
  }
}

resource "aws_lb_target_group" "app" {
  name     = "${var.resource_prefix}-tg"
  port     = 30080
  protocol = "HTTP"
  vpc_id   = data.aws_subnet.public_0.vpc_id

  health_check {
    enabled             = true
    path                = "/readyz"
    port                = "30080"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }

  tags = {
    Name = "${var.resource_prefix}-tg"
  }
}

data "aws_subnet" "public_0" {
  id = var.public_subnet_ids[0]
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# --- k3s Server (Control Plane + Self-hosted Runner) ---

resource "aws_launch_template" "k3s_server" {
  name_prefix   = "${var.resource_prefix}-k3s-server-"
  image_id      = data.aws_ami.ubuntu.id
  instance_type = "t3.small"

  iam_instance_profile {
    name = var.k3s_server_profile
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [var.sg_app_id]
  }

  user_data = base64encode(templatefile("${path.module}/../../scripts/k3s-server-userdata.sh", {
    resource_prefix = var.resource_prefix
    aws_region      = var.aws_region
    ecr_registry    = split("/", var.ecr_repo_url)[0]
    server_ip       = "10.44.11.10"
  }))

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name = "${var.resource_prefix}-k3s-server"
      Role = "k3s-server"
    }
  }
}

resource "aws_instance" "k3s_server" {
  launch_template {
    id      = aws_launch_template.k3s_server.id
    version = "$Latest"
  }

  subnet_id  = var.app_subnet_ids[0]
  private_ip = "10.44.11.10"

  tags = {
    Name = "${var.resource_prefix}-k3s-server"
    Role = "k3s-server"
  }
}

# --- k3s Agent Nodes (Auto Scaling Group across 2 AZs) ---

resource "aws_launch_template" "k3s_agent" {
  name_prefix   = "${var.resource_prefix}-k3s-agent-"
  image_id      = data.aws_ami.ubuntu.id
  instance_type = "t3.small"

  iam_instance_profile {
    name = var.k3s_agent_profile
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [var.sg_app_id]
  }

  user_data = base64encode(templatefile("${path.module}/../../scripts/k3s-agent-userdata.sh", {
    resource_prefix = var.resource_prefix
    aws_region      = var.aws_region
    server_ip       = "10.44.11.10"
  }))

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name = "${var.resource_prefix}-k3s-agent"
      Role = "k3s-agent"
    }
  }
}

resource "aws_autoscaling_group" "k3s_agents" {
  name                      = "${var.resource_prefix}-k3s-agents"
  min_size                  = 2
  desired_capacity          = 2
  max_size                  = 4
  vpc_zone_identifier       = var.app_subnet_ids
  target_group_arns         = [aws_lb_target_group.app.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 600

  launch_template {
    id      = aws_launch_template.k3s_agent.id
    version = "$Latest"
  }

  instance_refresh {
    strategy = "Rolling"
  }

  tag {
    key                 = "Name"
    value               = "${var.resource_prefix}-k3s-agent"
    propagate_at_launch = true
  }

  tag {
    key                 = "Project"
    value               = var.resource_prefix
    propagate_at_launch = true
  }

  depends_on = [aws_instance.k3s_server]
}

# --- Scaling Policies for traffic_pattern = "scheduled-peaks" ---

resource "aws_autoscaling_policy" "cpu_target_tracking" {
  name                   = "${var.resource_prefix}-asg-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.k3s_agents.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = min(65, var.alert_cpu_pct - 15)
  }
}

resource "aws_autoscaling_schedule" "peak_scale_out" {
  scheduled_action_name  = "${var.resource_prefix}-peak-scale-out"
  min_size               = 3
  max_size               = 4
  desired_capacity       = 3
  recurrence             = "0 13 * * *"
  autoscaling_group_name = aws_autoscaling_group.k3s_agents.name
}

resource "aws_autoscaling_schedule" "offpeak_scale_in" {
  scheduled_action_name  = "${var.resource_prefix}-offpeak-scale-in"
  min_size               = 2
  max_size               = 4
  desired_capacity       = 2
  recurrence             = "0 17 * * *"
  autoscaling_group_name = aws_autoscaling_group.k3s_agents.name
}

output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "alb_arn_suffix" {
  value = aws_lb.this.arn_suffix
}

output "tg_arn_suffix" {
  value = aws_lb_target_group.app.arn_suffix
}

output "asg_name" {
  value = aws_autoscaling_group.k3s_agents.name
}

output "k3s_server_instance_id" {
  value = aws_instance.k3s_server.id
}

output "k3s_server_private_ip" {
  value = aws_instance.k3s_server.private_ip
}
