# terraform test: runs offline against mocked AWS and Cloudflare providers, so it proves what the
# code asks for without an account. make tf-check and infra.yml run it. The runs that compare one
# resource's ID with another's use command = apply: the mocks invent the IDs only then.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  # Real-looking ARNs and names where other resources validate them.
  mock_resource "aws_lb" {
    defaults = {
      arn      = "arn:aws:elasticloadbalancing:ap-southeast-1:123456789012:loadbalancer/app/roombook/0123456789abcdef"
      dns_name = "roombook-0123456789.ap-southeast-1.elb.amazonaws.com"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-southeast-1:123456789012:targetgroup/roombook-servers/0123456789abcdef" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-southeast-1:123456789012:listener/app/roombook/0123456789abcdef/fedcba9876543210" }
  }
  mock_resource "aws_lb_trust_store" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-southeast-1:123456789012:truststore/roombook-cloudflare/0123456789abcdef" }
  }
  override_data {
    target = data.aws_s3_object.origin_pull_ca
    values = { version_id = "v1" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/roombook-nightly-stop" }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      arn     = "arn:aws:rds:ap-southeast-1:123456789012:db:roombook"
      address = "roombook.abcdefghijkl.ap-southeast-1.rds.amazonaws.com"
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:ap-southeast-1:123456789012:secret:rds!db-0a1b2c3d-AbCdEf"
        secret_status = "active"
        kms_key_id    = "arn:aws:kms:ap-southeast-1:123456789012:key/00000000-0000-0000-0000-000000000000"
      }]
    }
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
  override_data {
    target = data.aws_default_tags.current
    values = { tags = { Project = "roombook", Environment = "shared", Owner = "thien", ManagedBy = "terraform/platform" } }
  }
  # What ACM returns once the certificate exists: one CNAME to create per host name.
  override_resource {
    target = aws_acm_certificate.app
    values = {
      arn = "arn:aws:acm:ap-southeast-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
      domain_validation_options = [
        { domain_name = "rooms.tran-thien.id.vn", resource_record_name = "_a1.rooms.tran-thien.id.vn.", resource_record_type = "CNAME", resource_record_value = "_b1.acm-validations.aws." },
        { domain_name = "rooms-staging.tran-thien.id.vn", resource_record_name = "_a2.rooms-staging.tran-thien.id.vn.", resource_record_type = "CNAME", resource_record_value = "_b2.acm-validations.aws." },
      ]
    }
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

variables {
  server_commit = "0123456789abcdef0123456789abcdef01234567"
}

run "edge_admits_only_cloudflare" {
  command = plan

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.alb_https_from_cloudflare) == 3
    error_message = "One ingress rule per Cloudflare range, and nothing else."
  }
  assert {
    condition = alltrue([
      for r in aws_vpc_security_group_ingress_rule.alb_https_from_cloudflare :
      r.from_port == 443 && r.to_port == 443 && r.ip_protocol == "tcp" && r.cidr_ipv4 != "0.0.0.0/0"
    ])
    error_message = "The load balancer admits TCP 443 from Cloudflare's ranges only, never the whole internet."
  }
  assert {
    condition     = aws_lb_listener.https.protocol == "HTTPS" && aws_lb_listener.https.ssl_policy == "ELBSecurityPolicy-TLS13-1-2-2021-06"
    error_message = "HTTPS only, TLS 1.2 or newer."
  }
  assert {
    condition     = aws_lb_listener.https.default_action[0].fixed_response[0].status_code == "404"
    error_message = "A host name that is not RoomBook's gets a 404."
  }
  assert {
    condition     = toset(flatten([for c in aws_lb_listener_rule.app.condition : c.host_header[0].values])) == toset(["rooms.tran-thien.id.vn", "rooms-staging.tran-thien.id.vn"])
    error_message = "Only RoomBook's two host names are forwarded to the servers."
  }
  assert {
    condition     = aws_lb.app.drop_invalid_header_fields && !aws_lb.app.internal
    error_message = "Invalid headers are dropped at the load balancer."
  }
  assert {
    condition     = aws_lb_target_group.servers.health_check[0].path == "/healthz" && aws_lb_target_group.servers.deregistration_delay == "30"
    error_message = "Health checks on /healthz; a leaving server is drained for 30 seconds, not 300."
  }
}

