output "instance_id" {
  description = "EC2 instance ID of the server."
  value       = aws_instance.server.id
}

output "public_ip" {
  description = "Direct connections to it time out; only Cloudflare gets in."
  value       = aws_instance.server.public_ip
}

output "urls" {
  description = "Public URL of each environment, through Cloudflare."
  value       = { for env, host in var.hostnames : env => "https://${host}.${var.domain}" }
}

output "session_command" {
  description = "Opens a shell on the server through Session Manager."
  value       = "aws ssm start-session --target ${aws_instance.server.id}"
}
