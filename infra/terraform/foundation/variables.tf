variable "project" {
  description = "Prefix of every name, and the value of the Project tag."
  type        = string
  default     = "roombook"
}

variable "region" {
  description = "AWS region of everything except the budget (Budgets and Cost Explorer are global)."
  type        = string
  default     = "ap-southeast-1"
}

variable "owner" {
  description = "Value of the Owner tag."
  type        = string
}

variable "github_repository" {
  description = "owner/name of the repository whose workflows may assume the CI roles."
  type        = string
}

variable "github_ids" {
  description = "Numeric IDs in the OIDC subject: gh api repos/<owner>/<name> --jq '.owner.id, .id'."
  type = object({
    owner      = string
    repository = string
  })
}

variable "domain" {
  description = "Cloudflare zone that serves RoomBook."
  type        = string
}

variable "environments" {
  description = "App environments that run on the servers. Each gets its own Parameter Store folder."
  type        = set(string)
  default     = ["staging", "production"]
}

variable "alert_email" {
  description = "Where budget and cost anomaly e-mails go. scripts/tf.sh reads it from /roombook/operator/alert-email. Sensitive: plans are posted on a public pull request."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be an e-mail address."
  }
}

variable "monthly_budget_usd" {
  description = "Monthly AWS budget. E-mails at 40% and 100% of actual cost and 100% of forecast. 15 USD is about 55 hours of the two-zone environment."
  type        = number
  default     = 15
}

variable "existing_anomaly_monitor_arn" {
  description = "An AWS services anomaly monitor that already exists in the account (AWS creates one for many new accounts). Empty: Terraform creates one. scripts/tf.sh fills it in."
  type        = string
  default     = ""
}

variable "session_preferences_exist" {
  description = "Session Manager preferences were already saved in this account and region, so Terraform adopts them. scripts/tf.sh fills it in."
  type        = bool
  default     = false
}
