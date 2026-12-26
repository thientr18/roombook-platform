# terraform test: offline, against mocked providers.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  # Real-looking ARNs where other resources validate them.
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::123456789012:policy/roombook-boundary" }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com" }
  }
  mock_resource "aws_ce_anomaly_monitor" {
    defaults = { arn = "arn:aws:ce::123456789012:anomalymonitor/abc" }
  }
  override_data {
    target = data.aws_caller_identity.current
    values = { account_id = "123456789012" }
  }
  override_data {
    target = data.aws_partition.current
    values = { partition = "aws" }
  }
}

# The state bucket is imported in real runs; a mock provider cannot import.
override_resource {
  target = aws_s3_bucket.state
  values = { bucket = "roombook-tfstate-123456789012", arn = "arn:aws:s3:::roombook-tfstate-123456789012", id = "roombook-tfstate-123456789012" }
}

override_resource {
  target = aws_s3_bucket.audit
  values = { bucket = "roombook-audit-123456789012", arn = "arn:aws:s3:::roombook-audit-123456789012", id = "roombook-audit-123456789012" }
}

mock_provider "cloudflare" {}

variables {
  alert_email = "alerts@example.com"
}

run "ci_roles_trust_only_this_repository" {
  command = plan

  assert {
    condition     = join(",", one([for c in data.aws_iam_policy_document.github_trust["apply"].statement[0].condition : c if c.variable == "token.actions.githubusercontent.com:sub"]).values) == "repo:thientr18@89118121/roombook-platform@1492944252:environment:infra"
    error_message = "gha-apply must trust only the infra environment of this repository."
  }
  assert {
    condition = alltrue([
      for env in ["staging", "production"] :
      join(",", one([for c in data.aws_iam_policy_document.github_trust["deploy-${env}"].statement[0].condition : c if c.variable == "token.actions.githubusercontent.com:sub"]).values) == "repo:thientr18@89118121/roombook-platform@1492944252:environment:${env}"
    ])
    error_message = "Each deploy role must trust its own environment only."
  }
  assert {
    condition     = join(",", one([for c in data.aws_iam_policy_document.github_trust["plan"].statement[0].condition : c if c.variable == "token.actions.githubusercontent.com:sub"]).values) == "repo:thientr18@89118121/roombook-platform@1492944252:pull_request"
    error_message = "gha-plan is for pull requests; main has its own role."
  }
  assert {
    condition = alltrue(flatten([
      for d in data.aws_iam_policy_document.github_trust : [
        for c in d.statement[0].condition : [for v in c.values : startswith(v, "repo:thientr18@89118121/roombook-platform@1492944252:")] if c.variable == "token.actions.githubusercontent.com:sub"
      ]
    ]))
    error_message = "No trust policy may accept another repository or a wildcard."
  }
  assert {
    condition = alltrue([
      for role, workflow in { plan-main = "infra", apply = "infra", deploy-staging = "release", deploy-production = "release" } :
      one([for c in data.aws_iam_policy_document.github_trust[role].statement[0].condition : one(c.values) if c.variable == "token.actions.githubusercontent.com:job_workflow_ref"]) == "thientr18/roombook-platform/.github/workflows/${workflow}.yml@refs/heads/main"
    ])
    error_message = "release.yml has a token for main too, and must not get the role that plans with it; nor may any other workflow."
  }
  assert {
    condition     = alltrue(flatten([for d in data.aws_iam_policy_document.github_trust : [for c in d.statement[0].condition : c.test == "StringEquals"]]))
    error_message = "sub must be compared exactly (StringEquals), never with wildcards."
  }
}

run "parameters" {
  command = plan

  assert {
    condition     = length(aws_ssm_parameter.secret) == 10
    error_message = "Five secrets for each of two environments; platform/ writes the Valkey tokens itself."
  }
  assert {
    condition     = alltrue([for p in aws_ssm_parameter.secret : p.type == "SecureString" && p.tier == "Standard"])
    error_message = "Every secret is a free, KMS-encrypted SecureString."
  }
  assert {
    condition     = !anytrue([for p in aws_ssm_parameter.secret : startswith(p.name, "/roombook/operator/")])
    error_message = "Operator parameters are created by hand, never by Terraform."
  }
}

run "server_cannot_read_operator_parameters" {
  command = plan

  assert {
    condition     = !anytrue([for r in data.aws_iam_policy_document.server.statement[0].resources : strcontains(r, "/operator")])
    error_message = "The servers must not read the Cloudflare token."
  }
  assert {
    condition = toset(one([for s in data.aws_iam_policy_document.server.statement : s if s.sid == "NoOtherParameters" && s.effect == "Deny"]).not_resources) == toset([
      "arn:aws:ssm:ap-southeast-1:123456789012:parameter/roombook/staging/*",
      "arn:aws:ssm:ap-southeast-1:123456789012:parameter/roombook/production/*",
      "arn:aws:ssm:ap-southeast-1::parameter/aws/service/*",
    ])
    error_message = "AmazonSSMManagedInstanceCore allows GetParameter on everything; the deny must stay."
  }
}

run "creates_anomaly_monitor_when_none_exists" {
  command = plan

  assert {
    condition     = length(aws_ce_anomaly_monitor.services) == 1
    error_message = "Without an existing monitor, foundation creates one."
  }
}

