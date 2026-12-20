provider "aws" {
  region = var.region

  # Every resource gets the same four tags, for Cost Explorer and for scripts/cost-check.sh.
  default_tags {
    tags = {
      Project     = var.project
      Environment = "shared"
      Owner       = var.owner
      ManagedBy   = "terraform/foundation"
    }
  }
}

# Reads CLOUDFLARE_API_TOKEN from the environment; scripts/tf.sh loads it from Parameter Store.
provider "cloudflare" {}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  param_arn  = "arn:${local.partition}:ssm:${var.region}:${local.account_id}:parameter/${var.project}"
}
