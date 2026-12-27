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

Optional: Docker, so that `make release` can run its smoke test; `tflint` and `trivy` for `make tf-check` (CI runs them anyway).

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
   - Environments `staging` and `production`, both limited to `main`, `production` with you as required reviewer. Each deploy role trusts only its own environment, and only `release.yml` on `main`.
   - Rules, Rulesets, New ruleset, **Import a ruleset**: [`.github/rulesets/main.json`](../.github/rulesets/main.json). From then on `main` changes only through a pull request with green checks. Production depends on it: the servers run whatever `release.yml` on `main` has signed.

7. **The first release.** `release.yml` has built and signed one after the last merge that changed the app (Actions, `release`). Choose it as what the servers start with; from now on every merge does this for staging:

   ```bash
   make release env=staging      # the newest release of main
   make release env=production   # the one that staging has
   ```

   The servers pull without a password, so both packages must be public. If one is not: your GitHub profile, Packages, the package, Package settings, Change visibility.

## Every session

```bash
aws login --profile roombook
make cloud-up       # about 22 minutes, most of it RDS and ElastiCache; the database comes from the last final snapshot
make session        # a shell on a server through Session Manager: no SSH, no open port
make cloud-down     # final snapshot, destroy, then cost-check must say "Nothing billable by the hour is left"
```

Terraform runs on your laptop, so keep it plugged in and awake until these commands end. If one breaks off all the same, run it again.

Both print a timing row for [docs/evidence/day-2/README.md](evidence/day-2/README.md). `make cloud-down` keeps the three newest final snapshots and deletes older ones.

Before it destroys anything, `make cloud-down` counts the rows of every table and saves the numbers next to the name of the final snapshot. `make cloud-up` counts again after the restore and fails if a row is missing.

`make cloud-up` ends when both environments answer through Cloudflare. A new server configures itself: cloud-init gets [`ansible/`](../ansible/) from GitHub at the commit that Terraform names, the playbook installs Docker, Caddy and the scripts, and the scripts start the release of each environment. Only then does it ask the Auto Scaling group for traffic. A server that replaces a broken one goes the same way, in about 4 minutes and without anybody.

Working past 23:00: at that hour, and at 03:00 for a session that began later, the nightly stop takes the group to zero servers and stops the database, in case `make cloud-down` was forgotten. Run `make cloud-up` again; it starts the database and Terraform brings the servers back. A forgotten session still bills the load balancer and Valkey, about 2.4 USD a day, and RDS starts itself again after 7 days.

## Releases

A merge to `main` that changes the app, `deploy/` or the workflow itself is a release. [`release.yml`](../.github/workflows/release.yml) does the rest:

1. **Image.** Builds both images, stops if one has a HIGH or CRITICAL vulnerability that can be fixed, pushes them as `sha-<commit>` and signs them, together with the list of what is inside.
2. **Staging**, at once. The release starts beside the live one on both servers and is tested there: does it get ready, does the page find its script, does a wrong login get its 401 from the database and the cache? Then the servers switch, one after the other, and the smoke test books a room at the public address and cancels it.
3. **Production**, when you say so: look at staging, open the run, **Review deployments**, **Approve**. The same images, the same steps.

If anything fails, visitors stay on, or go back to, the release before, and the run turns red. Its page says what happened, how long it took and how many requests of a few test visitors failed meanwhile. Why it works this way: [ADR 4](adr/0004-releases.md) and, for the signatures, [ADR 9](adr/0009-supply-chain.md).

The same script by hand, for a rollback above all:

```bash
make release env=production tag=sha-<commit>   # that one; an older one is a rollback
make release env=staging                       # the newest release of main
make release env=production                    # the one that staging runs
```

- While nothing is running, a release is only saved for the next `make cloud-up`, and the workflow stops after staging. Bring it to production after that with `make release env=production`, or re-run all jobs of the last `release` run: it finds the images, checks staging and asks you.
- After `make param-set` has changed a secret, release the same tag again: the containers get their secrets when they are created.
- A migration runs while the old release still serves, so it may only add.

Who built an image and what is inside, from any computer with [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) 3:

```bash
image=ghcr.io/thientr18/roombook-backend:sha-<commit>
workflow=https://github.com/thientr18/roombook-platform/.github/workflows/release.yml@refs/heads/main
github=https://token.actions.githubusercontent.com
cosign verify "$image" --certificate-identity "$workflow" --certificate-oidc-issuer "$github"
cosign verify-attestation "$image" --type cyclonedx --certificate-identity "$workflow" --certificate-oidc-issuer "$github" |
  jq '.payload | @base64d | fromjson.predicate' > sbom.json   # trivy sbom sbom.json: is it still fine today?
```

## When something fails

The [runbooks](runbooks/README.md) say what to do. The drills rehearse it while k6 uses RoomBook, and count what people noticed:

```bash
make drill what=database   # RDS fails over to the other zone; seen from staging, felt by both
make drill what=cache      # production's Valkey fails over to its replica
make drill what=mistake    # 20 bookings deleted in staging, and brought back by a point-in-time restore
```

The first two need Docker. A drill books a room of its own and deletes it afterwards. Every booking is a message to the environment's Telegram chat, if it has one: about 15 a minute.

