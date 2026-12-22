# A VPC with two public subnets and an internet gateway. No NAT gateway (about 45 USD a month):
# the server has its own public address, and the security group lets in only Cloudflare.
# The second subnet costs nothing and is where a second server or a load balancer would go
# (step 3 in docs/scaling.md).

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(sort(data.aws_availability_zones.available.names), 0, 2)
}

# trivy:ignore:AVD-AWS-0178 No VPC flow logs: the only way in is 443 from Cloudflare, and Caddy logs every request (Day 3). Flow logs would cost more than the server for this traffic.
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true # the SSM agent and pgBackRest resolve AWS endpoints

  tags = { Name = var.project }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.project }
}

resource "aws_subnet" "public" {
  for_each = { for i, az in local.azs : az => i }

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, each.value)
  # Public addresses are given per instance (server.tf), never by default.
  map_public_ip_on_launch = false

  tags = { Name = "${var.project}-public-${each.key}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project}-public" }
}

# What makes a subnet "public": its route table sends 0.0.0.0/0 to an internet gateway.
resource "aws_route" "internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# The default security group of a new VPC allows everything between its members. Terraform
# takes it over and removes every rule, so nothing can use it by accident.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project}-default-unused" }
}
