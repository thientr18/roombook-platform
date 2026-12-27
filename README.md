# RoomBook

Meeting-room booking for a 250-person office: see which rooms are free, book one in ten seconds, and never find someone else in "your" room again.

This repository started as the application **as the development team handed it over**: it built, its tests passed and it ran on a laptop, with no Dockerfile, Compose file, CI/CD pipeline or server. The platform that runs it in production is built in this repository. The application code is frozen at the tag `app-v1.1.0`; [CHANGELOG.md](CHANGELOG.md) lists what changed in it before the freeze.

```
browser ──HTTPS──▶ reverse proxy ──▶ /        static files (frontend/dist)
                                 └─▶ /api/*   api :3000 ──▶ PostgreSQL  (all business data)
                                                  │     └─▶ Redis       (cache, login limit, queue)
                                                  ▼
                                   Redis queue ──▶ worker :9091 ──▶ Telegram or webhook
                                                     │
                                                     └─ every minute: reminders for meetings starting soon
```

## What is in the box

| Folder | What it is | Language and tools |
| --- | --- | --- |
| [`frontend/`](frontend/) | Single-page web app that works in desktop, tablet and phone browsers: day schedule of all rooms, booking form, "my bookings", room admin | React 19, TypeScript, Vite. Fonts are bundled, no CDN. Builds to static files in `frontend/dist/` |
| [`backend/`](backend/) | Three programs from one code base: **api** (REST API), **worker** (notifications and reminders), **migrate** (database schema) | Node.js 22+ (26 recommended), TypeScript, Express 5 |
| [`backend/migrations/`](backend/migrations/) | Database schema as numbered SQL files | PostgreSQL 16+ |
| [`deploy/`](deploy/) | What a release is besides its images: the servers' Compose file, the settings of staging and production, and the script that switches from one release to the next | Docker Compose, Bash |
| [`ansible/`](ansible/) | What a server is besides its releases: Docker, Caddy and the start at boot, and the test that builds one without AWS | Ansible, Caddy |
| [`infra/terraform/`](infra/terraform/) | The AWS side: `foundation/` (kept) and `platform/` (built and destroyed every session) | Terraform, AWS and Cloudflare providers |
| [`scripts/`](scripts/) | `make cloud-up`, `cloud-down`, `release`, `drill`, `restore-point`, `rotate`, `cost-check`, Parameter Store helpers | Bash, AWS CLI |
| [`docs/`](docs/) | How it works and how to run it | |

## Features

- Log in with a work e-mail (self-registration limited to the company domain), roles **employee** and **admin**
- Day schedule of every room on one screen, filter by number of people
- Book a room on a 15-minute grid, 15 minutes to 4 hours, up to 60 days ahead, no more people than seats
- **No double booking, ever**: enforced by a PostgreSQL exclusion constraint, so even two API replicas receiving two requests in the same millisecond cannot both win
- Cancel your own bookings (admins can cancel any)
- Notification when a booking is created or cancelled, and a reminder 15 minutes before it starts (Telegram, webhook, or log only)
- Admin: add rooms, change seats, close and reopen rooms

## Run it on your laptop with Docker

You need Docker (Docker Desktop on Windows and macOS) and `make` (Windows: `winget install ezwinports.make`, then reopen Git Bash).

```bash
git clone https://github.com/thientr18/roombook-platform.git && cd roombook-platform
make up        # builds both images, starts the stack, waits until every service is healthy
make smoke     # checks it from outside, like every release: the page, the api, log in, book a room
```

Open http://localhost:8080 and log in as `an.nguyen@roombook.local` / `Demo12345!`. `make` alone lists every command: `make logs`, `make test` (all tests in containers, no Node.js needed), `make down`, `make clean`.

```
localhost:8080 ─▶ edge (Caddy) ──/api/*──▶ api ──▶ postgres, redis      migrate and seed run once
                               └──/*─────▶ web (Nginx, static files)    worker ──▶ redis queue
```

