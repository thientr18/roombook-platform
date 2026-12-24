# RoomBook on AWS

Two x86 EC2 servers, one in each of two availability zones in Singapore (`ap-southeast-1`), run staging and production behind an Application Load Balancer and Cloudflare. PostgreSQL runs on RDS Multi-AZ and Valkey on ElastiCache. Terraform builds all of it, and it exists only while you work: `make cloud-up` builds it from code and restores the database from the last session's final snapshot, `make cloud-down` destroys it and proves nothing billable by the hour is left. A session costs about 0.27 USD an hour; parked, the account costs a few cents a month.

![RoomBook on AWS: request path, releases and recovery](architecture/roombook-architecture.svg)

The interactive version and the diagram's source are in [architecture/](architecture/). What each part survives, and the priced alternatives: [scaling.md](scaling.md). Why it is built this way: [adr/](adr/README.md).

## Two Terraform stacks

| Stack | Lifetime | What is in it |
| --- | --- | --- |
| [`infra/terraform/foundation/`](../infra/terraform/foundation/) | Kept between sessions. Applied once from your laptop (`make bootstrap`), then by `infra.yml` after a merge | State bucket, GitHub OIDC provider and the roles `roombook-gha-plan`, `-plan-main`, `-apply`, `-deploy-staging` and `-deploy-production`, the permissions boundary they all carry, the servers' IAM role and instance profile, the deploy document of each environment, the audit bucket with CloudTrail and the Session Manager logs, the Parameter Store names of the app secrets, Cloudflare zone TLS settings, the 15 USD budget and the cost anomaly alert |
| [`infra/terraform/platform/`](../infra/terraform/platform/) | Built by `make cloud-up`, destroyed by `make cloud-down` | VPC with a public and a private subnet in each of two zones. The ALB with a public ACM certificate for both names, 443 from Cloudflare's addresses only, and only with this zone's client certificate. An Auto Scaling group of two `t3a.medium` servers (Ubuntu 24.04 amd64, IMDSv2 only with a hop limit of 1, encrypted 30 GB gp3, no SSH, port 80 from the ALB only). RDS PostgreSQL 18 Multi-AZ and ElastiCache Valkey in the private subnets. The proxied DNS records `rooms` and `rooms-staging`, and the 23:00 nightly stop |

Why the servers' IAM role is in `foundation/`: it already exists when the first server of a session launches. IAM is eventually consistent, and an instance profile created seconds before a launch can make it fail.

The state of both stacks lives in `s3://roombook-tfstate-<account ID>/`, versioned and encrypted, locked with S3's native lock file (`use_lockfile`, no DynamoDB table). Secrets never reach the state: the Parameter Store values are write-only (`value_wo`), the Valkey tokens are generated during the apply and written write-only, and RDS keeps its admin password in Secrets Manager.

## Before you start

On the laptop, in Ubuntu (on Windows: in WSL):

