# Zone-wide TLS settings, kept between sessions. The DNS records point at the load balancer,
# which is new every session, so they live in platform/.

data "cloudflare_zone" "main" {
  filter = {
    name = var.domain
  }
}

locals {
  zone_settings = {
    ssl              = "strict" # Full (strict): Cloudflare checks the load balancer's ACM certificate
    always_use_https = "on"
    min_tls_version  = "1.2"
  }
}

resource "cloudflare_zone_setting" "tls" {
  for_each = local.zone_settings

  zone_id    = data.cloudflare_zone.main.zone_id
  setting_id = each.key
  value      = each.value
}