run "only_this_cloudflare_zone_gets_in" {
  command = apply

  assert {
    condition = (
      aws_lb_listener.https.mutual_authentication[0].mode == "verify" &&
      aws_lb_listener.https.mutual_authentication[0].trust_store_arn == aws_lb_trust_store.cloudflare.arn
    )
    error_message = "The load balancer must verify Cloudflare's client certificate; passthrough or off would let any Cloudflare account in."
  }
  assert {
    condition = (
      aws_lb_trust_store.cloudflare.ca_certificates_bundle_s3_bucket == "roombook-tfstate-123456789012" &&
      aws_lb_trust_store.cloudflare.ca_certificates_bundle_s3_key == "origin-pull/ca.pem" &&
      aws_lb_trust_store.cloudflare.ca_certificates_bundle_s3_object_version == "v1"
    )
    error_message = "The trust store follows the CA certificate that scripts/origin-cert.sh saved."
  }
}

run "servers_are_closed_and_hardened" {
  command = apply

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.server_from_alb.referenced_security_group_id == aws_security_group.alb.id &&
      aws_vpc_security_group_ingress_rule.server_from_alb.from_port == 80 &&
      aws_vpc_security_group_ingress_rule.server_from_alb.to_port == 80
    )
    error_message = "The servers admit port 80 from the load balancer and nothing else."
  }
  assert {
    condition     = toset([for r in aws_vpc_security_group_egress_rule.server_out : r.from_port]) == toset([80, 443])
    error_message = "Outbound to the internet is HTTP and HTTPS only."
  }
  assert {
    condition = (
      aws_vpc_security_group_egress_rule.server_to_data["postgres"].referenced_security_group_id == aws_security_group.database.id &&
      aws_vpc_security_group_egress_rule.server_to_data["valkey"].referenced_security_group_id == aws_security_group.cache.id
    )
    error_message = "The servers reach PostgreSQL and Valkey through their security groups, not by address."
  }
  assert {
    condition     = aws_launch_template.server.metadata_options[0].http_tokens == "required" && aws_launch_template.server.metadata_options[0].http_put_response_hop_limit == 1
    error_message = "IMDSv2 only, with a hop limit of 1 so containers cannot reach the instance role."
  }
  assert {
    condition     = aws_launch_template.server.credit_specification[0].cpu_credits == "unlimited"
    error_message = "A server built every session starts with no CPU credits; standard mode would throttle its first boot."
  }
  assert {
    condition     = aws_launch_template.server.block_device_mappings[0].ebs[0].encrypted == "true" && aws_launch_template.server.block_device_mappings[0].ebs[0].volume_type == "gp3"
    error_message = "The root volume must be encrypted gp3."
  }
  assert {
    condition     = one([for t in aws_launch_template.server.tag_specifications : t.tags if t.resource_type == "instance"])["Project"] == "roombook"
    error_message = "The servers carry the Project tag the deploy role looks for."
  }
  assert {
    condition = (
      aws_autoscaling_group.servers.min_size == 2 && aws_autoscaling_group.servers.desired_capacity == 2 &&
      aws_autoscaling_group.servers.max_size == 3
    )
    error_message = "Two servers, with room for a third during a replacement."
  }
  assert {
    condition     = toset(aws_autoscaling_group.servers.vpc_zone_identifier) == toset([for s in aws_subnet.public : s.id])
    error_message = "The servers spread over both public subnets, one zone each."
  }
  assert {
    condition     = toset(aws_autoscaling_group.servers.target_group_arns) == toset([aws_lb_target_group.servers.arn])
    error_message = "Every server registers with the load balancer."
  }
  assert {
    condition = (
      aws_autoscaling_group.servers.health_check_type == "ELB" &&
      aws_autoscaling_group.servers.wait_for_elb_capacity == 2
    )
    error_message = "A server that stops answering is replaced, and an apply waits for servers that answer."
  }
  assert {
    condition = alltrue([
      for h in aws_autoscaling_group.servers.initial_lifecycle_hook :
      h.lifecycle_transition == "autoscaling:EC2_INSTANCE_LAUNCHING" && h.default_result == "ABANDON" &&
      strcontains(base64decode(aws_launch_template.server.user_data), "--lifecycle-hook-name ${h.name} ")
    ]) && length(aws_autoscaling_group.servers.initial_lifecycle_hook) == 1
    error_message = "A server gets traffic only when its own first boot says so."
  }
  assert {
    condition     = strcontains(base64decode(aws_launch_template.server.user_data), "git fetch --quiet --depth 1 https://github.com/thientr18/roombook-platform.git 0123456789abcdef0123456789abcdef01234567")
    error_message = "Every server of a launch template configures itself from the same commit."
  }
  assert {
    condition     = aws_autoscaling_group.servers.instance_refresh[0].preferences[0].min_healthy_percentage == 100
    error_message = "A rolling replacement never drops below two serving servers."
  }
  assert {
    condition     = alltrue([for s in aws_subnet.public : !s.map_public_ip_on_launch])
    error_message = "Subnets must not hand out public addresses by default."
  }
  assert {
    condition     = join(",", sort(keys(aws_subnet.public))) == "ap-southeast-1a,ap-southeast-1b"
    error_message = "Two zones, the first two by name."
  }
}

