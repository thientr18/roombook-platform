# RoomBook on AWS

One x86 EC2 server in Singapore (`ap-southeast-1`) runs staging and production behind Cloudflare. Terraform builds it, and it exists only while you work: `make cloud-up` builds it from code, `make cloud-down` destroys it and proves nothing billable is left. A session costs about 0.055 USD an hour; parked, the account costs about 0.05 USD a month.

![RoomBook on AWS: request path, releases and recovery](architecture/roombook-architecture.svg)

The interactive version and the diagram's source are in [architecture/](architecture/).

## Two Terraform stacks

| Stack | Lifetime | What is in it |
| --- | --- | --- |
| [`infra/terraform/foundation/`](../infra/terraform/foundation/) | Kept between sessions. Applied once from your laptop (`make bootstrap`), then by `infra.yml` after a merge | State bucket, GitHub OIDC provider and the roles `roombook-gha-plan`, `roombook-gha-apply`, `roombook-gha-deploy`, the server's IAM role and instance profile, the backup bucket, the Parameter Store names, Cloudflare zone TLS settings, the 5 USD budget and the cost anomaly alert |
| [`infra/terraform/platform/`](../infra/terraform/platform/) | Built by `make cloud-up`, destroyed by `make cloud-down` | VPC with two public subnets and an internet gateway, security group (443 from Cloudflare only), the `t3a.medium` server (Ubuntu 24.04 amd64, IMDSv2 only, encrypted 30 GB gp3, no SSH), the proxied DNS records `rooms` and `rooms-staging`, the 23:00 nightly stop |

Why the server's IAM role is in `foundation/` and not next to the server: a bucket or key policy that names a role stores the role's unique ID. A role re-created every session would get a new ID and silently stop matching.

The state of both stacks lives in `s3://roombook-tfstate-<account ID>/`, versioned and encrypted, locked with S3's native lock file (`use_lockfile`, no DynamoDB table). Secrets never reach the state: Parameter Store values are write-only (`value_wo`).

## Before you start

On the Windows laptop, in Git Bash:

| Tool | Check | Install |
| --- | --- | --- |
| AWS CLI 2.32 or newer, signed in with `aws login` | `aws sts get-caller-identity` shows your IAM user, not root | Day 0 |
| Session Manager plugin for the AWS CLI | `session-manager-plugin --version` | `winget install Amazon.SessionManagerPlugin` |
| Terraform, the version in [`.terraform-version`](../.terraform-version) | `terraform version` | `winget install Hashicorp.Terraform` |
| GNU make | `make --version` | `winget install ezwinports.make` |

Optional, for `make tf-check` (CI runs them anyway): `tflint`, `trivy`.

## First time only

1. **Terraform profile.** Terraform cannot read `aws login` credentials yet, so it uses a second profile whose `credential_process` asks the AWS CLI for your current login:

   ```bash
   aws login --profile roombook
   make aws-profile        # creates roombook-tf and prints your identity through it
   ```

2. **Cloudflare API token.** In the Cloudflare dashboard, My Profile, API Tokens, Create Token, Custom token: permissions *Zone, Zone, Read*, *Zone, Zone Settings, Edit*, *Zone, DNS, Edit*; zone resources: *Include, Specific zone, tran-thien.id.vn*. Copy the token once and store it in Parameter Store, where both your laptop and CI read it. The value is typed hidden and never lands in a file:

   ```bash
   make param-set name=/roombook/operator/cloudflare-api-token
   make param-set name=/roombook/operator/alert-email      # where budget and anomaly e-mails go
   ```

3. **State bucket and foundation.** Creates the bucket, then shows the plan of `foundation/` and asks for `yes`:

   ```bash
   make bootstrap
   ```

   Confirm the budget subscription e-mail AWS sends you.

4. **App secrets.** Random passwords and JWT secrets for both environments; the Telegram values are typed by you (optional until Day 6):

   ```bash
   make params-generate
   make param-set name=/roombook/staging/telegram-bot-token   # optional
   make params                                                # what is still unset
   ```

   The Cloudflare origin certificate and key (`/roombook/shared/origin-*`) are Day 3.

5. **GitHub.** In the repository settings:
   - Secrets and variables, Actions, **Variables**: `AWS_ACCOUNT_ID` = your 12-digit account ID. Until it exists, `infra.yml` runs only the checks that need no AWS.
   - Environments, **New environment** `infra`, Deployment protection rules: **Required reviewers** = you; deployment branches: `main` only. Required reviewers on a private repository need GitHub Pro; without it, the apply runs right after the merge.

## Every session

```bash
aws login --profile roombook
make cloud-up       # about 2 to 4 minutes today; Day 3 to 5 add configuration, restore and deploy
make session        # a shell on the server through Session Manager: no SSH, no open port
make cloud-down     # destroy, then cost-check must say "Nothing billable is left"
```

Both print a timing row for [docs/evidence/day-2/README.md](evidence/day-2/README.md).

## Proving it is closed

```bash
ip=$(scripts/tf.sh platform output -raw public_ip)
curl -m 10 -k "https://$ip"                       # times out: only Cloudflare may connect
nmap -Pn -p 22,80,443 "$ip"                        # all filtered (nmap.org, or skip)
curl -sI https://rooms-staging.tran-thien.id.vn    # answered by Cloudflare (521 until Caddy runs on Day 3)
aws cloudtrail lookup-events --max-results 5 \
  --lookup-attributes AttributeKey=EventName,AttributeValue=StartSession   # your session, with your IAM user
```

## Changing the infrastructure

Like any other change: a branch, a pull request, `infra.yml` posts the plan of both stacks as a comment, you read it, merge, and approve the `infra` environment run. That run applies `foundation/`, and `platform/` only if it is up at that moment; otherwise the next `make cloud-up` builds it from `main`.

Before you push, `make tf-check` runs `fmt`, `validate` and the offline `terraform test` of both stacks, plus `tflint` and Trivy when they are installed.

## Troubleshooting

| What you see | Why | Fix |
| --- | --- | --- |
| `AWS profile roombook-tf is missing` | `make aws-profile` not run on this laptop | Run it |
| `ExpiredToken` or `aws login` prompts in Terraform | The login session ended (12 hours at most) | `aws login --profile roombook`, run the command again |
| `/roombook/...` turns into `C:/Program Files/Git/roombook/...` | Git Bash path conversion | The scripts set `MSYS_NO_PATHCONV=1`; in your own commands, prefix it: `MSYS_NO_PATHCONV=1 aws ssm get-parameter --name /roombook/...` |
| `Limit exceeded` on `aws_ce_anomaly_monitor` | The account already has an AWS services monitor | `scripts/tf.sh` looks for it and reuses it; if it still fails, run `aws ce get-anomaly-monitors --region us-east-1` and tell me what it shows |
| `make cloud-up` waits for Systems Manager for 10 minutes | The SSM agent did not start, or the instance has no route out | `aws ec2 get-console-output --instance-id <id> --latest` |
| `make cost-check` fails after `cloud-down` | Something outside Terraform, or a destroy that stopped halfway | It prints the resource; run `make cloud-down` again, or delete it by hand if it is not RoomBook's |
| `Error acquiring the state lock` | A run stopped while it held the lock | Make sure no other run is active, then `scripts/tf.sh <stack> force-unlock <ID>` |
