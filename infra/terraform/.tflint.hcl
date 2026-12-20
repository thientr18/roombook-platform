# tflint for both stacks: run from infra/terraform with --recursive (make tf-lint, infra.yml).
config {
  call_module_type = "none"
}

plugin "terraform" {
  enabled = true
  preset  = "all"
}

plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}

# These are root stacks split into files by topic (network.tf, server.tf, ...), not reusable
# modules, so there is no main.tf.
rule "terraform_standard_module_structure" {
  enabled = false
}
