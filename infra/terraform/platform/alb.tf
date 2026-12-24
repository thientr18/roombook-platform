# One Application Load Balancer across both public subnets: the only thing Cloudflare talks to.
# It ends TLS with the ACM certificate and sends HTTP, inside the VPC, to Caddy on each server,
# which routes by host name to the live colour of production or staging.

# trivy:ignore:AVD-AWS-0053 Internet-facing on purpose: Cloudflare's proxy is its only client, and the security group admits nothing else.
resource "aws_lb" "app" {
  name               = var.project
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets            = [for s in aws_subnet.public : s.id]

  drop_invalid_header_fields = true  # a request with a malformed header never reaches Caddy
  enable_deletion_protection = false # rebuilt every session; make cost-check proves it is gone
  idle_timeout               = 60
}

# Caddy answers /healthz on every server with the liveness of the live production colour.
# Liveness, not readiness: while PostgreSQL fails over, every server would fail a readiness
# check at once, and the load balancer would have nowhere better to send requests.
resource "aws_lb_target_group" "servers" {
  name        = "${var.project}-servers"
  port        = 80
  protocol    = "HTTP"
  target_type = "instance"
  vpc_id      = aws_vpc.main.id

  # Time for requests in flight to finish when a server leaves. The default of 300 seconds
  # would hold every replacement and every rolling update for five minutes.
  deregistration_delay = 30

  # A failed server is out of rotation after 3 failed checks, 30 seconds.
  health_check {
    path                = "/healthz"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06" # TLS 1.3 and 1.2 only
  certificate_arn   = aws_acm_certificate_validation.app.certificate_arn

  # No client certificate from this zone, no connection (origin-pull.tf).
  mutual_authentication {
    mode            = "verify"
    trust_store_arn = aws_lb_trust_store.cloudflare.arn
  }

  # A host name other than RoomBook's gets a 404 from the load balancer itself.
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Not found"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "app" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  condition {
    host_header {
      values = sort(values(local.fqdns))
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.servers.arn
  }
}
