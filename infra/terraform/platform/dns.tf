# rooms and rooms-staging point at the new server's address every session. Proxied: browsers
# see Cloudflare's addresses, never the server's.

data "cloudflare_zone" "main" {
  filter = {
    name = var.domain
  }
}

resource "cloudflare_dns_record" "app" {
  for_each = var.hostnames

  zone_id = data.cloudflare_zone.main.zone_id
  name    = "${each.value}.${var.domain}"
  type    = "A"
  content = aws_instance.server.public_ip
  proxied = true
  ttl     = 1 # 1 means automatic, required for proxied records
  comment = "RoomBook ${each.key}, managed by Terraform (platform)"
}
