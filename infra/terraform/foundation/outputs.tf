output "state_bucket" {
  description = "S3 bucket with the Terraform state of both stacks."
  value       = aws_s3_bucket.state.bucket
}

output "backup_bucket" {
  description = "S3 bucket for the database backups."
  value       = aws_s3_bucket.backups.bucket
}

output "server_instance_profile" {
  description = "Instance profile that platform/ gives the server."
  value       = aws_iam_instance_profile.server.name
}

output "github_role_arns" {
  description = "Role ARNs for the workflows (they build them from the AWS_ACCOUNT_ID variable)."
  value       = { for k, r in aws_iam_role.github : k => r.arn }
}

output "parameters_to_fill" {
  description = "Set each value with make params-set (docs/cloud.md)."
  value       = sort(keys(aws_ssm_parameter.secret))
}
