# Safety net: stop the server every night in case make cloud-down was forgotten. A stopped
# instance pays only for its disk (about 0.10 USD a day instead of 1.35 USD).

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

data "aws_caller_identity" "current" {}

resource "aws_iam_role" "nightly_stop" {
  name               = "${var.project}-nightly-stop"
  description        = "EventBridge Scheduler: stop the RoomBook server at night"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

data "aws_iam_policy_document" "nightly_stop" {
  statement {
    actions   = ["ec2:StopInstances"]
    resources = [aws_instance.server.arn]
  }
}

resource "aws_iam_role_policy" "nightly_stop" {
  name   = "stop-roombook-server"
  role   = aws_iam_role.nightly_stop.id
  policy = data.aws_iam_policy_document.nightly_stop.json
}

resource "aws_scheduler_schedule" "nightly_stop" {
  name        = "${var.project}-nightly-stop"
  description = "Stop the RoomBook server if it is still running"

  schedule_expression          = var.nightly_stop.cron
  schedule_expression_timezone = var.nightly_stop.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    # Universal target: EventBridge Scheduler calls the EC2 API itself, no Lambda needed.
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:stopInstances"
    role_arn = aws_iam_role.nightly_stop.arn
    input    = jsonencode({ InstanceIds = [aws_instance.server.id] })

    retry_policy {
      maximum_retry_attempts = 3
    }
  }
}
