# Four security groups, each letting in only the tier in front of it:
#
#   Cloudflare --443--> load balancer --80--> servers --5432--> PostgreSQL
#                                                     --6379--> Valkey
#
# Anyone who finds the load balancer's address and connects directly gets a timeout, and another
# Cloudflare customer fails the TLS handshake (origin-pull.tf). No port 22
# anywhere: admin access is Session Manager (ADR 3). Each group has a name prefix and is created
# before the one it replaces, so a change never has to detach a running server first.

data "cloudflare_ip_ranges" "current" {}

# --- load balancer ---------------------------------------------------------------------------

resource "aws_security_group" "alb" {
  name_prefix = "${var.project}-alb-"
  description = "RoomBook load balancer: HTTPS from Cloudflare only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-alb" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "alb_https_from_cloudflare" {
  for_each = toset(data.cloudflare_ip_ranges.current.ipv4_cidrs)

  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from Cloudflare"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "alb_to_servers" {
  security_group_id            = aws_security_group.alb.id
  description                  = "HTTP and health checks to the servers"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.server.id
}

# --- servers ---------------------------------------------------------------------------------

resource "aws_security_group" "server" {
  name_prefix = "${var.project}-server-"
  description = "RoomBook servers: HTTP from the load balancer only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-server" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "server_from_alb" {
  security_group_id            = aws_security_group.server.id
  description                  = "HTTP and health checks from the load balancer"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb.id
}

# Outbound to the internet: HTTPS (Systems Manager, GHCR, Telegram, Grafana Cloud) and HTTP
# (Ubuntu packages). DNS and time go to the VPC's link-local services, which security groups
# never filter.
resource "aws_vpc_security_group_egress_rule" "server_out" {
  for_each = { https = 443, http = 80 }

  security_group_id = aws_security_group.server.id
  description       = "Outbound ${upper(each.key)}"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  cidr_ipv4         = "0.0.0.0/0" #trivy:ignore:AVD-AWS-0104 the endpoints are AWS, GitHub, Ubuntu and Telegram addresses that change; no NAT or proxy to pin them
}

resource "aws_vpc_security_group_egress_rule" "server_to_data" {
  for_each = {
    postgres = { port = 5432, group = aws_security_group.database.id }
    valkey   = { port = 6379, group = aws_security_group.cache.id }
  }

  security_group_id            = aws_security_group.server.id
  description                  = "To ${each.key}"
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  referenced_security_group_id = each.value.group
}

# --- data services: no outbound rule at all ----------------------------------------------------

resource "aws_security_group" "database" {
  name_prefix = "${var.project}-database-"
  description = "RoomBook PostgreSQL: 5432 from the servers only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-database" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "database_from_servers" {
  security_group_id            = aws_security_group.database.id
  description                  = "PostgreSQL from the servers"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.server.id
}

resource "aws_security_group" "cache" {
  name_prefix = "${var.project}-valkey-"
  description = "RoomBook Valkey: 6379 from the servers only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-valkey" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "cache_from_servers" {
  security_group_id            = aws_security_group.cache.id
  description                  = "Valkey from the servers"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = aws_security_group.server.id
}
