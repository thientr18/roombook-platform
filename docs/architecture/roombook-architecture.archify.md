# How does RoomBook run on AWS? {#roombook-on-aws}

One EC2 server in Singapore runs staging and production behind Cloudflare. It is **rebuilt from code for every work session**, while its images, backups and alerts live outside it.

- A request reaches Caddy only through Cloudflare, and Caddy sends `/api/*` to the live colour of the api.
- A release is built, scanned and signed in GitHub, then deployed through Systems Manager, with no stored AWS key and no SSH.
- Backups go to S3 and telemetry goes to Grafana Cloud, so both survive the server.
- PostgreSQL refuses a double booking, whichever api replica sends it.

@answer scope="Target design. Terraform is built; the rest comes next."
@meta locale=en feedback_links=false

## Whole platform: how do a request, a release and a recovery move? {#whole-section}

@diagram architecture id=whole-platform source=roombook.architecture.json title="RoomBook on AWS: request path, releases and recovery"

@steps id=whole-steps
| whole-request | Cloudflare | Employees reach Cloudflare over HTTPS. The security group lets only Cloudflare's addresses reach Caddy on port 443. | whole-platform | cloudflare |
| whole-release | Release | A merge builds, scans and signs an image. GitHub then asks Systems Manager to run `deploy.sh` on the server. | whole-platform | release |
| whole-switch | Caddy | `deploy.sh` starts the idle colour, smoke-tests it and switches Caddy to it. | whole-platform | caddy |
| whole-recover | S3 backups | pgBackRest ships the WAL to S3 at most 5 minutes apart, and `make cloud-up` restores each database from it. | whole-platform | s3 |
| whole-watch | Grafana Cloud | Alloy ships metrics and logs to Grafana Cloud, which probes the site and alerts to Telegram. | whole-platform | grafana |

## App part: what serves a booking? {#app-section}

The same containers run on a laptop with `make up` and in each environment on AWS.

@diagram architecture id=app-part source=roombook-app.architecture.json title="RoomBook app: request path, bookings and notices"

@steps id=app-steps
| app-route | Caddy | Sends `/api/*` to the api and everything else to web. | app-part | caddy |
| app-book | PostgreSQL 18 | The `bookings_no_overlap` constraint refuses an overlapping booking, and the api answers 409. | app-part | postgres |
| app-limits | Failed logins | Counted in Redis, so the limit holds on every api replica. | app-part | limits |
| app-queue | Notification queue | The api queues a notice after the booking is saved. A Redis error is only logged. | app-part | queue |
| app-worker | worker | Sends each notice to Telegram, retries with backoff and keeps what still fails as a dead letter. | app-part | worker |

## DevOps part: how is it built, released and recovered? {#devops-section}

@diagram architecture id=devops-part source=roombook-devops.architecture.json title="RoomBook DevOps: build, release, watch and recover"

@steps id=devops-steps
| devops-plan | infra.yml | Comments the Terraform plan on each infrastructure pull request. Apply waits for your approval. | devops-part | infraflow |
| devops-build | Terraform | `make cloud-up` builds `platform/` for a work session, and `make cloud-down` destroys it. | devops-part | terraform |
| devops-release | release.yml | Builds, scans and signs the image, pushes it to GHCR and asks Systems Manager to run `deploy.sh`. | devops-part | release |
| devops-deploy | deploy.sh | Refuses an unsigned image, starts the idle colour and switches Caddy after the smoke test passes. | devops-part | deploy |
| devops-recover | S3 backups | Holds the WAL and the full backups. `cloud-up` restores from them and checks the row counts. | devops-part | s3 |
| devops-watch | Grafana Cloud | Probes `/api/readyz` through Cloudflare and alerts to Telegram, even when the server dies. | devops-part | grafana |

@callout level=note title="What is built today"
| Terraform for both stacks is built and tested. The server configuration, signed releases, backups and monitoring follow in the next steps of the project. |