run "data_services_are_private_and_redundant" {
  command = apply

  assert {
    condition = alltrue([
      for a in aws_route_table_association.private : a.route_table_id == aws_route_table.private.id
    ]) && aws_route.internet.route_table_id == aws_route_table.public.id
    error_message = "The private subnets use a route table without a route to the internet."
  }
  assert {
    condition = (
      toset(aws_db_subnet_group.main.subnet_ids) == toset([for s in aws_subnet.private : s.id]) &&
      toset(aws_elasticache_subnet_group.main.subnet_ids) == toset([for s in aws_subnet.private : s.id])
    )
    error_message = "PostgreSQL and Valkey live in the private subnets only."
  }
  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.database_from_servers.referenced_security_group_id == aws_security_group.server.id &&
      aws_vpc_security_group_ingress_rule.database_from_servers.from_port == 5432 &&
      aws_vpc_security_group_ingress_rule.cache_from_servers.referenced_security_group_id == aws_security_group.server.id &&
      aws_vpc_security_group_ingress_rule.cache_from_servers.from_port == 6379
    )
    error_message = "Only the servers reach PostgreSQL (5432) and Valkey (6379)."
  }
  assert {
    condition = (
      aws_db_instance.main.multi_az && aws_db_instance.main.storage_encrypted &&
      !aws_db_instance.main.publicly_accessible && aws_db_instance.main.engine_version == "18"
    )
    error_message = "PostgreSQL 18, Multi-AZ, encrypted and private."
  }
  assert {
    condition     = aws_db_instance.main.manage_master_user_password && aws_db_instance.main.password == null
    error_message = "RDS keeps the admin password in Secrets Manager; Terraform never sees it."
  }
  assert {
    condition = (
      !aws_db_instance.main.skip_final_snapshot &&
      startswith(aws_db_instance.main.final_snapshot_identifier, "roombook-final-") &&
      aws_db_instance.main.backup_retention_period == 7
    )
    error_message = "Every delete leaves a final snapshot, and point-in-time restore covers 7 days."
  }
  assert {
    condition     = one([for p in aws_db_parameter_group.postgres.parameter : p.value if p.name == "rds.force_ssl"]) == "1"
    error_message = "PostgreSQL refuses connections without TLS."
  }
  assert {
    condition     = one([for p in aws_db_parameter_group.postgres.parameter : p.apply_method if p.name == "rds.force_ssl"]) == "pending-reboot"
    error_message = "RDS keeps pending-reboot for a parameter that has its default value: with another method, every plan has a change."
  }
  assert {
    condition = (
      aws_elasticache_replication_group.cache["production"].num_cache_clusters == 2 &&
      aws_elasticache_replication_group.cache["production"].automatic_failover_enabled &&
      aws_elasticache_replication_group.cache["production"].multi_az_enabled
    )
    error_message = "Production's Valkey has a replica in the other zone and fails over on its own."
  }
  assert {
    condition = (
      aws_elasticache_replication_group.cache["staging"].num_cache_clusters == 1 &&
      !aws_elasticache_replication_group.cache["staging"].automatic_failover_enabled
    )
    error_message = "Staging's Valkey is a single node."
  }
  assert {
    condition = alltrue([
      for c in aws_elasticache_replication_group.cache :
      c.engine == "valkey" && c.transit_encryption_enabled && c.transit_encryption_mode == "required" && c.at_rest_encryption_enabled && c.auth_token == null
    ])
    error_message = "Valkey requires TLS, encrypts its disks, and its AUTH token is never stored in the state."
  }
  assert {
    condition     = alltrue([for p in aws_ssm_parameter.valkey_auth_token : p.type == "SecureString" && p.value_wo_version == 1])
    error_message = "The servers read each AUTH token from an encrypted parameter written once per session."
  }
}

run "restores_the_snapshot_cloud_up_passes" {
  command   = plan
  state_key = "restore" # a fresh state: the runs above already "created" the database

  variables {
    restore_snapshot = "roombook-final-0a1b2c3d"
  }

  assert {
    condition     = aws_db_instance.main.snapshot_identifier == "roombook-final-0a1b2c3d"
    error_message = "PostgreSQL is created from the snapshot cloud-up passes."
  }
}

