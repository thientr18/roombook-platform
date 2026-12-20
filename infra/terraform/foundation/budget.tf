# Guardrails against a forgotten server. Both e-mail var.alert_email.

resource "aws_budgets_budget" "monthly" {
  name         = "${var.project}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Credits would hide the real spending: with them counted, the budget would stay at zero.
  cost_types {
    include_credit = false
    include_refund = false
  }

  dynamic "notification" {
    for_each = [
      { type = "ACTUAL", percent = 40 },
      { type = "ACTUAL", percent = 100 },
      { type = "FORECASTED", percent = 100 },
    ]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value.percent
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value.type
      subscriber_email_addresses = [var.alert_email]
    }
  }
}

# Cost Anomaly Detection: an e-mail when a service suddenly costs more than usual.
# Many accounts already have an AWS services monitor, and an account can have only one; then
# scripts/tf.sh passes its ARN and only the subscription is created here.
resource "aws_ce_anomaly_monitor" "services" {
  count = var.existing_anomaly_monitor_arn == "" ? 1 : 0

  name              = "${var.project}-services"
  monitor_type      = "DIMENSIONAL"
  monitor_dimension = "SERVICE"
}

resource "aws_ce_anomaly_subscription" "email" {
  name             = "${var.project}-anomalies"
  frequency        = "DAILY"
  monitor_arn_list = [var.existing_anomaly_monitor_arn != "" ? var.existing_anomaly_monitor_arn : aws_ce_anomaly_monitor.services[0].arn]

  subscriber {
    type    = "EMAIL"
    address = var.alert_email
  }

  # An anomaly with an impact of 1 USD or more; at this project's size anything above that is news.
  threshold_expression {
    dimension {
      key           = "ANOMALY_TOTAL_IMPACT_ABSOLUTE"
      match_options = ["GREATER_THAN_OR_EQUAL"]
      values        = ["1"]
    }
  }
}
