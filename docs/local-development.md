# Local development

## Prerequisites

| Tool | Version | Check |
| --- | --- | --- |
| Node.js | 22.12 or newer; 26 (current LTS) recommended, see `.nvmrc` | `node -v` |
| npm | comes with Node | `npm -v` |
| PostgreSQL | 16 or newer | `psql --version` |
| Valkey (or Redis) | Valkey 8 or Redis 7, or newer | `valkey-cli --version` |

Install Node with [nvm](https://github.com/nvm-sh/nvm) in WSL: `nvm install` in the repo root reads `.nvmrc`.

## The whole stack in Docker Compose

The fastest way, and the closest to a server: `make up` in the repository root builds both images and starts PostgreSQL 18, Valkey 9.2, migrate, seed, api, worker, web and a Caddy proxy on http://localhost:8080. The README lists the commands; [`compose.yaml`](../compose.yaml) explains each service.

| Command | What it does |
| --- | --- |
| `make up` | Build, start, and wait until every service is healthy; migrate and seed must exit 0 first |
| `make smoke` | The smoke test that every release has to pass ([`tests/k6/smoke.js`](../tests/k6/smoke.js)): readiness, the page and its script, a hidden `/metrics`, then log in, book a room and cancel |
| `make logs` / `make logs s=api` | Follow the logs |
| `make test` | Frontend lint, typecheck and tests; backend lint, typecheck, unit and integration tests against a throwaway PostgreSQL and Redis on tmpfs |
| `make lint` | hadolint, ShellCheck and the compose file, as CI does |
| `make down` / `make clean` | Stop and keep the data / stop and delete the data and the local images |

Port 8080 taken? `make up EDGE_PORT=8081`. In Git Bash, `make` comes from `winget install ezwinports.make`.

The rest of this page runs the programs directly with Node.js, which is what you want while changing the code.

## 1. Start PostgreSQL and Redis

With Docker (simplest; throwaway containers, no Compose file needed):

```bash
docker run -d --name rb-postgres -e POSTGRES_USER=roombook -e POSTGRES_PASSWORD=roombook \
  -p 5432:5432 postgres:18-alpine
docker run -d --name rb-valkey -p 6379:6379 valkey/valkey:9.2-alpine
```

Or installed natively on Ubuntu: create a `roombook` role that owns a `roombook` database. The role must be allowed to create the `btree_gist` extension: owning the database is enough (it is a "trusted" extension since PostgreSQL 13).

## 2. Backend

```bash
cd backend
cp .env.example .env         # edit if your database or Redis is elsewhere
npm ci                       # exact versions from package-lock.json
npm run migrate:dev          # applies migrations/*.sql
npm run seed:dev -- --demo   # admin from .env, 6 rooms, 2 demo users, 4 bookings tomorrow
npm run dev                  # API with auto-reload on http://localhost:3000
```

Second terminal: `npm run dev:worker`. Check both:

```bash
curl -s localhost:3000/readyz      # {"status":"ready","checks":{"database":"ok","redis":"ok","migrations":"ok"}}
curl -s localhost:9091/healthz     # {"status":"ok","channel":"log"}
```

## 3. Frontend

```bash
cd frontend
npm ci
npm run dev                  # http://localhost:5173, /api is forwarded to http://localhost:3000
```

Outside production the top bar shows the environment from `APP_ENV`, here "Development", and the footer shows the build.

## Accounts after `seed --demo`

| E-mail | Password | Role |
| --- | --- | --- |
| `ADMIN_EMAIL` from `.env` (`admin@roombook.local`) | `ADMIN_PASSWORD` from `.env` | admin |
| `an.nguyen@roombook.local` | `Demo12345!` | employee |
| `binh.tran@roombook.local` | `Demo12345!` | employee |

## Tests

```bash
cd backend
npm run lint && npm run typecheck && npm test            # no database needed

# Integration tests: real PostgreSQL and Redis. They DROP the public schema of the test database.
createdb -h localhost -U roombook roombook_test           # or: docker exec rb-postgres createdb -U roombook roombook_test
export TEST_DATABASE_URL=postgres://roombook:roombook@localhost:5432/roombook_test
export TEST_REDIS_URL=redis://localhost:6379/1
npm run test:integration

cd ../frontend
npm run lint && npm run typecheck && npm test && npm run build
```

The integration tests include one that fires 10 identical booking requests at the same moment and expects exactly one 201 and nine 409s: the database constraint at work.

## Production build, by hand

What a pipeline (or a Dockerfile) has to reproduce:

```bash
cd backend
npm ci                       # all dependencies, including TypeScript
npm run build                # TypeScript -> dist/
npm prune --omit=dev         # drop build-only dependencies
# runtime needs: dist/, migrations/, node_modules/, package.json
NODE_ENV=production node dist/server.js

cd ../frontend
npm ci && npm run build      # static files in dist/: index.html + assets/
```

## Common problems

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Invalid configuration: DATABASE_URL ...` at start | `.env` missing, or you ran `node dist/...` (does not read `.env`) | `cp .env.example .env`, or use the `npm run dev` scripts |
| `ECONNREFUSED 127.0.0.1:5432` | PostgreSQL not running or on another port | `docker ps`, `ss -ltnp \| grep 5432` |
| `/readyz` says `migrations: fail: pending ...` | Migrations not applied | `npm run migrate:dev` |
| `permission denied to create extension "btree_gist"` | The role does not own the database | Make it the owner, or create the extension once as a superuser |
| Web app: "The API is not reachable" | API not running, or `/api` not forwarded | Is `npm run dev` running in backend? Does `curl localhost:5173/api/version` answer? |
| `make up`: `web` or `edge` unhealthy | Look at `make logs s=web`. `Address family not supported` means an IPv6 `listen` on a host without IPv6 |
| `make up`: `bind: address already in use` on 8080 | Another program has the port | `make up EDGE_PORT=8081` |
| Login says "too many failed logins" | 5 failures in 15 minutes | Wait, or `valkey-cli --scan --pattern 'roombook:login-fail:*' \| xargs valkey-cli del` |
| `npm ci` fails: lock file out of sync | Edited `package.json` without updating the lock | `npm install`, commit `package-lock.json` |