## Proving it is closed

```bash
make evidence
```

It changes nothing and takes about two minutes. It tries to get in without Cloudflare: the load balancer and both servers have to time out. It lists what listens on the servers, in which zones the servers, the database and Valkey run, who opened a shell (CloudTrail), and the logs of what was typed in it (the audit bucket, once that shell is closed). Results: [day 2](evidence/day-2/README.md) and [day 3](evidence/day-3/README.md).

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
| `make cloud-up` or `make cloud-down` broke off: the laptop fell asleep, or `Your session has expired` | AWS went on building, but Terraform did not see the end of it | `aws login --profile roombook`, then the same command again. `make cloud-up` builds again what was left half done. If the state was not saved, it says so and how to put it back; if it is locked, see the last row |
| `/roombook/...` turns into `C:/Program Files/Git/roombook/...` | Git Bash path conversion | The scripts set `MSYS_NO_PATHCONV=1` and `make param-set` undoes the conversion; in your own commands, prefix it: `MSYS_NO_PATHCONV=1 aws ssm get-parameter --name /roombook/...` |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` in a GitHub job | The role's trust policy does not match the token's `sub`, which holds the owner and repository IDs | Compare `github_repository` and `github_ids` in `foundation/terraform.tfvars` with `gh api repos/<owner>/<name> --jq '.owner.id, .id'`, then `make foundation-apply` |
| `Limit exceeded` on `aws_ce_anomaly_monitor` | The account already has an AWS services monitor | `scripts/tf.sh` looks for it and reuses it; if it still fails, run `aws ce get-anomaly-monitors --region us-east-1` and tell me what it shows |
| `terraform apply` waits on `aws_db_instance.main` or `aws_elasticache_replication_group.cache` for 15 minutes or more | Multi-AZ builds two copies in two zones, and a restore copies the snapshot first | Normal; wait |
| `This AWS account currently does not support creating load balancers` | AWS holds this back in some new accounts | [Support Center](https://console.aws.amazon.com/support/home), Create case, *Account and billing*: free, but it can take days |
| `terraform apply` gives up on `aws_autoscaling_group.servers` after 15 minutes | The servers' first boot failed, so they never asked for traffic; or no server could launch | `aws autoscaling describe-scaling-activities --auto-scaling-group-name roombook --max-items 5`. If it says `more vCPU capacity than your current vCPU limit`: `make account-check`. A server that failed stays for 15 minutes: `make session`, then `sudo tail -n 50 /var/log/cloud-init-output.log` and `journalctl -u roombook`. After that, `aws ec2 get-console-output --instance-id <id> --latest --output text` |
| A release stops with `not ready on every server` | It does not start, or fails its test | The lines above it are the reason, from each server. Nothing has changed for visitors |
| A release stops with `is not in GitHub's registry` | The run of `release.yml` for that commit failed or is not finished, or the package is private | Open the run; for the package: step 7 |
| A release stops with `is not signed`, or a server says `has no signature of release.yml on main` | It is from before December 25, 2026, when `release.yml` began to sign, or its run stopped before the last step | Release a newer one, or re-run that run |
| `make cloud-up` stops with `the servers would refuse the release` | The same, for a release that was saved | `make release env=staging`, then `make release env=production` |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity`, after a workflow file got a new name | The roles that can change something trust one workflow file, as it is on `main` (`job_workflow_ref`) | The new name in `foundation/github-oidc.tf`, then `make foundation-apply` |
| The production job says `Nobody was asked` | The environment has no required reviewer, so GitHub started the job by itself | Step 6, then re-run all jobs |
| The smoke test gets a 403 from the public address, but your browser does not | Cloudflare's Bot Fight Mode challenges GitHub's runners | Cloudflare dashboard, Security Settings, Bot traffic: turn Bot fight mode off |
| Cloudflare shows 520 or 525 on both names | The TLS handshake with the load balancer failed: Cloudflare's client certificate does not match the trust store, or it has expired | `make cloud-down`, `make origin-cert`, `make cloud-up` |
| `make cloud-up` stops with `Cloudflare has no client certificate yet` | `make bootstrap` ran before this step existed | `make origin-cert` |
| Cloudflare shows 502 or 503 on both names | No healthy server behind the ALB | `aws elbv2 describe-target-health --target-group-arn "$(aws elbv2 describe-target-groups --names roombook-servers --query 'TargetGroups[0].TargetGroupArn' --output text)"` says why each target is unhealthy |
| `make cloud-up` ends with `the database is not what the last cloud-down left` | The restored snapshot has fewer or more old rows than were counted | [Restore from a snapshot](runbooks/snapshot-restore.md). The environment is up; nobody should book before this is clear |
| `make cost-check` fails after `cloud-down` | Something outside Terraform, or a destroy that stopped halfway | It prints the resource; run `make cloud-down` again, or delete it by hand if it is not RoomBook's |
| `Error acquiring the state lock` | Another run has held the lock for five minutes, or one stopped while it held it | Look for it: a run of `infra`, another terminal. Only if there is none: `scripts/tf.sh <stack> force-unlock <ID>` |
