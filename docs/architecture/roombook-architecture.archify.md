# How does RoomBook run on AWS, and why this way? {#roombook-on-aws}

RoomBook serves one 250-person office during working hours. It runs on **one small EC2 server that can be destroyed and rebuilt from code at any time**, and the design rests on four requirements.

- Cost follows use: the platform stack is built on demand and stopped at night, so an idle server costs nothing.
- Losing the server loses nothing: data, images, secrets and alerts all live outside it.
- No long-lived credentials: CI and engineers get short-lived AWS roles, and nobody reaches the server over SSH.
- Releases never take production down: only a scanned and signed image is deployed, to the idle colour first.

@answer scope="Target design. Terraform for both stacks is built and tested; the server configuration, releases, backups and monitoring are in progress."
@meta locale=en feedback_links=false

## Which requirements drive the design? {#requirements}

| Requirement | Design decision | How we check it |
| --- | --- | --- |
| Cost follows use | One `t3a.medium` runs staging and production. `make cloud-up` builds `platform/` on demand and `make cloud-down` destroys it. A 23:00 stop, a 5 USD budget and an anomaly monitor catch a forgotten server | `cost-check` fails if anything billable is left after `cloud-down` |
| Losing the server loses no data | PostgreSQL ships its WAL to S3 at most 5 minutes apart. Images stay in GHCR, secrets and the desired release in Parameter Store, telemetry in Grafana Cloud | `cloud-up` refuses to deploy if the restored row counts differ from the last `cloud-down` |
| No long-lived credentials | GitHub assumes OIDC roles pinned to this repository. Engineers use `aws login` with MFA and Session Manager. The security group admits only 443, only from Cloudflare | GitHub holds no AWS secret, and the server has no SSH port |
| Releases never take production down | CI tests and scans every change. `release.yml` signs the image, and `deploy.sh` refuses an unsigned one. Caddy switches only after the idle colour passes its smoke test | Staging gets each release first, and production waits for an engineer's approval |
| An outage is noticed even if the server is gone | Grafana Cloud probes the site through Cloudflare from outside and alerts to Telegram | A stopped api raises a Telegram alert |

## Whole platform: where is each requirement met? {#whole-section}

@diagram architecture id=whole-platform source=roombook.architecture.json title="RoomBook on AWS: request path, releases and recovery"

@steps id=whole-steps
| whole-cost | Terraform | Cost. `make cloud-up` builds the network, the server and its DNS records from code, and `make cloud-down` destroys them. | whole-platform | terraform |
| whole-data | S3 backups | Data. pgBackRest ships the WAL to S3, and each `cloud-up` restores the database from it. | whole-platform | s3 |
| whole-access | Systems Manager | Access. GitHub assumes a deploy role and asks Systems Manager to run `deploy.sh`. No AWS key is stored and no SSH port is open. | whole-platform | ssm |
| whole-edge | Cloudflare | Access. Only Cloudflare's addresses reach the server, on 443, and Cloudflare checks the origin certificate. | whole-platform | cloudflare |
| whole-release | Caddy | Releases. `deploy.sh` starts the idle colour, tests it and switches Caddy to it. The live colour keeps serving until then. | whole-platform | caddy |
| whole-watch | Grafana Cloud | Monitoring. It probes the site from outside and alerts to Telegram, so a dead server still raises an alert. | whole-platform | grafana |

## DevOps part: how are those requirements built? {#devops-section}

@diagram architecture id=devops-part source=roombook-devops.architecture.json title="RoomBook DevOps: build, release, watch and recover"

@steps id=devops-steps
| devops-plan | infra.yml | Cost. Every infrastructure change is planned on its pull request and applied only after an engineer approves it. | devops-part | infraflow |
| devops-build | Terraform | Cost. `foundation/` (state, roles, budget) is kept, while `platform/` is built on demand and destroyed after use. | devops-part | terraform |
| devops-config | cloud-init + Ansible | Data. A new server configures itself with `ansible-pull`, so nothing is set up by hand. | devops-part | ansible |
| devops-params | Parameter Store | Data. It keeps the secrets and the desired image digest, so a rebuilt server runs the same release. | devops-part | params |
| devops-release | release.yml | Releases. It builds the image with an SBOM, signs it with cosign and pushes it to GHCR. | devops-part | release |
| devops-deploy | deploy.sh | Releases. It refuses an unsigned image, migrates, starts the idle colour and switches Caddy after the smoke test. | devops-part | deploy |
| devops-recover | S3 backups | Data. `cloud-up` restores from the WAL and the full backups and checks the row counts. | devops-part | s3 |
| devops-watch | Grafana Cloud | Monitoring. It probes `/api/readyz` through Cloudflare and alerts to Telegram, even when the server is gone. | devops-part | grafana |

## App part: what does the platform rely on in the app? {#app-section}

The application code is frozen at `app-v1.1.0`. The platform relies on the properties below, and the same containers run locally with `make up`.

@diagram architecture id=app-part source=roombook-app.architecture.json title="RoomBook app: request path, bookings and notices"

@steps id=app-steps
| app-route | Caddy | One entry point. It sends `/api/*` to the api and the rest to web, so switching colours is one change in one place. | app-part | caddy |
| app-stateless | api | Stateless. Logins are JWTs and shared state is in Redis, so two replicas per colour and a colour switch lose no session. | app-part | api |
| app-migrate | migrate | A one-off job before the switch. Both colours share one database, so a migration must keep the old colour working. | app-part | migrate |
| app-data | PostgreSQL 18 | The only data that must be backed up. Redis holds data the app can lose: a cache, login counters and pending notices. | app-part | postgres |
| app-worker | worker | Notices run apart from the api, so a Telegram outage never blocks a booking. | app-part | worker |

## How do we know the requirements hold? {#checks-section}

Run these checks after a platform change and before a release to production.

- [ ] After `make cloud-down`, `cost-check` reports nothing billable left.
- [ ] After `make cloud-up`, the restored row counts match what `cloud-down` recorded.
- [ ] During a release, a load test sees no failed request while Caddy switches colour.
- [ ] `deploy.sh` refuses an image without a valid cosign signature.
- [ ] Stopping the api raises a Telegram alert from the Grafana Cloud probe.
- [ ] GitHub holds no AWS secret, and the security group admits only 443 from Cloudflare.

@callout level=note title="What is built today"
| Terraform for both stacks is built and tested. The server configuration, signed releases, backups and monitoring are in progress. |
