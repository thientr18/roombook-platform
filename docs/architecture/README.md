# Architecture diagrams

One page, [`roombook-architecture.html`](roombook-architecture.html), explains how RoomBook runs on AWS and why. RoomBook serves one office during working hours, so it runs on one small EC2 server that can be destroyed and rebuilt from code at any time. The page starts from the requirements that follow from that, shows where each one is met in three diagrams, and ends with the checks that prove they hold. The images below are the same three diagrams for reading on GitHub.

| Section | What it answers |
| --- | --- |
| Which requirements drive the design? | Cost that follows use, no data lost with the server, no long-lived credentials, releases without downtime and outages noticed from outside: the decision behind each and how it is checked |
| [The whole platform](#the-whole-platform) | Where each requirement is met across Cloudflare, GitHub and AWS |
| [The DevOps part](#the-devops-part) | How the requirements are built: infrastructure, releases, backups and monitoring |
| [The app part](#the-app-part) | What the platform relies on in the frozen app |
| How do we know the requirements hold? | The checks to run after a platform change and before a release to production |

Each box shows the real logo of the product it stands for.

## The whole platform

![RoomBook on AWS: request path, releases and recovery](roombook-architecture.svg)

One EC2 server in Singapore runs staging and production behind Cloudflare. The diagram follows three paths:

- **A request**: employees reach Caddy through Cloudflare's proxy, and Caddy sends `/api/*` to the live colour of the api, which writes bookings to PostgreSQL.
- **A release**: a pull request is checked, the merge builds and signs an image, and GitHub asks Systems Manager to run `deploy.sh` on the server. No AWS key is stored anywhere, and nothing connects to the server over SSH.
- **Recovery**: backups go to S3 and telemetry goes to Grafana Cloud, so both survive the server, which is destroyed when not in use and rebuilt from code.

## The DevOps part

![RoomBook DevOps: build, release, watch and recover](roombook-devops.svg)

- **Build**: `infra.yml` comments the Terraform plan on every infrastructure pull request and applies after an engineer approves it. `make cloud-up` and `make cloud-down` build and destroy `platform/` on demand, and cloud-init runs Ansible on the new server.
- **Release**: `release.yml` builds, scans and signs an image, pushes it to GHCR, and asks Systems Manager to run `deploy.sh`. The script refuses an unsigned image, starts the idle colour, and switches Caddy only after its smoke test passes.
- **Watch and recover**: Grafana Alloy ships metrics and logs to Grafana Cloud, which probes the site through Cloudflare and alerts to Telegram. pgBackRest keeps the WAL in S3, and `cloud-up` restores each database from it.

The whole platform and the DevOps part show the target design. Terraform is built; the server configuration, signed releases, backups and monitoring follow in the next steps of the project. The app part shows the code as it is.

## The app part

![RoomBook app: request path, bookings and notices](roombook-app.svg)

The same containers run on a laptop with `make up` and in each environment on AWS. The diagram follows:

- **A booking**: the React app calls Caddy, Caddy sends `/api/*` to the api, and the api inserts the booking into PostgreSQL. The `bookings_no_overlap` constraint refuses an overlapping booking, and the api answers 409.
- **Shared state in Redis**: the room list cache, the failed-login counters and the notification queue. Because they live in Redis and the JWT needs no session store, any api replica can answer any request.
- **Notices**: the worker takes one job at a time with BRPOP and sends it to Telegram, retries a failed send with backoff, and keeps what still fails in a dead-letter list. Every 60 seconds it also queues reminders, using `FOR UPDATE SKIP LOCKED` so two workers never send the same one.

## Files

| File | What it is |
| --- | --- |
| [`roombook-architecture.html`](roombook-architecture.html) | The page: the requirements, the three diagrams and the checks. Download it and open it in a browser: step through each path, open a diagram full screen, read each component's details, search, trace the route between two components and export PNG or SVG |
| [`roombook-architecture.svg`](roombook-architecture.svg), [`roombook-app.svg`](roombook-app.svg), [`roombook-devops.svg`](roombook-devops.svg) | The images above. They follow your light or dark theme |
| [`roombook-architecture.archify.md`](roombook-architecture.archify.md) | The page source: the answer, the requirements, the sections with their steps and the checks |
| [`roombook.architecture.json`](roombook.architecture.json), [`roombook-app.architecture.json`](roombook-app.architecture.json), [`roombook-devops.architecture.json`](roombook-devops.architecture.json) | The diagram sources the page and the images are drawn from |
| [`archify-logo-icons.patch`](archify-logo-icons.patch) | A small change to archify that draws each product's logo where the box's type icon would be. Stock archify shows the logo only as a small corner badge |

## Render them again

The page and the images are drawn with [archify](https://github.com/tt-a1i/archify). With the archify skill installed, from this folder:

```bash
A=<archify>/bin   # <archify> is the folder of the installed skill

# Once: draw the logos as the box icons (made against archify 3.4, commit fdca69d)
patch -d <archify> -p2 < archify-logo-icons.patch

# The page
node $A/archify.mjs finalize explainer roombook-architecture.archify.md roombook-architecture.html --quality showcase

# The images for GitHub, rendered in a scratch folder so the page is not replaced
tmp=$(mktemp -d)
for pair in roombook:roombook-architecture roombook-app:roombook-app roombook-devops:roombook-devops; do
  src=${pair%%:*}; name=${pair#*:}
  node $A/archify.mjs finalize architecture "$src.architecture.json" "$tmp/$name.html" --quality showcase
  node $A/export-svg.mjs "$tmp/$name.html" "$tmp/$name.svg" auto
  cp "$tmp/$name.svg" .
done
```

`finalize` checks each diagram and its layout; its receipts stay out of Git. Logos that archify does not bundle (AWS, Caddy, Nginx, Bash) are fetched from the projects' own GitHub repositories, pinned to a commit and checked against a SHA-256 digest, so rendering needs internet access. Every box has a fixed place set with `pos`, so a new box needs a free spot. On a narrow screen the page says a diagram is too wide to read in place; open the interactive view to see it at full size.
