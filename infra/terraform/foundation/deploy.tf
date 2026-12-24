# The one command that a deploy may run on the servers, as an SSM document per environment. The
# environment is part of the document, not a parameter: a role that may send the staging document
# cannot reach production with it.
#
# release.yml sends it with --output-s3-bucket-name <audit bucket> --output-s3-key-prefix
# run-command, because Run Command itself keeps only the first 24,000 characters of the output.

resource "aws_ssm_document" "deploy" {
  for_each = var.environments

  name            = "${var.project}-deploy-${each.key}"
  document_type   = "Command"
  document_format = "JSON"
  target_type     = "/AWS::EC2::Instance"

  content = jsonencode({
    schemaVersion = "2.2"
    description   = "RoomBook: deploy a release to ${each.key}"
    parameters = {
      Tag = {
        type        = "String"
        description = "Image tag of the release: sha- and the full commit ID"
        # The value lands in a root shell. This pattern leaves no room for anything but a tag.
        allowedPattern = "^sha-[0-9a-f]{40}$"
      }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "deploy"
      inputs = {
        timeoutSeconds = "900"
        runCommand     = ["exec /opt/roombook/deploy.sh ${each.key} '{{ Tag }}'"]
      }
    }]
  })
}
