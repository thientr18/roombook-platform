output "state_bucket" {
  description = "S3 bucket with the Terraform state of both stacks."
  value       = aws_s3_bucket.state.bucket
}

output "audit_bucket" {
  description = "S3 bucket with the CloudTrail logs, shell logs and deploy output."
  value       = aws_s3_bucket.audit.bucket
}

output "deploy_documents" {
  description = "SSM document that deploys each environment, for release.yml."
  value       = { for env, d in aws_ssm_document.deploy : env => d.name }
}

output "server_instance_profile" {
  description = "Instance profile that platform/ gives the servers."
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
