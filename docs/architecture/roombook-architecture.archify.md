# How does RoomBook run like production on a server that lives for one work session? {#roombook-on-aws}

A CV project cannot pay for a server around the clock, so the RoomBook server exists only while I work. Every other decision follows from that. The server is **built from code, keeps nothing that must survive it, needs no stored key, and takes a release without downtime**.

- Cost: Terraform builds the whole platform for a session and destroys it afterwards, at about 0.055 USD an hour.
- Survival: data, images, secrets and alerts live outside the server, so destroying it loses nothing.
- Access: GitHub and I reach AWS with short-lived roles, and nobody reaches the server over SSH.
- Releases: only a scanned and signed image is deployed, to the idle colour first, and Caddy switches after a smoke test.

@answer scope="Target design of a one-week DevOps project. Terraform is built and tested; the rest is built next."
@meta locale=en feedback_links=false

## Which problems drive the design? {#root-issues}

| Root issue | Design decision | Proof for the CV |
| --- | --- | --- |
| A server around the clock costs money for nothing | `make cloud-up` builds `platform/` from Terraform, `make cloud-down` destroys it. A 23:00 stop, a 5 USD budget and an anomaly alert catch a forgotten session | The `cloud-down` check that nothing billable is left, and the real cost of a session |
| A destroyed server takes its data with it | PostgreSQL ships its WAL to S3 at most 5 minutes apart. Images stay in GHCR, secrets and the desired release in Parameter Store, telemetry in Grafana Cloud | A `cloud-up` that restores the database and matches the row counts |
| A stored key or an open SSH port is a way in | GitHub assumes OIDC roles that last one job. Systems Manager runs `deploy.sh`, and the security group opens only 443, only to Cloudflare | No AWS key in GitHub, no port 22, and each role's policy limited to what its job does |
| A release can break the live site or ship an unknown image | CI tests and scans, `release.yml` signs the image, and `deploy.sh` refuses an unsigned one. The idle colour is tested before Caddy switches to it | A deploy with no failed request under load, and a refused unsigned image |

## Whole platform: where is each problem solved? {#whole-section}

@diagram architecture id=whole-platform source=roombook.architecture.json title="RoomBook on AWS: request path, releases and recovery"

@steps id=whole-steps
| whole-cost | Terraform | Cost. `make cloud-up` builds the network, the server and its DNS records from code, and `make cloud-down` destroys them. | whole-platform | terraform |
| whole-survive | S3 backups | Survival. pgBackRest ships the WAL to S3, and each `cloud-up` restores the database from it. | whole-platform | s3 |
| whole-access | Systems Manager | Access. GitHub assumes a deploy role and asks Systems Manager to run `deploy.sh`. No AWS key is stored and no SSH port is open. | whole-platform | ssm |
| whole-edge | Cloudflare | Access. Only Cloudflare's addresses reach the server, on 443, with a TLS certificate checked at both ends. | whole-platform | cloudflare |
| whole-release | Caddy | Releases. `deploy.sh` starts the idle colour, tests it and switches Caddy to it. The live colour keeps serving until then. | whole-platform | caddy |
| whole-watch | Grafana Cloud | Survival. It probes the site from outside and alerts to Telegram, so a dead server still raises an alert. | whole-platform | grafana |

## DevOps part: how are those answers built? {#devops-section}

@diagram architecture id=devops-part source=roombook-devops.architecture.json title="RoomBook DevOps: build, release, watch and recover"

@steps id=devops-steps
| devops-plan | infra.yml | Cost. Every infrastructure change is planned on its pull request and applied only after my approval. | devops-part | infraflow |
| devops-build | Terraform | Cost. `foundation/` (state, roles, budget) is kept, while `platform/` is built and destroyed every session. | devops-part | terraform |
| devops-config | cloud-init + Ansible | Survival. A new server configures itself with `ansible-pull`, so nothing is set up by hand. | devops-part | ansible |
| devops-params | Parameter Store | Survival. It keeps the secrets and the desired image digest, so a rebuilt server runs the same release. | devops-part | params |
| devops-release | release.yml | Releases. It builds the image with an SBOM, signs it with cosign and pushes it to GHCR. | devops-part | release |
| devops-deploy | deploy.sh | Releases. It refuses an unsigned image, migrates, starts the idle colour and switches Caddy after the smoke test. | devops-part | deploy |
| devops-recover | S3 backups | Survival. `cloud-up` restores from the WAL and the full backups and checks the row counts. | devops-part | s3 |
| devops-watch | Grafana Cloud | Survival. It probes `/api/readyz` through Cloudflare and alerts to Telegram, even when the server is gone. | devops-part | grafana |

## App part: what does the platform need from the app? {#app-section}

The app is frozen. These are the properties the platform relies on, and the same containers run on a laptop with `make up`.

@diagram architecture id=app-part source=roombook-app.architecture.json title="RoomBook app: request path, bookings and notices"

@steps id=app-steps
| app-route | Caddy | One entry point. It sends `/api/*` to the api and the rest to web, so switching colours is one change in one place. | app-part | caddy |
| app-stateless | api | Stateless. Logins are JWTs and shared state is in Redis, so two replicas per colour and a colour switch lose no session. | app-part | api |
| app-migrate | migrate | A one-off job before the switch. Both colours share one database, so a migration must keep the old colour working. | app-part | migrate |
| app-data | PostgreSQL 18 | The only data that must be backed up. Redis holds data the app can lose: a cache, login counters and pending notices. | app-part | postgres |
| app-worker | worker | Notices run apart from the api, so a Telegram outage never blocks a booking. | app-part | worker |

## What evidence goes on the CV? {#evidence-section}

Record each of these on demo day, and put only measured numbers on the CV.

- [ ] `make cloud-down` reports nothing billable left, and Cost Explorer shows what one session cost.
- [ ] A `cloud-up` restores the database from S3 and the row counts match the last backup.
- [ ] A release passes Trivy and cosign, and k6 shows no failed request while Caddy switches colour.
- [ ] `deploy.sh` refuses an image without a valid signature.
- [ ] Stopping the api fires a Telegram alert from the Grafana Cloud probe, and you note how long it took.
- [ ] GitHub holds no AWS key, and the security group has no port 22.

@callout level=note title="What is built today"
| Terraform for both stacks is built and tested. The server configuration, signed releases, backups and monitoring follow in the next steps of the project. |
