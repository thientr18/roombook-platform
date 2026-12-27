# Day 2: Terraform builds the AWS side

Goal: `make cloud-up` builds the two-zone environment from an empty account and restores the database from the last final snapshot, `make cloud-down` leaves nothing that bills by the hour, and every infrastructure pull request shows its plan.

## Measured

`make cloud-up` and `make cloud-down` print one row each.

| Date | Command | Terraform | Both environments answer | Total |
| --- | --- | --- | --- | --- |
| 2026-12-26 | cloud-up, after a run that broke off: the network, the load balancer, the database and the caches were there already | 254 s | 25 s | 279 s |
| 2026-12-26 | cloud-down: 74 resources and the final snapshot | 743 s | | 754 s |
| 2026-12-27 | cloud-up, from nothing | 1291 s | 11 s | 1302 s |

`make evidence` reads the rest from the running environment. On December 26, 2026:

| Check | Result |
| --- | --- |
| Direct connection to the load balancer | No answer: timeout after 10 s |
| Ports 22, 80 and 443 of both servers, from the internet | No answer on any of them |
| The domain through Cloudflare and the load balancer | HTTP/2 200, with HSTS and the Content-Security-Policy |
| The load balancer asks for Cloudflare's certificate | `verify`, with TLS 1.2 and 1.3 only |
| Two servers, two zones | `ap-southeast-1a` and `ap-southeast-1b`, both InService and Healthy |
| What listens on a server | Caddy on port 80, and on 8080 for the server itself; the name resolver, also for the server itself. No SSH |
| IMDSv2 only, hop limit 1 | `required` and 1, on both servers |
| The database is Multi-AZ and private | PostgreSQL 18.3 in `ap-southeast-1a`, its standby in `ap-southeast-1b`, not public |
| Production's Valkey can fail over | Failover and Multi-AZ on. Both groups have TLS, disk encryption and a password |
| The second cloud-up restored the first one's final snapshot | December 27, 2026: "Restored from snapshot roombook-final-18b79576", the one that `make cloud-down` had taken the day before |
| Your session in CloudTrail, and what was typed in it | `StartSession` by the IAM user at 01:04 on December 27, 2026, and the log of that shell in the audit bucket when it was closed at 01:07 |
| Nothing billable after cloud-down | `make cost-check`: no server, volume, public address, load balancer, database or cache in the region. What is left is the final snapshot |

## Checked before the push

| Check | Result |
| --- | --- |
| `terraform validate`, both stacks, Terraform 1.17.3, AWS provider 6.75.0, Cloudflare provider 5.30.0 | valid |
| `terraform fmt -check -recursive` | clean |
| `terraform test`, offline with mocked providers. platform/: the load balancer admits only Cloudflare and only RoomBook's host names; servers closed and hardened (port 80 from the load balancer only, IMDSv2 with hop limit 1, unlimited credits, encrypted gp3, two zones); database and Valkey private and redundant (Multi-AZ, failover, TLS, final snapshot, 7 days of point-in-time restore); restore from a snapshot; input validation; DNS to the load balancer; nightly stop. foundation/: CI trust policies pinned to this repository, no operator secret readable by the servers, the budget | 14 runs passed; mutations (hop limit 2, Multi-AZ off) fail the tests |
| tflint 0.66.0 with the AWS ruleset 0.50.0, `preset = "all"` | 0 issues |
| Trivy 0.77.0 config scan, every severity | 0 findings; 9 accepted with a reason written next to the code (`trivy:ignore`) |
| shellcheck 0.11.0 on `scripts/` | clean |
| `cloud-up`, `cloud-down`, `cost-check` and `session` against a stubbed AWS CLI | the newest available final snapshot is restored, older ones pruned to three, a stopped database started first, a group with no server in service stops the script |
| actionlint 1.7.12 on `infra.yml` | clean |

Not checked here: a real `plan` or `apply`, which need your AWS account and the Cloudflare token. The first `make bootstrap` is the first real test.

## Access review before Day 3

| Problem | How it showed | Fix |
| --- | --- | --- |
| Any pull request branch could read every app secret | `GetParametersByPath` on `/roombook` is checked against that path only, so the deny on `/roombook/<env>/*` did not apply | The plan roles may not call it at all, and the pull request role reads only the parameters named in its policy |
| The servers could read the Cloudflare edit token | `AmazonSSMManagedInstanceCore` allows `ssm:GetParameter` on `*` | An explicit deny on everything outside the servers' own folders |
| The plan of `foundation/` would have failed in CI after the first apply | Refreshing an `aws_ssm_parameter` reads its value, which the plan role is denied | Pull request plans run with `-refresh=false`; the plan on `main` has its own role and refreshes |
| The approved plan was not the one applied, the apply role could make itself admin, one deploy role served both environments, any Cloudflare account could reach the load balancer, shells were not logged | Review of the design | [ADR 5](../../adr/0005-edge.md), [ADR 13](../../adr/0013-ci-permissions.md), [ADR 14](../../adr/0014-audit-trail.md) |

Checked offline: `foundation/` applied to an emulated AWS (moto), 46 allow and deny cases of the real rendered policies evaluated with their boundary (`@cloud-copilot/iam-simulate`), the saved plan applied, a swapped one and a stale one refused, and a TLS server that trusts the generated CA accepting the generated certificate and refusing a client without one.

## Accepted findings