run "reuses_existing_anomaly_monitor" {
  command = plan

  variables {
    existing_anomaly_monitor_arn = "arn:aws:ce::123456789012:anomalymonitor/abc"
  }

  assert {
    condition     = length(aws_ce_anomaly_monitor.services) == 0
    error_message = "An existing AWS services monitor is reused, not duplicated."
  }
  assert {
    condition     = join(",", aws_ce_anomaly_subscription.email.monitor_arn_list) == "arn:aws:ce::123456789012:anomalymonitor/abc"
    error_message = "The subscription points at the existing monitor."
  }
}

run "budget_ignores_credits" {
  command = plan

  assert {
    condition     = aws_budgets_budget.monthly.cost_types[0].include_credit == false
    error_message = "Credits would hide the real spending."
  }
  assert {
    condition     = length(aws_budgets_budget.monthly.notification) == 3
    error_message = "40% and 100% actual, 100% forecast."
  }
}

run "deploy_roles_stay_in_their_environment" {
  command = apply

  assert {
    condition = alltrue([
      for env in ["staging", "production"] :
      strcontains(aws_ssm_document.deploy[env].content, "deploy.sh ${env} ") &&
      jsondecode(aws_ssm_document.deploy[env].content).parameters.Tag.allowedPattern == "^sha-[0-9a-f]{40}$" &&
      jsondecode(aws_ssm_document.deploy[env].content).parameters.Step.allowedValues == ["prepare", "activate"]
    ])
    error_message = "Each document deploys one environment and accepts nothing but a release and a step."
  }
  assert {
    condition = alltrue([
      for doc in data.aws_iam_policy_document.github_deploy :
      !anytrue([for s in doc.statement : anytrue([for r in s.resources : strcontains(r, "AWS-RunShellScript")])])
    ])
    error_message = "No deploy role may run arbitrary shell commands."
  }
  assert {
    condition = alltrue([
      for env, extra in { staging = [], production = ["production/telegram-bot-token", "production/telegram-chat-id"] } :
      toset(flatten([for s in data.aws_iam_policy_document.github_deploy[env].statement : s.resources if contains(s.actions, "ssm:GetParameter")])) ==
      toset([for name in concat(["${env}/release"], extra) : "arn:aws:ssm:ap-southeast-1:123456789012:parameter/roombook/${name}"])
    ])
    error_message = "A deploy role reads its own release and, for the release note, production's bot. No other secret."
  }
}

run "every_role_carries_the_boundary" {
  command = apply

  assert {
    condition = alltrue([
      for r in concat(values(aws_iam_role.github), [aws_iam_role.server]) : r.permissions_boundary == aws_iam_policy.boundary.arn
    ])
    error_message = "A role without the boundary is a way around it."
  }
  assert {
    condition     = aws_iam_policy.boundary.name == "roombook-boundary"
    error_message = "platform/ names the boundary in its own role."
  }
}

run "pull_requests_cannot_read_secrets" {
  command = plan

  assert {
    condition = toset(one([for s in data.aws_iam_policy_document.github_plan.statement : s if s.sid == "OnlyTheseParameters"]).not_resources) == toset([
      "arn:aws:ssm:ap-southeast-1:123456789012:parameter/roombook/operator/alert-email",
      "arn:aws:ssm:ap-southeast-1:123456789012:parameter/roombook/operator/cloudflare-read-token",
      "arn:aws:ssm:ap-southeast-1::parameter/aws/service/*",
    ])
    error_message = "A pull request reads the alert e-mail, the Cloudflare read token and AWS's public parameters, nothing else."
  }
  assert {
    condition     = contains([for s in data.aws_iam_policy_document.github_plan_common.statement : s.sid if s.effect == "Deny"], "NoParametersByPath")
    error_message = "GetParametersByPath ignores denies on the paths below, so it is denied everywhere."
  }
}

run "pull_requests_cannot_lock_the_state" {
  command = plan

  assert {
    condition = alltrue([
      for s in concat(data.aws_iam_policy_document.github_plan.statement, data.aws_iam_policy_document.github_plan_common.statement) :
      s.effect == "Deny"
    ])
    error_message = "The role for pull requests may write nothing, not even a lock: it would stop make cloud-up and make cloud-down."
  }
  assert {
    condition     = contains([for s in data.aws_iam_policy_document.github_plan_main.statement : s.sid], "StateLockFile")
    error_message = "The plan on main is applied later, so it locks the state."
  }
}

run "audit_trail_covers_the_account" {
  command = plan

  assert {
    condition     = aws_cloudtrail.main.is_multi_region_trail && aws_cloudtrail.main.include_global_service_events && aws_cloudtrail.main.enable_log_file_validation
    error_message = "IAM and sign-in events are recorded in us-east-1, and a changed log file must show."
  }
  assert {
    condition     = jsondecode(aws_ssm_document.session_preferences.content).inputs.s3BucketName == "roombook-audit-123456789012" && aws_ssm_document.session_preferences.name == "SSM-SessionManagerRunShell"
    error_message = "Every shell is logged to the audit bucket, under the document name that AWS uses by default."
  }
}
