output "urls" {
  description = "Public URL of each environment, through Cloudflare."
  value       = { for env, fqdn in local.fqdns : env => "https://${fqdn}" }
}

output "load_balancer" {
  description = "DNS name of the load balancer, Cloudflare's origin. Direct connections time out; only Cloudflare gets in."
  value       = aws_lb.app.dns_name
}

output "server_group" {
  description = "Auto Scaling group of the servers. make session opens a shell on one of them."
  value       = aws_autoscaling_group.servers.name
}

output "database_endpoint" {
  description = "PostgreSQL endpoint, reachable from the servers only."
  value       = aws_db_instance.main.address
}

output "database_admin_secret" {
  description = "Secrets Manager secret with the PostgreSQL admin password, rotated by RDS. Break glass only."
  value       = try(aws_db_instance.main.master_user_secret[0].secret_arn, null)
}

output "valkey_endpoints" {
  description = "Primary endpoint of each environment's Valkey, reachable from the servers only."
  value       = { for env, c in aws_elasticache_replication_group.cache : env => c.primary_endpoint_address }
}
