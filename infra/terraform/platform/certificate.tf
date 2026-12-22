# The load balancer's certificate: a free public ACM certificate for both host names, requested
# at every cloud-up and validated through Cloudflare DNS within minutes, while PostgreSQL is
# still being restored. Nobody handles a private key, and there is nothing to renew.
# Cloudflare's Full (strict) mode accepts it: a public CA signed it, for the names it connects to.

resource "aws_acm_certificate" "app" {
  domain_name               = local.fqdns["production"]
  subject_alternative_names = sort([for env, fqdn in local.fqdns : fqdn if env != "production"])
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# One validation record per host name. DNS only: ACM must see the record itself, not Cloudflare.
resource "cloudflare_dns_record" "acm_validation" {
  for_each = local.fqdns

  zone_id = data.cloudflare_zone.main.zone_id
  name    = trimsuffix(local.acm_validation[each.value].resource_record_name, ".")
  type    = local.acm_validation[each.value].resource_record_type
  content = trimsuffix(local.acm_validation[each.value].resource_record_value, ".")
  proxied = false
  ttl     = 60
  comment = "ACM validation for ${each.value}, managed by Terraform (platform)"
}

locals {
  acm_validation = { for o in aws_acm_certificate.app.domain_validation_options : o.domain_name => o }
}

# Waits until ACM has issued the certificate; the HTTPS listener uses it only then.
resource "aws_acm_certificate_validation" "app" {
  certificate_arn         = aws_acm_certificate.app.arn
  validation_record_fqdns = [for r in cloudflare_dns_record.acm_validation : r.name]
}
