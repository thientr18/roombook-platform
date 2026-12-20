terraform {
  # 1.11 or newer: the Parameter Store values are write-only (value_wo), so no secret ever
  # reaches the state file. CI and the Makefile use the version in .terraform-version.
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.30"
    }
  }

  # Partial configuration: scripts/tf.sh passes the bucket, which holds the account ID, so the
  # account ID never has to be written into the repository. The bucket itself is created by
  # scripts/bootstrap.sh and then adopted by state.tf.
  backend "s3" {
    key          = "foundation/terraform.tfstate"
    region       = "ap-southeast-1"
    encrypt      = true
    use_lockfile = true # S3 native locking: a .tflock object, no DynamoDB table
  }
}
