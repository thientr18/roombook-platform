# The very first session starts with an empty database: somebody has to create a role and a
# database for each environment, and only the RDS admin user can (deploy/release.sh does it, with
# deploy/database.sql). From then on both travel in every snapshot.
#
# So the servers may read the admin password in that one session and in no other. RDS makes a new
# secret for every instance it creates.

data "aws_iam_policy_document" "first_build" {
  count = var.first_build ? 1 : 0

  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_db_instance.main.master_user_secret[0].secret_arn]
  }
}

resource "aws_iam_role_policy" "first_build" {
  count = var.first_build ? 1 : 0

  name   = "first-build"
  role   = data.aws_iam_instance_profile.server.role_name
  policy = data.aws_iam_policy_document.first_build[0].json
}

# Where the password is. Without this parameter a server does not try.
resource "aws_ssm_parameter" "database_admin_secret" {
  for_each = var.first_build ? local.fqdns : {}

  name        = "/${var.project}/${each.key}/database-admin-secret"
  description = "${each.key}: secret with the RDS admin password, for the first build only. Written by platform/"
  type        = "String"
  tier        = "Standard"
  value       = aws_db_instance.main.master_user_secret[0].secret_arn
}
