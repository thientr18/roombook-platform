# Only RoomBook's own Cloudflare zone gets in. Cloudflare's addresses are shared by all of its
# customers, so the security group alone would let any Cloudflare account point a host name at this
# load balancer. With Authenticated Origin Pulls, Cloudflare shows a client certificate that only
# this zone has, and the load balancer ends the TLS handshake of anyone who cannot.
#
# scripts/origin-cert.sh makes the pair: the certificate and its key go to Cloudflare, and only the
# CA certificate, which is public, comes to S3. No private key is in Terraform, its state or AWS.
# The trust store costs 0.0056 USD an hour.

data "aws_s3_object" "origin_pull_ca" {
  bucket = "${var.project}-tfstate-${data.aws_caller_identity.current.account_id}"
  key    = "origin-pull/ca.pem"
}

resource "aws_lb_trust_store" "cloudflare" {
  name                             = "${var.project}-cloudflare"
  ca_certificates_bundle_s3_bucket = data.aws_s3_object.origin_pull_ca.bucket
  ca_certificates_bundle_s3_key    = data.aws_s3_object.origin_pull_ca.key
  # A new certificate is a new version of the same object; this is how Terraform notices.
  ca_certificates_bundle_s3_object_version = data.aws_s3_object.origin_pull_ca.version_id
}
