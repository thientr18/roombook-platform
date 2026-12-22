# A VPC across two availability zones. The public subnets hold the load balancer and the
# servers; the private subnets, which have no route to the internet, hold PostgreSQL and Valkey.
# No NAT gateway (about 45 USD a month): each server has its own public address for outbound
# calls, and its security group lets in only the load balancer (security.tf).

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(sort(data.aws_availability_zones.available.names), 0, 2)
}

# trivy:ignore:AVD-AWS-0178 No VPC flow logs: the only way in is 443 from Cloudflare to the load balancer, and Caddy logs every request. Flow logs would cost more than this traffic is worth watching.
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true # RDS, ElastiCache and the AWS APIs resolve to addresses inside the VPC

  tags = { Name = var.project }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.project }
}

# 10.20.0.0/24 and 10.20.1.0/24
resource "aws_subnet" "public" {
  for_each = { for i, az in local.azs : az => i }

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, each.value)
  # Public addresses are given per server (servers.tf), never by default.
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

# 10.20.10.0/24 and 10.20.11.0/24, for the data services only.
resource "aws_subnet" "private" {
  for_each = { for i, az in local.azs : az => i }

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.key
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, each.value + 10)
  map_public_ip_on_launch = false

  tags = { Name = "${var.project}-private-${each.key}" }
}

# Only the VPC's own local route: nothing in these subnets can reach the internet, or be
# reached from it.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project}-private" }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

# The default security group of a new VPC allows everything between its members. Terraform
# takes it over and removes every rule, so nothing can use it by accident.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project}-default-unused" }
}
