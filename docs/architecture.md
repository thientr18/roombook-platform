# Architecture

## Programs

RoomBook is four things that run separately. Three come from the same backend code base.

| Program | Start command (after `npm run build`) | Kind | Listens on | Talks to |
| --- | --- | --- | --- | --- |
| **web** | none: `frontend/dist/` is static files served by any web server | static | 80/443 of the web server | – |
| **api** | `node dist/server.js` | long-running, stateless | `PORT` (3000) | PostgreSQL, Redis |
| **worker** | `node dist/worker.js` | long-running, stateless | `WORKER_PORT` (9091): `/healthz`, `/metrics` only | PostgreSQL, Redis, Telegram or webhook |
| **migrate** | `node dist/migrate-cli.js up` | one-off job, exits 0 or 1 | – | PostgreSQL |
| seed | `node dist/seed.js [--demo]` | one-off job, optional | – | PostgreSQL |

And two dependencies:

| Dependency | Holds | If it is lost |
| --- | --- | --- |
| PostgreSQL 16+ | users, rooms, bookings, applied migrations | **Everything is lost. Back it up.** |
| Redis 7+ | room list cache (60 s), failed-login counters (15 min), notification queue | Cache refills itself; counters reset; queued notifications not yet sent are lost. No backup needed. |

## Request flow

```
1. Browser loads https://rooms.example.com/            -> reverse proxy -> index.html, JS, CSS (static)
2. JS calls     https://rooms.example.com/api/rooms    -> reverse proxy -> api:3000/api/rooms
3. api checks the JWT in "Authorization: Bearer ..."   (no session store: any api replica can answer)
4. api reads the room list from Redis, or from PostgreSQL on a cache miss
5. POST /api/bookings: api INSERTs into PostgreSQL; the bookings_no_overlap constraint refuses overlaps (409)
6. api LPUSHes a notification job to the Redis list roombook:notifications and answers 201
7. worker BRPOPs the job and sends it to Telegram or the webhook; on failure it retries, then dead-letters it
8. Every 60 s the worker finds meetings that start within 15 minutes and queues one reminder each
```

The frontend always calls the API on **the same origin, under `/api`**. It contains no API address, so one build works on a laptop, on staging and in production. The consequence: something in front must serve the static files **and** forward `/api/` to the api. In development that is Vite (`frontend/vite.config.ts`); in production it is your reverse proxy.

## Data model

```
users (id, email unique case-insensitive, full_name, password_hash, role employee|admin, created_at)
rooms (id, name unique, floor, capacity > 0, equipment text[], is_active, created_at, updated_at)
bookings (id, room_id -> rooms, user_id -> users, title, starts_at, ends_at, attendees,
          status confirmed|cancelled, created_at, cancelled_at, reminder_sent_at)
  EXCLUDE USING gist (room_id WITH =, tstzrange(starts_at, ends_at) WITH &&) WHERE status = 'confirmed'
schema_migrations (version, name, applied_at)          -- written by the migrate program
```

All times are stored as `timestamptz` (UTC inside PostgreSQL). The company time zone is configuration (`APP_UTC_OFFSET`, default `+07:00`) used to turn "15 February" into a 24-hour window and to format messages.

## Design decisions you will be asked about

| Decision | Why | Consequence for operations |
| --- | --- | --- |
| Double bookings prevented by a database constraint, not by API code | A check-then-insert in code has a race between two requests; the constraint has none | The `btree_gist` extension must exist (migration 001 creates it; on managed databases it is allowed) |
| Stateless API with JWT | Any replica can serve any request; no sticky sessions | `JWT_SECRET` must be the same on every replica, and changing it logs everybody out |
| Migrations are a separate program, not run by the api at start | Two api replicas starting together must not both migrate; a failed migration must stop the deploy, not crash-loop the api | Deploy order: **migrate, then api and worker**. `/readyz` stays 503 while a migration is pending |
| Notifications go through a queue and a worker | A slow or broken Telegram must not slow down or fail a booking | Run at least one worker, or notifications pile up in Redis |
| Frontend has no build-time configuration | One artifact for every environment | The reverse proxy must forward `/api/` |
| Liveness (`/healthz`) does not check dependencies, readiness (`/readyz`) does | Restarting the api does not fix a database outage | Use `/healthz` to restart, `/readyz` to route traffic and to decide whether a deploy succeeded |

## Scaling notes

What each server carries, what keeps RoomBook up when a part fails, the triggers and the priced scale path: [scaling.md](scaling.md).

- api and worker can run as several replicas. Worker replicas are safe: a Redis `BRPOP` hands each job to one worker, and the reminder query uses `FOR UPDATE SKIP LOCKED`.
- Each api replica opens up to `DB_POOL_MAX` (10) PostgreSQL connections, each worker 2. PostgreSQL allows 100 by default.
- The rate limit for logins uses the client IP. Behind a reverse proxy, set `TRUST_PROXY=1`, or every user shares the proxy's IP and one person's typos lock everybody out.