| Trivy check | Where | Why it is accepted |
| --- | --- | --- |
| AVD-AWS-0089 bucket access logging | state bucket | A log bucket for a one-person project costs more attention than it gives; CloudTrail records who changed the bucket |
| AVD-AWS-0132 customer managed KMS key | state bucket | SSE-S3; the state holds no secret values |
| AVD-AWS-0053 internet-facing load balancer | ALB | It is the way in; its security group admits only Cloudflare's addresses, and a host name other than RoomBook's gets a 404 |
| AVD-AWS-0178 VPC flow logs | VPC | The only ways in are 443 from Cloudflare to the load balancer and 80 from it to the servers, and Caddy logs every request; flow logs would add cost and little |
| AVD-AWS-0104 egress to 0.0.0.0/0 | servers' security group, ports 80 and 443 only | AWS, GitHub, Ubuntu and Telegram addresses change; pinning them needs a NAT gateway per zone or a proxy (about 86 USD a month) |
| AVD-AWS-0177 no deletion protection | RDS | `make cloud-down` deletes the database every session on purpose; the final snapshot protects the data |
| AVD-AWS-0176 no IAM database authentication | RDS | The app signs in with a password per environment; IAM tokens would need app code, which is frozen |
| AVD-AWS-0133 no Performance Insights | RDS | Slow statements are logged (`log_min_duration_statement` 300 ms), and the database is watched from Grafana Cloud |
| AVD-AWS-0015 customer managed KMS key, AVD-AWS-0162 CloudWatch Logs | CloudTrail | SSE-S3 like the bucket; nobody is paged on these events, they are read after the fact |
| AVD-AWS-0050 no snapshots | ElastiCache | Valkey holds a cache, login counters and a queue, none of which needs a backup ([architecture.md](../../architecture.md)) |

## Found while building it

| Problem | How it showed | Fix |
| --- | --- | --- |
| Terraform cannot use `aws login` credentials | Noted in the plan on Day 0 | Profile `roombook-tf` with `credential_process = aws configure export-credentials --profile roombook --format process` (`make aws-profile`) |
| A Parameter Store value set by hand would sit in the state file in plain text | `aws_ssm_parameter.value` is read back on every refresh | Write-only `value_wo`: Terraform creates the name with a placeholder and never reads the value |
| The state bucket must exist before the stack that manages it | `terraform init` needs the bucket | `scripts/bootstrap.sh` creates it with the AWS CLI, then an `import` block in `state.tf` adopts it |
| `ReadOnlyAccess` can read every SecureString | The plan role runs code from any pull request branch | Explicit deny on `/roombook/<env>/*` for `roombook-gha-plan`. It cannot read the database admin password either: `ReadOnlyAccess` has no `secretsmanager:GetSecretValue` |
| Only one AWS services anomaly monitor per account | Many accounts already have the default one | `scripts/tf.sh` looks it up and passes its ARN; Terraform creates one only when there is none |
| Git Bash rewrites `/roombook/...` into a Windows path | Known from Day 0 | `MSYS_NO_PATHCONV=1` in `scripts/lib.sh`; Terraform gets relative paths only |
| ElastiCache Serverless needs a cluster-mode client | Its documentation: cluster mode enabled only. The app's node-redis `createClient` is not a cluster client | Node-based replication groups with cluster mode disabled: two nodes for production, one for staging |
| A Valkey AUTH token would sit in the state file | `auth_token` is stored like any other attribute | An ephemeral `random_password` feeds the write-only `auth_token_wo` and the parameter's `value_wo` in the same apply. The token never reaches the state, a plan or the plan role |
| Default tags do not reach servers that the Auto Scaling group launches | AWS provider documentation | The launch template's `tag_specifications` merge `aws_default_tags` for the servers and their volumes |
| A restore can fail right after it succeeded | The provider sends `engine_version` to ModifyDBInstance after a restore, an "upgrade" to the version the instance already runs | No engine version on a restore, and `ignore_changes` on it: minor versions come from `auto_minor_version_upgrade` |
| A CI plan would replace the database | CI does not know which snapshot the last `cloud-up` restored | `ignore_changes = [snapshot_identifier]` |
| Mocked values fail the provider's own validation | `terraform test` errors on an ARN or a launch template ID | Mock defaults that look like real ARNs and IDs |
| A cloud-up that breaks off | The laptop fell asleep 13 minutes into the first one. Terraform stood still for 24 hours, then gave up on the database. RDS had run all that time, because its nightly stop was created after it | The stop exists before the database does. `make cloud-up` builds again what a broken-off run left unusable, and nothing runs while the last state is not saved ([#11](https://github.com/thientr18/roombook-platform/pull/11)) |
| Every plan on `main` had a change of the database's parameter group in it | PostgreSQL 15 and later have `rds.force_ssl` = 1 by default, and RDS does not store another apply method for a value that stays the same | `apply_method = "pending-reboot"`, which is what RDS keeps |
| The nightly stop missed a session that began after it | The second one was built at 00:05 on December 27, 2026, an hour after the stop at 23:00. Nobody used it after 01:10, and it ran until the morning: about 2 USD | A second stop at 03:00 |

## Screenshots to add

- [ ] A pull request with the two plan comments (foundation and platform)
- [ ] The `infra` environment waiting for your approval
- [ ] `make cloud-up` and `make cost-check` output
- [ ] The Auto Scaling group: two servers in two zones, no key pair, IMDSv2 required, the four tags
- [ ] RDS: Multi-AZ with its secondary zone, and the final snapshot after `make cloud-down`
- [ ] The Session Manager session in CloudTrail
