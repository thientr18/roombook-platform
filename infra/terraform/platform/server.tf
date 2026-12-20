# The server: Ubuntu 24.04 LTS on x86, no SSH key, reached only through Systems Manager.

# Canonical publishes the current AMI ID of each release in a public Parameter Store path, so a
# rebuild always starts from the latest patched image.
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

# Created in foundation/ and kept between sessions (see server-iam.tf there).
data "aws_iam_instance_profile" "server" {
  name = "${var.project}-server"
}

resource "aws_instance" "server" {
  ami                  = nonsensitive(data.aws_ssm_parameter.ubuntu.value)
  instance_type        = var.instance_type
  subnet_id            = aws_subnet.public[local.azs[0]].id
  iam_instance_profile = data.aws_iam_instance_profile.server.name

  vpc_security_group_ids      = [aws_security_group.server.id]
  associate_public_ip_address = true # 0.005 USD an hour, released with the instance

  # Burst only up to the CPU credits the instance earns: a runaway process cannot add
  # "unlimited" surplus charges. The load test on Day 6 measures what that baseline serves.
  credit_specification {
    cpu_credits = "standard"
  }

  # IMDSv2 only: a stolen request (SSRF) cannot read the role's credentials with a plain GET.
  # Hop limit 2, so containers behind Docker's bridge can still reach it.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "disabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${var.project}-server-root" }
  }

  user_data                   = file("${path.module}/cloud-init.yaml")
  user_data_replace_on_change = true

  tags = {
    Name = "${var.project}-server"
    Role = "app-server"
  }

  lifecycle {
    # A newer Ubuntu image appears every few weeks. Take it at the next cloud-up, not as a
    # replacement in the middle of a session.
    ignore_changes = [ami]
  }
}
