# The servers: an Auto Scaling group of two, one in each availability zone, both built from one
# launch template: Ubuntu 24.04 LTS on x86, no SSH key, reached only through Systems Manager.
# When a server or its zone fails, the load balancer takes it out of rotation within 30 seconds
# and the group launches a replacement in a healthy zone, while the other server carries the load.

# Canonical publishes the current AMI ID of each release in a public Parameter Store path, so a
# rebuild always starts from the latest patched image.
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

# Created in foundation/ and kept between sessions (see server-iam.tf there).
data "aws_iam_instance_profile" "server" {
  name = "${var.project}-server"
}

# The provider's default tags reach neither the group nor the servers it launches, so both get
# them explicitly below. The deploy role finds the servers by their Project tag.
data "aws_default_tags" "current" {}

resource "aws_launch_template" "server" {
  name                   = "${var.project}-server"
  description            = "RoomBook server: Ubuntu 24.04, both environments behind Caddy"
  image_id               = nonsensitive(data.aws_ssm_parameter.ubuntu.value)
  instance_type          = var.instance_type
  update_default_version = true

  iam_instance_profile {
    name = data.aws_iam_instance_profile.server.name
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = true # outbound calls without a NAT gateway; 0.005 USD an hour each
    security_groups             = [aws_security_group.server.id]
    delete_on_termination       = true
  }

  # Unlimited: T3a instances get no launch credits, so a server built at the start of a session
  # would start with none, and in standard mode its first boot would crawl at its 20% baseline.
  # CPU time above the baseline costs 0.05 USD per vCPU-hour, a few cents per session.
  credit_specification {
    cpu_credits = "unlimited"
  }

  # IMDSv2 only, and a hop limit of 1: processes on the host (the SSM agent, deploy.sh) get the
  # instance role, containers behind Docker's bridge are one hop too far to reach it.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_type           = "gp3"
      volume_size           = var.root_volume_gb
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = filebase64("${path.module}/cloud-init.yaml")

  tag_specifications {
    resource_type = "instance"
    tags          = merge(data.aws_default_tags.current.tags, { Name = "${var.project}-server", Role = "app-server" })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(data.aws_default_tags.current.tags, { Name = "${var.project}-server-root" })
  }

  lifecycle {
    # A newer Ubuntu image appears every few weeks. Take it at the next cloud-up, not as a
    # rolling replacement in the middle of a session.
    ignore_changes = [image_id]
  }
}

resource "aws_autoscaling_group" "servers" {
  name                = var.project
  vpc_zone_identifier = [for s in aws_subnet.public : s.id]
  min_size            = var.server_count
  max_size            = var.server_count + 1 # room for a new server before an old one leaves
  desired_capacity    = var.server_count
  target_group_arns   = [aws_lb_target_group.servers.arn]

  # EC2 status checks replace a server whose instance, host or zone fails. ELB checks would also
  # replace one whose web stack stops answering; they are switched on with the Caddy
  # configuration, because until a server answers /healthz they would replace it every 10 minutes.
  health_check_type         = "EC2"
  health_check_grace_period = 600

  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }

  # A new launch template version (cloud-init, instance type) rolls through the group one server
  # at a time, and each new server is in service before an old one leaves, so two always serve.
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 100
      max_healthy_percentage = 150
      instance_warmup        = 300
    }
  }

  # terraform apply returns once the servers are in service.
  wait_for_capacity_timeout = "15m"

  dynamic "tag" {
    for_each = merge(data.aws_default_tags.current.tags, { Name = "${var.project}-servers" })
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = false # the servers' own tags come from the launch template
    }
  }

  # A server deploys both environments when it boots, so the data services and the parameters
  # that name them must exist first. In reverse, cloud-down removes the servers before the
  # database, so nothing writes while RDS takes the final snapshot.
  depends_on = [
    aws_lb_listener_rule.app,
    aws_ssm_parameter.database_host,
    aws_ssm_parameter.valkey_host,
    aws_ssm_parameter.valkey_auth_token,
  ]
}

# Safety net, with the database stop in schedule.tf: at night the group goes to zero servers in
# case make cloud-down was forgotten. The next terraform apply, in make cloud-up, brings them back.
resource "aws_autoscaling_schedule" "nightly_stop" {
  scheduled_action_name  = "${var.project}-nightly-stop"
  autoscaling_group_name = aws_autoscaling_group.servers.name
  recurrence             = "0 ${var.nightly_stop.hour} * * *"
  time_zone              = var.nightly_stop.timezone
  min_size               = 0
  max_size               = var.server_count + 1
  desired_capacity       = 0
}