| Image | Built from | Runs as | Size (uncompressed) |
| --- | --- | --- | --- |
| `roombook-backend` | [`backend/Dockerfile`](backend/Dockerfile): one image for api, worker, migrate and seed | uid 1000, Node.js as PID 1 | about 300 MB |
| `roombook-web` | [`frontend/Dockerfile`](frontend/Dockerfile): static files in unprivileged Nginx | uid 101 | about 90 MB |

Every pull request runs [`ci.yml`](.github/workflows/ci.yml): lint, unit and integration tests, both images built for linux/amd64 (the server's CPU) and scanned by Trivy, `make up` on a clean runner, and a plain Ubuntu that turns itself into a server and takes good and broken releases while requests keep coming. After the merge, [`release.yml`](.github/workflows/release.yml) builds the images of the release, scans and signs them, brings them to staging and, once you have approved it, to production. The servers start nothing that it has not signed.

## Run it on your laptop without Docker

You need Node.js 22.12 or newer, PostgreSQL, and Valkey (or Redis). The fastest way to get the last two is Docker:

```bash
docker run -d --name rb-postgres -e POSTGRES_USER=roombook -e POSTGRES_PASSWORD=roombook -p 5432:5432 postgres:18-alpine
docker run -d --name rb-valkey -p 6379:6379 valkey/valkey:9.2-alpine

cd backend
cp .env.example .env
npm ci
npm run migrate:dev          # create the tables
npm run seed:dev -- --demo   # admin, 6 rooms, 2 demo users, a few bookings tomorrow
npm run dev                  # API on http://localhost:3000   (leave it running)
npm run dev:worker           # in a second terminal: the worker

cd ../frontend
npm ci
npm run dev                  # web app on http://localhost:5173 (forwards /api to :3000)
```

Log in as `an.nguyen@roombook.local` / `Demo12345!` (employee) or with `ADMIN_EMAIL` / `ADMIN_PASSWORD` from `backend/.env` (admin). Details and troubleshooting: [docs/local-development.md](docs/local-development.md).

## Tests and checks

| Where | Command | Needs |
| --- | --- | --- |
| backend | `npm run lint`, `npm run typecheck` | nothing |
| backend | `npm test` (unit tests) | nothing |
| backend | `npm run test:integration` | a throwaway PostgreSQL and Redis: `TEST_DATABASE_URL`, `TEST_REDIS_URL` |
| frontend | `npm run lint`, `npm run typecheck`, `npm test` | nothing |
| frontend | `npm run build` | nothing; output in `frontend/dist/` |

## Documentation

| Document | Read it to |
| --- | --- |
| [docs/architecture.md](docs/architecture.md) | Understand the parts, how a request flows, the data model and what is stateful |
| [docs/architecture/](docs/architecture/) | See the architecture on AWS in three diagrams: the whole platform, the DevOps part and the app part |
| [docs/adr/](docs/adr/README.md) | See why it is built this way: each decision, the options that lost and what would change it |
| [docs/scaling.md](docs/scaling.md) | See how much each server carries, what runs out first, what keeps RoomBook up when a part fails, and when it moves to the next step |
| [docs/configuration.md](docs/configuration.md) | See every environment variable of every program |
| [docs/api.md](docs/api.md) | See every HTTP endpoint, including health checks and metrics |
| [docs/local-development.md](docs/local-development.md) | Run and test everything on your laptop |
| [docs/cloud.md](docs/cloud.md) | **Build it on AWS** with `make cloud-up`, release with `make release`, destroy it with `make cloud-down`, and set it up the first time |
| [docs/runbooks/](docs/runbooks/README.md) | **Recover**: a failover, deleted bookings, a bad snapshot, a leaked password |
| [docs/operations.md](docs/operations.md) | **Run it in production**: build, start order, migrations, health checks, reverse proxy, backups, logs, troubleshooting |
