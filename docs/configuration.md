# Configuration

Every program reads **environment variables only** (no config files). For local development the backend loads `backend/.env` if it exists (`npm run dev` uses `--env-file-if-exists=.env`); in production, set real environment variables through your process manager or container runtime. `node dist/*.js` does **not** read `.env` by itself.

A program that is missing a required variable, or gets an invalid one, exits at once with code 1 and a log line that names every problem:

```
{"level":60,"service":"api","msg":"Invalid configuration:\n  - DATABASE_URL: DATABASE_URL is required, e.g. postgres://user:pass@host:5432/roombook\n  - JWT_SECRET: JWT_SECRET must be at least 32 characters"}
```

## api (`node dist/server.js`)

| Variable | Required | Default | Notes |
| --- | --- | --- | --- |
| `DATABASE_URL` | **yes** | – | `postgres://USER:PASSWORD@HOST:5432/DBNAME`. URL-encode special characters in the password (`@` → `%40`) |
| `REDIS_URL` | **yes** | – | `redis://HOST:6379`, with password `redis://:PASSWORD@HOST:6379`, database 1 `redis://HOST:6379/1`, TLS `rediss://` |
| `JWT_SECRET` | **yes** | – | At least 32 characters: `openssl rand -hex 32`. Same value on every api replica. Changing it logs everyone out |
| `PORT` | no | `3000` | |
| `HOST` | no | `0.0.0.0` | `127.0.0.1` when the api runs directly on a VM behind a local reverse proxy; keep `0.0.0.0` in a container |
| `NODE_ENV` | no | `development` | `production` in every deployed environment, staging included; `APP_ENV` says which one it is |
| `APP_ENV` | no | `development` | `development`, `test`, `staging` or `production`. Returned by `GET /api/version`, shown as a badge in the web app outside production, prefixed to notifications outside production (`[staging] ...`), and a label of `roombook_build_info`. `seed --demo` refuses to run in `production` |
| `DEPLOY_SLOT` | no | empty | `blue` or `green` when an environment runs two copies for blue/green releases. Returned by `GET /api/version`, shown in the page footer, and a label of `roombook_build_info` |
| `LOG_LEVEL` | no | `info` | `debug` logs health checks too; `warn` for quieter logs |
| `TRUST_PROXY` | no | `0` | Number of reverse proxies in front. **Set `1` behind one reverse proxy** (Caddy, Nginx) so the real client IP is used for the login rate limit and logs |
| `JWT_TTL` | no | `8h` | How long a login lasts: `30m`, `8h`, `7d` |
| `DATABASE_SSL` | no | `false` | `true`: TLS, with the server's certificate and host name verified (managed PostgreSQL such as RDS or Azure). `no-verify`: TLS without checking who answers, only to debug a connection, never in production |
| `DATABASE_SSL_CA` | no | – | Path of a PEM file with the CA certificates that signed the database server's certificate, for example the [RDS bundle](https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem). Needs `DATABASE_SSL=true`. Without it, Node's built-in CAs are used |
| `DB_POOL_MAX` | no | `10` | Max PostgreSQL connections per api process |
| `ALLOWED_EMAIL_DOMAIN` | no | empty (anyone) | e.g. `roombook.local`: only `@roombook.local` addresses can register |
| `APP_UTC_OFFSET` | no | `+07:00` | Company time zone as a fixed offset |
| `CORS_ORIGIN` | no | empty | Only when the frontend is served from **another** origin. Same origin behind a proxy: leave empty |
| `APP_VERSION` | no | `0.0.0-dev` | Shown by `GET /api/version` and in the page footer. Set it from your pipeline (tag or package version) |
| `GIT_SHA` | no | `unknown` | Commit the program was built from. Set it from your pipeline |
| `BUILD_TIME` | no | `unknown` | ISO time of the build. Set it from your pipeline |

## worker (`node dist/worker.js`)

Uses `DATABASE_URL`, `REDIS_URL`, `LOG_LEVEL`, `HOST`, `APP_UTC_OFFSET`, `APP_ENV`, `DEPLOY_SLOT`, `APP_VERSION`, `GIT_SHA`, `DATABASE_SSL`, `DATABASE_SSL_CA` as above (not `JWT_SECRET`), plus:

| Variable | Required | Default | Notes |
| --- | --- | --- | --- |
| `WORKER_PORT` | no | `9091` | `GET /healthz` (503 if the queue loop is stuck for 2 minutes) and `GET /metrics` |
| `TELEGRAM_BOT_TOKEN` | no | – | With `TELEGRAM_CHAT_ID`: send notifications to Telegram (the bot that sends your monitoring alerts can be reused). **A secret** |
| `TELEGRAM_CHAT_ID` | no | – | |
| `NOTIFY_WEBHOOK_URL` | no | – | Used when Telegram is not set: POST of `{text, type, bookingId, ...}` as JSON |
| `NOTIFY_MAX_ATTEMPTS` | no | `3` | Then the job goes to the Redis list `roombook:notifications:dead` |
| `REMINDER_MINUTES_BEFORE` | no | `15` | |
| `REMINDER_SCAN_SECONDS` | no | `60` | |
| `TELEGRAM_API_URL` | no | `https://api.telegram.org` | Only for tests |

With neither Telegram nor a webhook set, the worker runs in **log** mode: every notification is written to its log and nothing is sent. `GET :9091/healthz` shows the active channel.

## migrate (`node dist/migrate-cli.js up|status`)

Needs only `DATABASE_URL` (and `DATABASE_SSL`, `DATABASE_SSL_CA`, `LOG_LEVEL`). Reads the SQL files from `migrations/` next to `dist/` (override with `MIGRATIONS_DIR`). **The `migrations/` folder must ship with the program**, or it fails with `ENOENT ... migrations`.

## seed (`node dist/seed.js [--demo]`)

Needs `DATABASE_URL`, `ADMIN_EMAIL`, `ADMIN_PASSWORD` (8+ characters). Creates the admin and six rooms if they do not exist. `--demo` adds two demo employees (password `Demo12345!`) and four bookings tomorrow. `--demo` is refused when `APP_ENV=production`, before anything is written.

## frontend

None at runtime. At build time nothing either: the API is always `/api` on the same origin. In development, `API_PROXY_TARGET` (default `http://localhost:3000`) tells Vite where to forward `/api`.

## Which values are secrets

`DATABASE_URL` (contains the password), `REDIS_URL` if it has a password, `JWT_SECRET`, `TELEGRAM_BOT_TOKEN`, `NOTIFY_WEBHOOK_URL` (often contains a token), `ADMIN_PASSWORD`. Never commit them, never print them in CI logs, never bake them into an image.
