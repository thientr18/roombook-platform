# Architecture diagrams

Three diagrams of the same platform: the whole of it, then the app part and the DevOps part on their own.

| Diagram | What it answers |
| --- | --- |
| [The whole platform](#the-whole-platform) | How a request, a release and a recovery move through Cloudflare, GitHub and AWS |
| [The app part](#the-app-part) | What serves a booking: the request path, Redis, the worker and its notices |
| [The DevOps part](#the-devops-part) | How the platform is built, released, watched and recovered |

## The whole platform

![RoomBook on AWS: request path, releases and recovery](roombook-architecture.svg)

One EC2 server in Singapore runs staging and production behind Cloudflare. The diagram follows three paths:

- **A request**: employees reach Caddy through Cloudflare's proxy, and Caddy sends `/api/*` to the live colour of the api, which writes bookings to PostgreSQL.
- **A release**: a pull request is checked, the merge builds and signs an image, and GitHub asks Systems Manager to run `deploy.sh` on the server. No AWS key is stored anywhere, and nothing connects to the server over SSH.
- **Recovery**: backups go to S3 and telemetry goes to Grafana Cloud, so both survive the server, which is destroyed after every work session and rebuilt from code.

In the interactive version, click web, api or worker to open the app part, and Release, Terraform or deploy.sh to open the DevOps part.

## The app part

![RoomBook app: request path, bookings and notices](roombook-app.svg)

The same containers run on a laptop with `make up` and in each environment on AWS. The diagram follows:

- **A booking**: the React app calls Caddy, Caddy sends `/api/*` to the api, and the api inserts the booking into PostgreSQL. The `bookings_no_overlap` constraint refuses an overlapping booking, and the api answers 409.
- **Shared state in Redis**: the room list cache, the failed-login counters and the notification queue. Because they live in Redis and the JWT needs no session store, any api replica can answer any request.
- **Notices**: the worker takes one job at a time with BRPOP and sends it to Telegram, retries a failed send with backoff, and keeps what still fails in a dead-letter list. Every 60 seconds it also queues reminders, using `FOR UPDATE SKIP LOCKED` so two workers never send the same one.

## The DevOps part

![RoomBook DevOps: build, release, watch and recover](roombook-devops.svg)

- **Build**: `infra.yml` comments the Terraform plan on every infrastructure pull request and applies after your approval. `make cloud-up` and `make cloud-down` build and destroy `platform/` for each work session, and cloud-init runs Ansible on the new server.
- **Release**: `release.yml` builds, scans and signs an image, pushes it to GHCR, and asks Systems Manager to run `deploy.sh`. The script refuses an unsigned image, starts the idle colour, and switches Caddy only after its smoke test passes.
- **Watch and recover**: Grafana Alloy ships metrics and logs to Grafana Cloud, which probes the site through Cloudflare and alerts to Telegram. pgBackRest keeps the WAL in S3, and `cloud-up` restores each database from it.

The whole platform and the DevOps part show the target design. Terraform is built; the server configuration, signed releases, backups and monitoring follow in the next steps of the project. The app part shows the code as it is.

## Files

| File | What it is |
| --- | --- |
| [`roombook-architecture.svg`](roombook-architecture.svg), [`roombook-app.svg`](roombook-app.svg), [`roombook-devops.svg`](roombook-devops.svg) | The images above. They follow your light or dark theme |
| [`roombook-architecture.html`](roombook-architecture.html), [`roombook-app.html`](roombook-app.html), [`roombook-devops.html`](roombook-devops.html) | The interactive versions. Download all three into one folder and open `roombook-architecture.html` to move between the diagrams, read each component's details, search, trace the route between two components and export PNG or SVG |
| [`roombook.architecture.json`](roombook.architecture.json), [`roombook-app.architecture.json`](roombook-app.architecture.json), [`roombook-devops.architecture.json`](roombook-devops.architecture.json) | The sources. Change one, then render it again |

## Render them again

The diagrams are drawn with [archify](https://github.com/tt-a1i/archify). With the archify skill installed, from this folder:

```bash
render() {  # render <source.json> <diagram name>
  node <archify>/bin/archify.mjs finalize architecture "$1" "$2.html" --quality showcase
  rm -f "$2.svg"   # export-svg never overwrites a file
  node <archify>/bin/export-svg.mjs "$2.html" "$2.svg" auto
}
render roombook.architecture.json roombook-architecture
render roombook-app.architecture.json roombook-app
render roombook-devops.architecture.json roombook-devops
```

`<archify>` is the folder of the installed skill. `finalize` also checks the layout in a headless browser; its receipts stay out of Git. The app and DevOps parts place every box on a grid with `pos`, so a new box needs a free cell.
