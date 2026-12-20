# Day 2: Terraform builds the AWS side

Goal: `make cloud-up` builds the environment from an empty account, `make cloud-down` leaves nothing that bills by the hour, and every infrastructure pull request shows its plan.

## Measured

`make cloud-up` and `make cloud-down` print one row each; paste them here.

| Date | Command | Terraform | Boot to Systems Manager | Total |
| --- | --- | --- | --- | --- |
| _fill in_ | cloud-up | | | |
| _fill in_ | cloud-down | | | |

| Check | Command | Result |
| --- | --- | --- |
| Direct connection to the server's address | `curl -m 10 -k https://<public_ip>` | _fill in (expected: timeout)_ |
| Ports from outside | `nmap -Pn -p 22,80,443 <public_ip>` | _fill in (expected: all filtered)_ |
| The domain answers through Cloudflare | `curl -sI https://rooms-staging.tran-thien.id.vn` | _fill in (expected: Cloudflare 521 until Day 3)_ |
| Nothing listens for SSH on the server | `sudo ss -ltnp` in `make session` | _fill in_ |
| IMDSv2 only | `aws ec2 describe-instances --query 'Reservations[].Instances[].MetadataOptions'` | _fill in_ |
| Nothing billable after cloud-down | `make cost-check` | _fill in_ |
| Your session in CloudTrail | `aws cloudtrail lookup-events ... StartSession` | _fill in_ |

## Checked before the push

| Check | Result |
| --- | --- |
| `terraform validate`, both stacks, Terraform 1.17.3, AWS provider 6.75.0, Cloudflare provider 5.30.0 | valid |
| `terraform fmt -check -recursive` | clean |
| `terraform test`, offline with mocked providers: closed security group, IMDSv2, encrypted gp3, proxied DNS, nightly stop, CI trust policies pinned to this repository, no operator secret readable by the server | 9 runs passed; a mutation (IMDSv2 optional) fails the test |
| tflint 0.66.0 with the AWS ruleset 0.50.0, `preset = "all"` | 0 issues |
| Trivy 0.77.0 config scan | 0 findings; 5 accepted with a reason written next to the code (`trivy:ignore`) |
| shellcheck 0.11.0 on `scripts/` | clean |
| actionlint 1.7.12 on `infra.yml` | clean |

Not checked here: a real `plan` or `apply`, which need your AWS account and the Cloudflare token. The first `make bootstrap` is the first real test.

## Accepted findings

| Trivy check | Where | Why it is accepted |
| --- | --- | --- |
| AVD-AWS-0089 bucket access logging | state and backup buckets | A log bucket for a one-person project costs more attention than it gives; CloudTrail records who changed the buckets |
| AVD-AWS-0132 customer managed KMS key | state and backup buckets | SSE-S3, plus pgBackRest's own encryption for backups (Day 5); the state holds no secret values |
| AVD-AWS-0178 VPC flow logs | VPC | The only way in is 443 from Cloudflare and Caddy logs every request; flow logs would cost more than the server |
| AVD-AWS-0104 egress to 0.0.0.0/0 | security group, ports 80 and 443 only | AWS, GitHub, Ubuntu and Telegram addresses change; pinning them needs a NAT or proxy (about 45 USD a month) |

## Found while building it

| Problem | How it showed | Fix |
| --- | --- | --- |
| Terraform cannot use `aws login` credentials | Noted in the plan on Day 0 | Profile `roombook-tf` with `credential_process = aws configure export-credentials --profile roombook --format process` (`make aws-profile`) |
| A Parameter Store value set by hand would sit in the state file in plain text | `aws_ssm_parameter.value` is read back on every refresh | Write-only `value_wo`: Terraform creates the name with a placeholder and never reads the value |
| The state bucket must exist before the stack that manages it | `terraform init` needs the bucket | `scripts/bootstrap.sh` creates it with the AWS CLI, then an `import` block in `state.tf` adopts it |
| `ReadOnlyAccess` can read every SecureString | The plan role runs code from any pull request branch | Explicit deny on `/roombook/<env>/*`, `/roombook/shared/*` and the backup objects for `roombook-gha-plan` |
| Only one AWS services anomaly monitor per account | Many accounts already have the default one | `scripts/tf.sh` looks it up and passes its ARN; Terraform creates one only when there is none |
| Git Bash rewrites `/roombook/...` into a Windows path | Known from Day 0 | `MSYS_NO_PATHCONV=1` in `scripts/lib.sh`; Terraform gets relative paths only |

## Screenshots to add

- [ ] A pull request with the two plan comments (foundation and platform)
- [ ] The `infra` environment waiting for your approval
- [ ] `make cloud-up` and `make cost-check` output
- [ ] The EC2 console: no key pair, IMDSv2 required, the four tags
- [ ] The Session Manager session in CloudTrail
