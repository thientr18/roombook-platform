# The only way in: HTTPS from Cloudflare's proxies. Anyone who finds the server's address and
# connects directly gets a timeout. No port 22: admin access is Session Manager (ADR 3).

data "cloudflare_ip_ranges" "current" {}

resource "aws_security_group" "server" {
  name        = "${var.project}-server"
  description = "RoomBook server: 443 from Cloudflare only"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${var.project}-server" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "https_from_cloudflare" {
  for_each = toset(data.cloudflare_ip_ranges.current.ipv4_cidrs)

  security_group_id = aws_security_group.server.id
  description       = "HTTPS from Cloudflare"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value
}

# Outbound: HTTPS (Systems Manager, S3, GHCR, Telegram, Grafana Cloud) and HTTP (Ubuntu
# packages). DNS and time go to the VPC's link-local services, which security groups never filter.
resource "aws_vpc_security_group_egress_rule" "out" {
  for_each = { https = 443, http = 80 }

  security_group_id = aws_security_group.server.id
  description       = "Outbound ${upper(each.key)}"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  cidr_ipv4         = "0.0.0.0/0" #trivy:ignore:AVD-AWS-0104 the endpoints are AWS, GitHub, Ubuntu and Telegram addresses that change; no NAT or proxy to pin them
}
