# Safety net in case make cloud-down was forgotten: at 23:00 the servers go to zero (servers.tf)
# and EventBridge Scheduler stops the database, and once more at 03:00, for a session that began
# after 23:00. The load balancer and Valkey cannot be stopped and keep billing about 0.10 USD an
# hour until make cloud-down; the budget alert catches that. RDS starts a stopped instance by
# itself after 7 days.
#
# The database is named here, not referenced, so that its stop exists before it does. A cloud-up
# that breaks off while RDS builds, because the laptop falls asleep, is a forgotten session too.

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "nightly_stop" {
  name               = "${var.project}-nightly-stop"
  description        = "EventBridge Scheduler: stop the RoomBook database at night"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json

  # Created in foundation/. Without it, the apply role in CI may not create this role.
  permissions_boundary = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/${var.project}-boundary"
}

data "aws_iam_policy_document" "nightly_stop" {
  statement {
    actions   = ["rds:StopDBInstance"]
    resources = ["arn:aws:rds:${var.region}:${data.aws_caller_identity.current.account_id}:db:${var.project}"]
  }
}

resource "aws_iam_role_policy" "nightly_stop" {
  name   = "stop-roombook-database"
  role   = aws_iam_role.nightly_stop.id
  policy = data.aws_iam_policy_document.nightly_stop.json
}

resource "aws_scheduler_schedule" "nightly_stop" {
  name        = "${var.project}-nightly-stop"
  description = "Stop the RoomBook database if it is still running"

  schedule_expression          = "cron(0 ${join(",", var.nightly_stop.hours)} * * ? *)"
  schedule_expression_timezone = var.nightly_stop.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    # Universal target: EventBridge Scheduler calls the RDS API itself, no Lambda needed.
    arn      = "arn:aws:scheduler:::aws-sdk:rds:stopDBInstance"
    role_arn = aws_iam_role.nightly_stop.arn
    input    = jsonencode({ DbInstanceIdentifier = var.project })

    retry_policy {
      maximum_retry_attempts = 3
    }
  }
}
