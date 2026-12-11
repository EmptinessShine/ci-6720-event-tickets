variable "resource_prefix" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "availability_zones" {
  type = list(string)
}

variable "db_subnet_ids" {
  type = list(string)
}

variable "db_sg_id" {
  type = string
}

variable "db_instance_profile" {
  type = string
}

variable "dlm_role_arn" {
  type = string
}

variable "s3_bucket_name" {
  type = string
}

variable "password_min_length" {
  type = number
}

variable "backup_retention_days" {
  type = number
}

variable "rpo_minutes" {
  type = number
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "aws_launch_template" "db_primary" {
  name_prefix   = "${var.resource_prefix}-db-primary-"
  image_id      = data.aws_ami.ubuntu.id
  instance_type = "t3.micro"

  iam_instance_profile {
    name = var.db_instance_profile
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 15
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [var.db_sg_id]
  }

  user_data = base64encode(templatefile("${path.module}/../../scripts/db-primary-userdata.sh", {
    resource_prefix     = var.resource_prefix
    aws_region          = var.aws_region
    s3_bucket_name      = var.s3_bucket_name
    password_min_length = var.password_min_length
    rpo_minutes         = var.rpo_minutes
    replica_cidr        = "10.44.22.0/24"
    app_cidr            = "10.44.0.0/16"
  }))

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name = "${var.resource_prefix}-db-primary"
      Role = "db-primary"
    }
  }
}

resource "aws_instance" "db_primary" {
  launch_template {
    id      = aws_launch_template.db_primary.id
    version = "$Latest"
  }

  subnet_id  = var.db_subnet_ids[0]
  private_ip = "10.44.21.10"

  tags = {
    Name = "${var.resource_prefix}-db-primary"
    Role = "db-primary"
  }
}

resource "aws_ebs_volume" "db_primary_data" {
  availability_zone = var.availability_zones[0]
  size              = 10
  type              = "gp3"
  encrypted         = true

  tags = {
    Name   = "${var.resource_prefix}-db-primary-data"
    Backup = "true"
  }
}

resource "aws_volume_attachment" "db_primary_data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.db_primary_data.id
  instance_id = aws_instance.db_primary.id
}

resource "aws_launch_template" "db_replica" {
  name_prefix   = "${var.resource_prefix}-db-replica-"
  image_id      = data.aws_ami.ubuntu.id
  instance_type = "t3.micro"

  iam_instance_profile {
    name = var.db_instance_profile
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 15
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [var.db_sg_id]
  }

  user_data = base64encode(templatefile("${path.module}/../../scripts/db-replica-userdata.sh", {
    resource_prefix     = var.resource_prefix
    aws_region          = var.aws_region
    primary_ip          = "10.44.21.10"
    password_min_length = var.password_min_length
  }))

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name = "${var.resource_prefix}-db-replica"
      Role = "db-replica"
    }
  }
}

resource "aws_instance" "db_replica" {
  launch_template {
    id      = aws_launch_template.db_replica.id
    version = "$Latest"
  }

  subnet_id  = var.db_subnet_ids[1]
  private_ip = "10.44.22.10"

  depends_on = [aws_volume_attachment.db_primary_data]

  tags = {
    Name = "${var.resource_prefix}-db-replica"
    Role = "db-replica"
  }
}

resource "aws_ebs_volume" "db_replica_data" {
  availability_zone = var.availability_zones[1]
  size              = 10
  type              = "gp3"
  encrypted         = true

  tags = {
    Name   = "${var.resource_prefix}-db-replica-data"
    Backup = "true"
  }
}

resource "aws_volume_attachment" "db_replica_data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.db_replica_data.id
  instance_id = aws_instance.db_replica.id
}

# --- DLM EBS Snapshot Lifecycle Policy (retention = 30 days) ---

resource "aws_dlm_lifecycle_policy" "db_snapshots" {
  description        = "${var.resource_prefix} PostgreSQL EBS data volume snapshots (${var.backup_retention_days}d retention)"
  execution_role_arn = var.dlm_role_arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]

    schedule {
      name = "daily-db-data-snapshots"

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["03:00"]
      }

      retain_rule {
        count = var.backup_retention_days
      }

      tags_to_add = {
        SnapshotCreator = "DLM"
        Project         = var.resource_prefix
      }

      copy_tags = true
    }

    target_tags = {
      Backup  = "true"
      Project = var.resource_prefix
    }
  }
}

output "primary_instance_id" {
  value = aws_instance.db_primary.id
}

output "primary_private_ip" {
  value = aws_instance.db_primary.private_ip
}

output "replica_instance_id" {
  value = aws_instance.db_replica.id
}

output "replica_private_ip" {
  value = aws_instance.db_replica.private_ip
}