run "servers_never_see_the_admin_password" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.first_build) == 0 && length(aws_ssm_parameter.database_admin_secret) == 0
    error_message = "Only the session that starts with an empty database may read it."
  }
}

run "the_first_build_creates_the_databases" {
  command   = apply
  state_key = "first-build"

  variables {
    first_build = true
  }

  assert {
    condition = (
      one(data.aws_iam_policy_document.first_build[0].statement).resources == toset([aws_db_instance.main.master_user_secret[0].secret_arn]) &&
      one(data.aws_iam_policy_document.first_build[0].statement).actions == toset(["secretsmanager:GetSecretValue"])
    )
    error_message = "The admin password of this one database, and nothing else."
  }
}

run "rejects_a_branch_as_server_commit" {
  command = plan

  variables {
    server_commit = "main"
  }

  expect_failures = [var.server_commit]
}

run "rejects_a_bad_snapshot_name" {
  command = plan

  variables {
    restore_snapshot = "not a snapshot"
  }

  expect_failures = [var.restore_snapshot]
}

run "rejects_zero_servers" {
  command = plan

  variables {
    server_count = 0
  }

  expect_failures = [var.server_count]
}

run "dns_points_at_the_load_balancer" {
  command = apply

  assert {
    condition = alltrue([
      for r in cloudflare_dns_record.app : r.proxied && r.type == "CNAME" && r.ttl == 1 && r.content == aws_lb.app.dns_name
    ])
    error_message = "Both host names are proxied CNAMEs to the load balancer."
  }
  assert {
    condition     = join(",", sort([for r in cloudflare_dns_record.app : r.name])) == "rooms-staging.tran-thien.id.vn,rooms.tran-thien.id.vn"
    error_message = "Production is rooms, staging is rooms-staging, one level deep."
  }
  assert {
    condition     = aws_acm_certificate.app.domain_name == "rooms.tran-thien.id.vn" && toset(aws_acm_certificate.app.subject_alternative_names) == toset(["rooms-staging.tran-thien.id.vn"])
    error_message = "One certificate covers both host names."
  }
  assert {
    condition = alltrue([
      for r in cloudflare_dns_record.acm_validation : !r.proxied && r.type == "CNAME" && endswith(r.content, "acm-validations.aws")
    ]) && length(cloudflare_dns_record.acm_validation) == 2
    error_message = "One DNS-only validation record per host name, so ACM can see it."
  }
}

run "nightly_stop" {
  command = plan

  assert {
    condition     = aws_iam_role.nightly_stop.permissions_boundary == "arn:aws:iam::123456789012:policy/roombook-boundary"
    error_message = "Every role carries the permissions boundary, or CI may not create it."
  }

  assert {
    condition = (
      aws_scheduler_schedule.nightly_stop.schedule_expression == "cron(0 3,23 * * ? *)" &&
      aws_scheduler_schedule.nightly_stop.schedule_expression_timezone == "Asia/Ho_Chi_Minh" &&
      aws_scheduler_schedule.nightly_stop.target[0].arn == "arn:aws:scheduler:::aws-sdk:rds:stopDBInstance"
    )
    error_message = "EventBridge Scheduler stops the database at 23:00 and at 03:00 Vietnam time."
  }
  assert {
    condition = (
      aws_autoscaling_schedule.nightly_stop.recurrence == "0 3,23 * * *" &&
      aws_autoscaling_schedule.nightly_stop.time_zone == "Asia/Ho_Chi_Minh" &&
      aws_autoscaling_schedule.nightly_stop.desired_capacity == 0 &&
      aws_autoscaling_schedule.nightly_stop.min_size == 0
    )
    error_message = "The servers go to zero at 23:00 and at 03:00 Vietnam time."
  }
}

# RDS builds for ten minutes and more. When cloud-up breaks off in that time, because the laptop
# falls asleep, the stop has to be there already.
run "nightly_stop_does_not_wait_for_the_database" {
  command   = apply
  state_key = "broken-off" # nothing that the runs above have built

  plan_options {
    target = [aws_scheduler_schedule.nightly_stop, aws_iam_role_policy.nightly_stop]
  }

  # In this run nobody can build the database, so nothing may need it.
  override_resource {
    target = aws_db_instance.main
    values = { arn = ["not an ARN"] }
  }

  assert {
    condition     = aws_scheduler_schedule.nightly_stop.target[0].input == jsonencode({ DbInstanceIdentifier = "roombook" })
    error_message = "It stops the database that platform/ builds."
  }
}
