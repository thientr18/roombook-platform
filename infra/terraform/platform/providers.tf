provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = var.project
      Environment = "shared" # one server runs staging and production
      Owner       = var.owner
      ManagedBy   = "terraform/platform"
    }
  }
}

provider "cloudflare" {}
