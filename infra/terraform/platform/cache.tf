# Valkey on ElastiCache, one replication group per environment, so a staging release can never
# read or flush production's notification queue. Production has a replica in the other zone and
# fails over to it on its own; staging is a single node. Both run with cluster mode disabled:
# the app's Redis client does not speak cluster mode, which ElastiCache Serverless requires.
#
# Nothing in Valkey has to survive a session: the notification queue, the failed-login counters
# and the room cache. Bookings live in PostgreSQL. Every cloud-up builds the caches empty.

locals {
  caches = {
    production = { nodes = 2 }
    staging    = { nodes = 1 }
  }
}

resource "aws_elasticache_subnet_group" "main" {
  name        = var.project
  description = "RoomBook Valkey: the private subnets of both zones"
  subnet_ids  = [for s in aws_subnet.private : s.id]
}

# A new AUTH token for each environment at every cloud-up, kept out of the state file:
# Terraform hands the same value, once, to the cache and to the parameter the servers read it
# from (parameters.tf). If an apply breaks off between the two, nobody knows the token any more,
# and the next make cloud-up builds that cache again.
ephemeral "random_password" "valkey_auth_token" {
  for_each = local.caches

  length  = 48
  special = false # it goes into a rediss:// URL
}

# trivy:ignore:AVD-AWS-0050 No cache snapshots: nothing in Valkey needs to survive, and the caches are rebuilt empty every session.
resource "aws_elasticache_replication_group" "cache" {
  for_each = local.caches

  replication_group_id = "${var.project}-${each.key}"
  description          = "RoomBook ${each.key}: notification queue, login limiter, room cache"
  engine               = "valkey"
  engine_version       = "9.2"
  node_type            = var.cache_node_type
  port                 = 6379

  num_cache_clusters          = each.value.nodes
  preferred_cache_cluster_azs = slice(local.azs, 0, each.value.nodes) # primary first, replica in the other zone
  automatic_failover_enabled  = each.value.nodes > 1
  multi_az_enabled            = each.value.nodes > 1

  subnet_group_name  = aws_elasticache_subnet_group.main.name
  security_group_ids = [aws_security_group.cache.id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  transit_encryption_mode    = "required"
  auth_token_wo              = ephemeral.random_password.valkey_auth_token[each.key].result
  auth_token_wo_version      = 1

  snapshot_retention_limit   = 0
  maintenance_window         = "sun:20:00-sun:21:00" # Monday 03:00 in Vietnam
  auto_minor_version_upgrade = true
  apply_immediately          = true
}
