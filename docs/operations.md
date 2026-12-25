# Operations guide

What the development team knows about running RoomBook in production. It says **what** the app needs; **how** you provide it (systemd, Docker, Compose, a pipeline) is your choice and your job.

## 1. Build artifacts

| Artifact | Built with | Contains | Runtime needs |
| --- | --- | --- | --- |
| backend | `npm ci && npm run build && npm prune --omit=dev` in `backend/` | `dist/`, `migrations/`, `node_modules/`, `package.json` | Node.js 22.12+ (26 recommended). No compiler, no native modules: `node_modules` built on one Linux works on another with the same libc (do not copy it from Windows or macOS) |
| frontend | `npm ci && npm run build` in `frontend/` | `dist/index.html`, `dist/assets/*` (file names contain a content hash), `dist/favicon.svg` | Any static web server. **No Node.js at runtime** |

The same backend artifact runs as api, worker, migrate and seed: only the start command differs.

Build metadata: pass `APP_VERSION`, `GIT_SHA` and `BUILD_TIME` as environment variables at run time (for example baked into a container image's environment by the pipeline). Deployment identity: set `APP_ENV` (`staging`, `production`) and, with blue/green releases, `DEPLOY_SLOT` (`blue`, `green`) on every program. `GET /api/version`, the page footer and the metric `roombook_build_info` show all of them, which is how you prove which commit, environment and copy is live.

## 2. Start order and deploys

```
PostgreSQL + Redis ready  ──▶  migrate (one-off, must exit 0)  ──▶  api  +  worker  ──▶  reverse proxy sends traffic
```

1. **migrate** before the new api. If it exits non-zero, stop the deploy: the old version keeps running.
2. Start the new **api**, wait until `GET /readyz` is 200. `/readyz` is 503 while PostgreSQL or Redis is unreachable or a migration is pending.
3. Start the new **worker**.
4. If the new api never becomes ready (give it 60 s), roll back to the previous version.

**Migrations and rollback.** Migrations are forward-only and are written to be backward compatible: the previous app version still works on the new schema (for example, `002` only adds a column with a default). So a rollback normally means "start the previous image again", not "undo the migration". If a future migration is not backward compatible, the release notes will say so, and you need a database backup taken just before the deploy.

**Several deploys at once.** `migrate` takes a PostgreSQL advisory lock: a second run waits for the first and then finds nothing to do.

## 3. Reverse proxy requirements

| Path | Goes to | Notes |
| --- | --- | --- |
| `/api/` | api, port 3000, **path unchanged** (`/api/rooms` stays `/api/rooms`) | Set `X-Forwarded-For`, `X-Forwarded-Proto`, `Host`; set `TRUST_PROXY=1` on the api |
| `/assets/` | static files | Content-hashed names: cache for a year (`Cache-Control: public, max-age=31536000, immutable`). **Never cache a 404 here** (`no-store`): while two versions run side by side, one is asked for the other's files |
| `/` and everything else | `index.html` | **Never cache `index.html`** (`Cache-Control: no-cache`), or users keep the old JS after a deploy |
| `/metrics` | nowhere | Do not expose metrics publicly |

Request bodies are small (the API refuses more than 100 kB). The longest request takes well under a second; default proxy timeouts are fine.

When the api restarts, a proxy that resolved its address once (Nginx with a fixed `upstream` and a container name) may keep sending to the old IP and answer 502 until it is reloaded. Use the container runtime's DNS with a short `resolver ... valid=10s`, or make the proxy restart with the api.

## 4. Health checks

| Check | Command | Healthy |
| --- | --- | --- |
| api alive | `curl -fsS http://127.0.0.1:3000/healthz` | 200 |
| api ready | `curl -fsS http://127.0.0.1:3000/readyz` | 200 |
| worker alive | `curl -fsS http://127.0.0.1:9091/healthz` | 200 |
| end to end | `curl -fsS https://YOUR_DOMAIN/api/readyz` | 200 through the proxy and TLS |
| PostgreSQL | `pg_isready -h HOST -U USER` | exit 0 |
| Redis | `redis-cli -h HOST ping` | `PONG` |

Base images without `curl` can use Node itself: `node -e "fetch('http://127.0.0.1:3000/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"`.

Use **liveness** to restart a hung process. Use **readiness** to route traffic and to decide whether a deploy succeeded. Do not restart the api because the database is down: it does not help.

## 5. Processes, signals, users

- Each program is one Node.js process. Run it **directly** (`node dist/server.js`), not through `npm start`: npm does not forward SIGTERM reliably, so the app would be killed instead of shutting down cleanly.
- On SIGTERM the api stops accepting connections, finishes in-flight requests and exits within 8 s; the worker finishes the current job. Container runtimes wait 10 s by default before SIGKILL: enough.
- The programs never write to disk. Run them as an unprivileged user, with a read-only root filesystem if you like.
- Memory: about 70–100 MB per api process at rest, less for the worker. Node.js sizes its heap from the container memory limit.

## 6. Logs

JSON lines on **stdout** (and stderr for crashes), one per request plus events. Fields: `level` (30 info, 40 warn, 50 error, 60 fatal), `time`, `service` (`api`, `worker`, `migrate`, `seed`), `msg`, and context.

```bash
docker logs api 2>&1 | jq -r 'select(.level >= 50) | "\(.time) \(.msg) \(.err // "")"'   # errors only
journalctl -u roombook-api -o cat | jq 'select(.status >= 500)'                          # 5xx requests
```

Never log tokens or passwords: the logger redacts `authorization` headers and `password` fields; do not add them back.

## 7. Data and backups

Only **PostgreSQL** needs a backup. A logical dump is enough at this size:

```bash
pg_dump --format=custom --no-owner -h HOST -U roombook roombook > roombook-$(date +%F-%H%M).dump
# restore into an EMPTY database:
pg_restore --no-owner --exit-on-error -h HOST -U roombook -d roombook_restore roombook-....dump
```

A backup you never restored is a hope, not a backup: test a restore and count the rows (`SELECT count(*) FROM bookings`).

Redis holds nothing that must survive. Persistence (AOF) is still useful so queued notifications survive a Redis restart, but no backup is needed.

## 8. Security checklist

- [ ] Only the reverse proxy is reachable from the internet (80/443). PostgreSQL, Redis, api :3000 and worker :9091 are not
- [ ] TLS on the public endpoint; HTTP redirects to HTTPS
- [ ] Secrets (see [configuration.md](configuration.md#which-values-are-secrets)) come from the environment or a secret store, never from Git or an image layer
- [ ] `JWT_SECRET` is random and at least 32 characters; Redis has a password if it is reachable by anything else
- [ ] Processes run as non-root
- [ ] `APP_ENV=production` is set in production (then `seed --demo` refuses to run); the admin password is not the example one
- [ ] With `DATABASE_SSL=true`, the database certificate is verified: set `DATABASE_SSL_CA` when the provider's CA is not a public one (RDS)
- [ ] `ALLOWED_EMAIL_DOMAIN` is set to the company domain

## 9. Troubleshooting

| Symptom | Look at | Likely cause |
| --- | --- | --- |
| api exits at once with code 1 | first log line | Missing or invalid variable (it names it) |
| api runs but `/readyz` 503 `database: fail: ...ECONNREFUSED` | `DATABASE_URL` host and port; is PostgreSQL up and reachable from the api's network? | Wrong host (`localhost` inside a container is the container itself), PostgreSQL not started yet |
| `/readyz` 503 `database: fail: password authentication failed` | `DATABASE_URL` user and password | Password changed or special characters not URL-encoded |
| `/readyz` 503 `migrations: fail: pending 00X_...` | Did migrate run against the **same** database? | Deploy skipped migrate, or migrate pointed elsewhere |
| migrate fails `ENOENT ... /migrations` | Is `migrations/` shipped next to `dist/`? | Artifact or image built without it |
| migrate fails `permission denied to create extension "btree_gist"` | Role privileges | Role does not own the database |
| Browser shows the page but every action says "Cannot reach the server" or 502/504 | Proxy error log | `/api/` not forwarded, wrong upstream port, api down |
| Page works, API calls get the page HTML instead of JSON | Proxy config | `/api/` falls through to the static `index.html` |
| Everybody gets "too many failed logins" at once | api logs: is `ip` always the proxy address? | `TRUST_PROXY` not set behind the proxy |
| After a deploy, users see the old UI | Response headers of `/` | `index.html` cached |
| No notifications | worker logs, `GET :9091/healthz` channel, `LLEN roombook:notifications`, `LRANGE roombook:notifications:dead 0 -1` | Worker not running, Telegram variables wrong (`telegram answered HTTP 401`/`400`), outbound HTTPS blocked |
| Everyone was logged out after a deploy | Was `JWT_SECRET` changed or generated per container? | Secret not stable across deploys |
