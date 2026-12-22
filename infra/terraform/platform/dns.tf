# rooms and rooms-staging point at the load balancer. Proxied: browsers see Cloudflare's
# addresses, and only Cloudflare reaches the load balancer. The load balancer's name is new in
# every session, so Terraform updates the records with it; a server replaced in the middle of a
# session changes nothing here.

data "cloudflare_zone" "main" {
  filter = {
    name = var.domain
  }
}

locals {
  fqdns = { for env, host in var.hostnames : env => "${host}.${var.domain}" }
}

resource "cloudflare_dns_record" "app" {
  for_each = local.fqdns

  zone_id = data.cloudflare_zone.main.zone_id
  name    = each.value
  type    = "CNAME"
  content = aws_lb.app.dns_name
  proxied = true
  ttl     = 1 # 1 means automatic, required for proxied records
  comment = "RoomBook ${each.key}, managed by Terraform (platform)"
}
