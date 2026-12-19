# HTTP API

Base path `/api`. JSON in, JSON out. Errors always look like `{"error": "message", "details": [...]}`; a 500 also carries `"requestId"`.
Endpoints marked 🔒 need `Authorization: Bearer <token>` from login or register.

## Operations endpoints

| Method and path | Answer | Use it for |
| --- | --- | --- |
| `GET /healthz` and `GET /api/healthz` | `200 {"status":"ok","uptimeSeconds":12}` | **Liveness**: container `HEALTHCHECK`, restart decisions. Never touches PostgreSQL or Redis |
| `GET /readyz` and `GET /api/readyz` | `200 {"status":"ready","checks":{"database":"ok","redis":"ok","migrations":"ok"}}` or `503` with the failing check | **Readiness**: "did this deploy work?", load balancer health check, smoke tests |
| `GET /metrics` | Prometheus text | Monitoring. `roombook_build_info` (always 1) carries `version`, `commit`, `environment` and `slot` as labels. Do not expose it to the internet: keep it off the public reverse proxy |
| `GET /api/version` | `{"version":"1.4.0","commit":"3f2a9c1","builtAt":"2027-02-01T03:00:00Z","environment":"production","slot":"blue"}` | Proving which build, environment and blue/green copy answered. `slot` is `null` outside blue/green |
| `GET /api/settings` | `{"utcOffset":"+07:00","slotMinutes":15,"minMinutes":15,"maxMinutes":240}` | The frontend reads it at start |
| worker `GET :9091/healthz` | `200 {"status":"ok","channel":"telegram"}` | Worker container health check |
| worker `GET :9091/metrics` | Prometheus text | Monitoring |

**Request IDs.** Every response has an `X-Request-Id` header. The api keeps the ID a reverse proxy sends (8 to 128 letters, digits, `.`, `_` or `-`) and creates a UUID otherwise. The access log line and any error log line of that request carry it as `reqId`, so one request can be followed from the proxy's log to the api's.

`/healthz` and `/readyz` exist at both paths: the root paths for checks that reach port 3000 directly (Docker, systemd), the `/api/` paths for checks through the reverse proxy (`curl https://rooms.example.com/api/readyz`).

## Accounts

| Method and path | Body | Success | Errors |
| --- | --- | --- | --- |
| `POST /api/auth/register` | `{"email","fullName","password"}` (8+ chars) | `201 {"token","user"}` | 400 invalid, 403 wrong e-mail domain, 409 already registered |
| `POST /api/auth/login` | `{"email","password"}` | `200 {"token","user"}` | 401 wrong credentials, **429 after 5 failures in 15 minutes** for that IP and e-mail (header `Retry-After`) |
| 🔒 `GET /api/auth/me` | – | `200 {"user":{"id","email","name","role"}}` | 401 |

## Rooms

| Method and path | Who | Notes |
| --- | --- | --- |
| 🔒 `GET /api/rooms?minCapacity=6` | everyone | Active rooms, cached 60 s in Redis. `?all=true` (admin) includes closed rooms |
| 🔒 `POST /api/rooms` | admin | `{"name","floor","capacity","equipment":["TV"],"isActive":true}` → 201; 409 if the name exists |
| 🔒 `PATCH /api/rooms/:id` | admin | Any subset of the fields above → 200; drops the cache |

## Bookings

| Method and path | Notes |
| --- | --- |
| 🔒 `GET /api/bookings?date=2027-02-15[&roomId=3]` | Confirmed bookings that touch that calendar day (company time zone) |
| 🔒 `GET /api/bookings/mine?scope=upcoming\|past` | Your bookings; `past` includes cancelled ones |
| 🔒 `POST /api/bookings` | `{"roomId":3,"title":"Sprint planning","startsAt":"2027-02-15T09:00:00+07:00","endsAt":"2027-02-15T10:00:00+07:00","attendees":5}` → 201. **409** overlaps another booking; **422** off the 15-minute grid, shorter than 15 min, longer than 4 h, in the past, more than 60 days ahead, or more people than seats; 404 room missing or closed |
| 🔒 `DELETE /api/bookings/:id` | Cancel. Owner or admin only (403); 409 if already cancelled or over |

## Try it with curl

```bash
API=http://localhost:3000
TOKEN=$(curl -s $API/api/auth/login -H 'content-type: application/json' \
  -d '{"email":"an.nguyen@roombook.local","password":"Demo12345!"}' | jq -r .token)
curl -s $API/api/rooms -H "Authorization: Bearer $TOKEN" | jq '.rooms[] | {id, name, capacity}'
curl -s $API/api/bookings -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -d '{"roomId":1,"title":"curl test","startsAt":"2027-03-01T09:00:00+07:00","endsAt":"2027-03-01T09:30:00+07:00"}' | jq
```