| Tool | Check | Install |
| --- | --- | --- |
| AWS CLI 2.32 or newer, signed in with `aws login` | `aws sts get-caller-identity` shows your IAM user, not root | Day 0 |
| Session Manager plugin for the AWS CLI | `session-manager-plugin --version` | `curl -O https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb && sudo dpkg -i session-manager-plugin.deb` |
| Terraform, the version in [`.terraform-version`](../.terraform-version) | `terraform version` | [HashiCorp's apt repository](https://developer.hashicorp.com/terraform/install) |
| GNU make and jq | `make --version`, `jq --version` | `sudo apt install make jq` |

The scripts also run in Git Bash on Windows.

Optional, for `make tf-check` (CI runs them anyway): `tflint`, `trivy`.

## First time only

1. **Terraform profile.** Terraform cannot read `aws login` credentials yet, so it uses a second profile whose `credential_process` asks the AWS CLI for your current login:

   ```bash
   aws login --profile roombook
   make aws-profile        # creates roombook-tf and prints your identity through it
   ```

2. **What AWS holds back in a new account.** Look now, because AWS can take days to change it:

   ```bash
   make account-check
   ```

   Two servers use 4 vCPUs, and a third one runs while one is replaced. A new account may have 5, so this asks AWS for 8. It also creates a load balancer and deletes it at once (about 0.04 USD): some new accounts may not have one until AWS Support allows it, and AWS says so only when you try.

3. **Two Cloudflare API tokens.** In the Cloudflare dashboard, My Profile, API Tokens, Create Token, Custom token. Zone resources for both: *Include, Specific zone, tran-thien.id.vn*.

   | Token | Permissions | Who uses it |
   | --- | --- | --- |
   | `cloudflare-api-token` | *Zone, Zone, Read*; *Zone, Zone Settings, Edit*; *Zone, DNS, Edit*; *Zone, SSL and Certificates, Edit* | Your laptop and the approved apply |
   | `cloudflare-read-token` | *Zone, Zone, Read*; *Zone, Zone Settings, Read*; *Zone, DNS, Read* | Every plan in CI, pull requests included |

   Copy each token once and store it in Parameter Store. The value is typed hidden and never lands in a file:

   ```bash
   make param-set name=/roombook/operator/cloudflare-api-token
   make param-set name=/roombook/operator/cloudflare-read-token
   make param-set name=/roombook/operator/alert-email      # where budget and anomaly e-mails go
   ```

4. **State bucket and foundation.** Creates the bucket, gives Cloudflare its client certificate (`make origin-cert`), then shows the plan of `foundation/` and asks for `yes`:

   ```bash
   make bootstrap
   ```

   Confirm the budget subscription e-mail AWS sends you.

5. **App secrets.** Random database passwords, admin passwords and JWT secrets for both environments; the Telegram values are typed by you (optional until Day 6):

   ```bash
   make params-generate
   make param-set name=/roombook/staging/telegram-bot-token   # optional
   make params                                                # what is still unset
   ```

   The TLS certificate needs nothing from you: every session, `platform/` requests a public ACM certificate for both names and proves the domain through Cloudflare DNS records. Nobody handles its private key, and it needs no renewing. Cloudflare's client certificate is the exception: it lasts two years, and `make cloud-up` warns 30 days before it ends.

6. **GitHub.** In the repository settings:
   - Secrets and variables, Actions, **Variables**: `AWS_ACCOUNT_ID` = your 12-digit account ID. Until it exists, `infra.yml` runs only the checks that need no AWS.
   - Environments, **New environment** `infra`, Deployment protection rules: **Required reviewers** = you; deployment branches: `main` only. On GitHub Free, Pro and Team, required reviewers exist only for public repositories: while this one is private, nothing stops the apply after a merge. So make it public (Settings, General, Danger Zone) before you set `AWS_ACCOUNT_ID`.
   - Environments `staging` and `production`, both limited to `main`, `production` with you as required reviewer. Each deploy role trusts only its own environment.

7. **The first release.** `release.yml` builds the images after a merge to `main` that changes the app or `deploy/`. GitHub makes a new package private, and the servers pull without a password, so its first run fails at the last step. Make both packages public once: your GitHub profile, Packages, `roombook-backend`, Package settings, Change visibility; the same for `roombook-web`; then re-run the failed job. Now choose what the servers start with:

   ```bash
   make release env=staging      # the newest release of main
   make release env=production   # the one that staging has
   ```

## Every session

```bash
aws login --profile roombook
make cloud-up       # about 30 minutes, most of it RDS and ElastiCache; the database comes from the last final snapshot
make session        # a shell on a server through Session Manager: no SSH, no open port
make cloud-down     # final snapshot, destroy, then cost-check must say "Nothing billable by the hour is left"
```

Both print a timing row for [docs/evidence/day-2/README.md](evidence/day-2/README.md). `make cloud-down` keeps the three newest final snapshots and deletes older ones.

`make cloud-up` ends when both environments answer through Cloudflare. A new server configures itself: cloud-init gets [`ansible/`](../ansible/) from GitHub at the commit that Terraform names, the playbook installs Docker, Caddy and the scripts, and the scripts start the release of each environment. Only then does it ask the Auto Scaling group for traffic. A server that replaces a broken one goes the same way, in about 4 minutes and without anybody.

Working past 23:00: the nightly stop takes the group to zero servers and stops the database, in case `make cloud-down` was forgotten. Run `make cloud-up` again; it starts the database and Terraform brings the servers back. A forgotten session still bills the load balancer and Valkey, about 2.4 USD a day, and RDS starts itself again after 7 days.

## Releases

```bash
make release env=staging                       # the newest release of main
make release env=production                    # the one that staging runs
make release env=production tag=sha-<commit>   # that one; an older one is a rollback
```

The release starts beside the live one on both servers and is tested there: does it get ready, does the page find its script, does a wrong login get its 401 from the database and the cache? Then the servers switch, one after the other, and the public address has to answer with it. If anything fails, visitors stay on, or go back to, the release before. Why it works this way: [ADR 4](adr/0004-releases.md).

- While nothing is running, `make release` only saves the choice for the next `make cloud-up`.
- After `make param-set` has changed a secret, release the same tag again: the containers get their secrets when they are created.
- A migration runs while the old release still serves, so it may only add.

## Proving it is closed

```bash
lb=$(scripts/tf.sh platform output -raw load_balancer)
curl -m 10 "https://$lb"                           # times out: only Cloudflare's addresses may connect
ip=$(aws ec2 describe-instances --output text --query 'Reservations[0].Instances[0].PublicIpAddress' \
  --filters Name=tag:aws:autoscaling:groupName,Values=roombook Name=instance-state-name,Values=running)
nmap -Pn -p 22,80,443 "$ip"                        # a server: all filtered (nmap.org, or skip)
curl -sI https://rooms-staging.tran-thien.id.vn    # answered through Cloudflare, the ALB and Caddy
aws cloudtrail lookup-events --max-results 5 \
  --lookup-attributes AttributeKey=EventName,AttributeValue=StartSession   # your session, with your IAM user
aws s3 ls "s3://$(scripts/tf.sh foundation output -raw audit_bucket)/session-manager/"   # what was typed in it, once it has ended
```

## Changing the infrastructure

Like any other change:

1. A branch and a pull request. `infra.yml` posts the plan of both stacks as a comment. This plan compares the code with the Terraform state, not with AWS, because a branch nobody has reviewed may not read the secrets a full refresh reads.
2. Merge. `infra.yml` plans again on `main`, this time against AWS, and puts the plan in the run's summary. `platform/` is planned only if it is up; otherwise the next `make cloud-up` builds it from `main`.
3. Read that plan and approve the `infra` environment. The run applies exactly the plan you read. If something changed in between, Terraform refuses it as stale: re-run all jobs.

CI cannot change its own guards: the GitHub roles, the permissions boundary, the audit bucket and the trail. When a plan touches one, the run says so and applies nothing; pull `main` and run `make foundation-apply` on your laptop.

A commit in `ansible/` changes the launch template, as a new instance type does, and the Auto Scaling group replaces the servers one at a time: a new one is in service before an old one leaves, and if it does not come up, the group goes back. This takes about 10 minutes and starts with the apply:

```bash
aws autoscaling describe-instance-refreshes --auto-scaling-group-name roombook --max-records 1
```

Before you push, `make tf-check` runs `fmt`, `validate` and the offline `terraform test` of both stacks, plus `tflint` and Trivy when they are installed.

## Troubleshooting

| What you see | Why | Fix |
| --- | --- | --- |
| `AWS profile roombook-tf is missing` | `make aws-profile` not run on this laptop | Run it |
| `ExpiredToken` or `aws login` prompts in Terraform | The login session ended (12 hours at most) | `aws login --profile roombook`, run the command again |
| `/roombook/...` turns into `C:/Program Files/Git/roombook/...` | Git Bash path conversion | The scripts set `MSYS_NO_PATHCONV=1`; in your own commands, prefix it: `MSYS_NO_PATHCONV=1 aws ssm get-parameter --name /roombook/...` |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` in a GitHub job | The role's trust policy does not match the token's `sub`, which holds the owner and repository IDs | Compare `github_repository` and `github_ids` in `foundation/terraform.tfvars` with `gh api repos/<owner>/<name> --jq '.owner.id, .id'`, then `make foundation-apply` |
| `Limit exceeded` on `aws_ce_anomaly_monitor` | The account already has an AWS services monitor | `scripts/tf.sh` looks for it and reuses it; if it still fails, run `aws ce get-anomaly-monitors --region us-east-1` and tell me what it shows |
| `terraform apply` waits on `aws_db_instance.main` or `aws_elasticache_replication_group.cache` for 15 minutes or more | Multi-AZ builds two copies in two zones, and a restore copies the snapshot first | Normal; wait |
| `This AWS account currently does not support creating load balancers` | AWS holds this back in some new accounts | [Support Center](https://console.aws.amazon.com/support/home), Create case, *Account and billing*: free, but it can take days |
| `terraform apply` gives up on `aws_autoscaling_group.servers` after 15 minutes | The servers' first boot failed, so they never asked for traffic; or no server could launch | `aws autoscaling describe-scaling-activities --auto-scaling-group-name roombook --max-items 5`. If it says `more vCPU capacity than your current vCPU limit`: `make account-check`. A server that failed stays for 15 minutes: `make session`, then `sudo tail -n 50 /var/log/cloud-init-output.log` and `journalctl -u roombook`. After that, `aws ec2 get-console-output --instance-id <id> --latest --output text` |
| `make release` stops with `not ready on every server` | The release does not start, or fails its test | The lines above it are the reason, from each server. Nothing has changed for visitors |
| `make release` says the package is private | GitHub creates packages private | First time only, step 7 |
| Cloudflare shows 520 or 525 on both names | The TLS handshake with the load balancer failed: Cloudflare's client certificate does not match the trust store, or it has expired | `make cloud-down`, `make origin-cert`, `make cloud-up` |
| `make cloud-up` stops with `Cloudflare has no client certificate yet` | `make bootstrap` ran before this step existed | `make origin-cert` |
| Cloudflare shows 502 or 503 on both names | No healthy server behind the ALB | `aws elbv2 describe-target-health --target-group-arn "$(aws elbv2 describe-target-groups --names roombook-servers --query 'TargetGroups[0].TargetGroupArn' --output text)"` says why each target is unhealthy |
| `make cost-check` fails after `cloud-down` | Something outside Terraform, or a destroy that stopped halfway | It prints the resource; run `make cloud-down` again, or delete it by hand if it is not RoomBook's |
| `Error acquiring the state lock` | A run stopped while it held the lock | Make sure no other run is active, then `scripts/tf.sh <stack> force-unlock <ID>` |
