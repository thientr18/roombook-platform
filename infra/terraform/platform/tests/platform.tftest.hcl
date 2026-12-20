# terraform test: runs offline against mocked providers, so it proves what the code asks AWS
# for, without an account. make tf-check and infra.yml run it.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  override_data {
    target = data.aws_ssm_parameter.ubuntu
    values = { value = "ami-0123456789abcdef0" }
  }
  override_data {
    target = data.aws_availability_zones.available
    values = { names = ["ap-southeast-1c", "ap-southeast-1a", "ap-southeast-1b"] }
  }
  override_data {
    target = data.aws_caller_identity.current
    values = { account_id = "123456789012" }
  }
  override_data {
    target = data.aws_iam_instance_profile.server
    values = { name = "roombook-server" }
  }
}

mock_provider "cloudflare" {
  override_data {
    target = data.cloudflare_ip_ranges.current
    values = { ipv4_cidrs = ["173.245.48.0/20", "103.21.244.0/22", "104.16.0.0/13"] }
  }
  override_data {
    target = data.cloudflare_zone.main
    values = { zone_id = "0123456789abcdef0123456789abcdef" }
  }
}

run "server_is_closed_and_hardened" {
  command = plan

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.https_from_cloudflare) == 3
    error_message = "One ingress rule per Cloudflare range, and nothing else."
  }
  assert {
    condition = alltrue([
      for r in aws_vpc_security_group_ingress_rule.https_from_cloudflare :
      r.from_port == 443 && r.to_port == 443 && r.ip_protocol == "tcp"
    ])
    error_message = "Ingress must be TCP 443 only."
  }
  assert {
    condition     = !contains([for r in aws_vpc_security_group_ingress_rule.https_from_cloudflare : r.cidr_ipv4], "0.0.0.0/0")
    error_message = "Ingress must never be open to the whole internet."
  }
  assert {
    condition     = toset([for r in aws_vpc_security_group_egress_rule.out : r.from_port]) == toset([80, 443])
    error_message = "Egress is HTTP and HTTPS only."
  }
  assert {
    condition     = aws_instance.server.metadata_options[0].http_tokens == "required"
    error_message = "IMDSv2 must be required."
  }
  assert {
    condition     = aws_instance.server.metadata_options[0].http_put_response_hop_limit == 2
    error_message = "Containers need a metadata hop limit of 2."
  }
  assert {
    condition     = aws_instance.server.root_block_device[0].encrypted && aws_instance.server.root_block_device[0].volume_type == "gp3"
    error_message = "The root volume must be encrypted gp3."
  }
  assert {
    condition     = aws_instance.server.instance_type == "t3a.medium" && aws_instance.server.credit_specification[0].cpu_credits == "standard"
    error_message = "t3a.medium with standard CPU credits."
  }
  assert {
    condition     = alltrue([for s in aws_subnet.public : !s.map_public_ip_on_launch])
    error_message = "Subnets must not hand out public addresses by default."
  }
  assert {
    condition     = join(",", sort(keys(aws_subnet.public))) == "ap-southeast-1a,ap-southeast-1b"
    error_message = "Two subnets, in the first two zones by name."
  }
}

run "dns_is_proxied" {
  command = plan

  assert {
    condition     = alltrue([for r in cloudflare_dns_record.app : r.proxied && r.type == "A" && r.ttl == 1])
    error_message = "Every record must be proxied, so the server's address stays hidden."
  }
  assert {
    condition     = join(",", sort([for r in cloudflare_dns_record.app : r.name])) == "rooms-staging.tran-thien.id.vn,rooms.tran-thien.id.vn"
    error_message = "Production is rooms, staging is rooms-staging, one level deep."
  }
}

run "nightly_stop" {
  command = plan

  assert {
    condition     = aws_scheduler_schedule.nightly_stop.schedule_expression == "cron(0 23 * * ? *)" && aws_scheduler_schedule.nightly_stop.schedule_expression_timezone == "Asia/Ho_Chi_Minh"
    error_message = "The server stops at 23:00 Vietnam time."
  }
  assert {
    condition     = aws_scheduler_schedule.nightly_stop.target[0].arn == "arn:aws:scheduler:::aws-sdk:ec2:stopInstances"
    error_message = "The schedule calls ec2:StopInstances."
  }
}
