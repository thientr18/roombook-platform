# terraform test: offline, against mocked providers.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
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

mock_provider "cloudflare" {}


variables {
  alert_email = "alerts@example.com"
}

run "ci_roles_trust_only_this_repository" {
  command = plan

  assert {
    condition     = join(",", one([for c in data.aws_iam_policy_document.github_trust["apply"].statement[0].condition : c if c.variable == "token.actions.githubusercontent.com:sub"]).values) == "repo:thientr18/roombook-platform:environment:infra"
    error_message = "gha-apply must trust only the infra environment of this repository."
  }
  assert {
    condition     = join(",", sort(one([for c in data.aws_iam_policy_document.github_trust["deploy"].statement[0].condition : c if c.variable == "token.actions.githubusercontent.com:sub"]).values)) == "repo:thientr18/roombook-platform:environment:production,repo:thientr18/roombook-platform:environment:staging"
    error_message = "gha-deploy must trust only the staging and production environments."
  }
  assert {
    condition = alltrue(flatten([
      for d in data.aws_iam_policy_document.github_trust : [
        for c in d.statement[0].condition : [for v in c.values : startswith(v, "repo:thientr18/roombook-platform:")] if c.variable == "token.actions.githubusercontent.com:sub"
      ]
    ]))
    error_message = "No trust policy may accept another repository or a wildcard."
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
