# Capacity and scaling

RoomBook serves one company during office hours, so its load is small and predictable. This page
answers four questions: how much each server must carry, what runs out first, what keeps RoomBook
up when a part fails, and which measured signal moves it to the next step, at what price.

Prices are on-demand in ap-southeast-1 for running 24/7 (730 hours a month), from the AWS Price
List of December 2026.

## What grows

| What grows | Today | What it adds |
|---|---|---|
| Employees | 250 | Reads: schedule views, "my bookings", logins |
| Rooms | 6 meeting rooms and a phone booth | Writes and messages: bookings, cancellations, reminders |
| Cost of an outage | SLO: 99.5% of `/api/*` requests succeed over 30 days | A second copy of every part, in another availability zone |
| Teams and services | One team, one app | Releases and services to run |

More employees mostly add reads. Writes and Telegram messages are capped by rooms and time slots,
whatever the headcount.

## Demand today

An estimate until the dashboards show real traffic. It is based on how the web app calls the API;
the app never polls.

| | Estimate | Assumption |
|---|---|---|
| Visits | 450 a day | 60% of employees open RoomBook on a working day, 3 times each |
| API requests | about 4,500 a day | about 10 a visit: settings, version, me, rooms, one to three days of bookings, sometimes a booking and "my bookings" |
| Peak | about 1 request a second, bursts of a few | 20% of a day's visits fall in the busiest 15 minutes, before 09:00 |
| Logins | about 250 a day | a token lasts 8 hours (`JWT_TTL`) |
| Bookings | 30 to 60 a day | at most about 390: 7 rooms × 56 quarter-hours of the schedule (07:00 to 21:00) |
| Data | 7,500 to 15,000 bookings a year | the database stays well under 1 GB for years, so backup and restore times do not grow |

## What each server must carry

Each of the two servers must carry the whole load alone: when a server or a zone is lost, the other
one serves everybody until the group has replaced it. So one server must serve **20 API requests a
second for 15 minutes**, with 95% of them within 300 ms and fewer than 0.5% failing. It must do this
with both environments and both colours running, and the CPU at its baseline. That is 20 times
today's estimated peak.

Indicative numbers, from a development machine with the api limited to 0.3 CPU and PostgreSQL to
0.1 (together about a server's baseline), Node.js 22. The mix was the four reads a visit makes
most: rooms, a day's bookings, "my bookings" and me. p97.5 is stricter than the SLO's p95. The load
test on one server replaces these numbers.

| Load | p50 | p97.5 | Errors |
|---|---|---|---|
| 20 requests/s | 11 ms | 92 ms | 0 |
| 100 requests/s | 59 ms | 248 ms | 0 |
| 250 requests/s (the most it served) | 85 ms | 292 ms | 0 |
| Logins, 5 at a time: about 6 a second | 0.8 s | 1.2 s | 0 |

So throughput is not the limit. Even if these estimates are wrong by a factor of 10, one server
carries several thousand employees.

| Measured on one server | Release | Highest rate within the SLO | p95 at that rate | First resource to saturate |
|---|---|---|---|---|
| not run yet | | | | |

## What runs out first

In the order that growth reaches them:

1. **Telegram's group limit.** A bot may send 20 messages a minute to a group, and about one a
   second to a chat. Reminders go out 15 minutes before each booking, so on the hour there is one
   per booked room in the same minute. "Booked" and "cancelled" messages come on top, and staging's
   too if it shares the chat. Today's burst is up to 7 messages, sent back to back, which Telegram
   tolerates only in short bursts. A refused message is retried after 2 and 4 seconds and then
   moved to the dead-letter list, so a burst over the limit loses reminders. The second server makes
   the burst shorter, not smaller: every worker sends as fast as it can, and none knows what the
   others sent. The limit is reached at about 20 rooms.
2. **Memory.** Each server runs 14 app processes: 2 environments × (2 colours × (2 api, 1 web), and
   1 worker in the live colour), plus Caddy, Alloy and the OS. PostgreSQL and Valkey run on RDS and
   ElastiCache. Expected use is about 1.4 GB of 4 GB. The first servers on AWS used 0.9 GB: idle,
   with one colour of each environment and without Alloy yet.

   | Process | Measured | On each server |
   |---|---|---|
   | api | 37 MB idle, 46 MB with a few visitors at a time; 190 MB at 1,800 requests/s on a development machine | 8 |
   | worker | 35 MB | 2 |
   | web (Nginx) | 5 MB | 4 |
   | Docker, Caddy | about 400 MB | 1 each |
   | OS, SSM agent, Alloy | about 500 MB (estimate) | 1 each |

   Memory grows with replicas, colours and environments, not with employees. The idle colour of an
   environment, which makes a rollback a switch, takes about 80 MB.
3. **CPU.** t3a.medium sustains 20% of each vCPU. The servers run in unlimited credit mode, so a
   burst such as a release, a migration or the logins before 09:00 is never throttled, and a new
   server does not start with an empty credit balance. CPU above the baseline over 24 hours costs
   0.05 USD per vCPU-hour (`CPUSurplusCreditsCharged` in CloudWatch). Logins are the most expensive
   request (one scrypt hash each). The baseline handles about 6 a second; peak need is under 1. A
   login flood is a security problem for the edge, not a reason to scale: Cloudflare's free plan
   includes one rate-limiting rule, enough for `/api/auth/login`.
4. **Database connections.** Both environments share one RDS instance, and db.t4g.micro allows
   about 80 connections. The pools of two servers can open at most 64: on each, 2 colours × 2 api ×
   `DB_POOL_MAX` (5 for production, 2 for staging), plus 2 for each of 2 workers. While the group
   replaces a server there are three, and the ceiling is 96, above the limit. It holds because a
   connection closes after 30 idle seconds: an idle colour holds almost none, so three servers use
   at most about 54. A release adds one or two for each api it starts.
5. **Database memory and storage.** db.t4g.micro has 1 GB of memory, and the database stays well
   under 1 GB for years. Storage starts at 20 GB of gp3 and grows by itself up to 100 GB.

Valkey and the servers' disks are not on the list: RoomBook's keys take a few MB of
cache.t4g.micro's 0.5 GB, and 30 GB holds the OS, two colours of images (about 300 MB backend and
90 MB web each) and rotated logs.

## What keeps it up

Availability does not depend on load. Over about 239 office hours a month, the 99.5% SLO allows
about 72 minutes of failed requests, so no single failure may need a person. Every part on the
request path has a second copy in the other availability zone and takes over by itself:

| What fails | What takes over | Interruption | Data lost |
|---|---|---|---|
| A server, or its web stack | The load balancer stops sending to it after 3 failed checks, 10 seconds apart, and the group replaces it. The new server configures itself and takes traffic about 4 minutes after its launch | about 30 seconds, for the requests that server held | none |
| The database's host or storage | RDS promotes the standby, which confirmed every write, under the same endpoint | 1 to 2 minutes of failed database calls | none |
| Valkey's primary | ElastiCache promotes the replica under the same endpoint | a few seconds | notices queued in the last moment: replication is asynchronous |
| An availability zone | All three above at once: the other zone's server, database standby and Valkey replica | up to 2 minutes | as above |
| A bad release | It is tested on every server before Caddy switches to it, and staging gets every release first. If it fails afterwards, `make release` with the tag before it is a switch back ([ADR 4](adr/0004-releases.md)) | none, or until the switch back | none |
| A data mistake, such as a bad migration | Point-in-time restore to a new instance, to the second before the mistake. The deleted rows go back into the database, which keeps running ([runbook](runbooks/point-in-time-restore.md)) | none, except for what was deleted: about 30 minutes | none, unless a room has been booked again since |

Staging shares the servers and the database instance, but its Valkey is a single node: staging has
no SLO. Not covered: the loss of the whole region (see Not planned) and of Cloudflare.

One thing has no second copy: the client certificate that lets Cloudflare in. When it expires, after
two years, every request fails at once. `make cloud-up` warns 30 days ahead (`make origin-cert`).

## When to move, and to what

| Step | Move when | Change | Total a month, 24/7 |
|---|---|---|---|
| Now | | Two t3a.medium servers, one per zone (68.91 USD, their public IPv4 7.30, 30 GB gp3 each 5.76). The ALB with its two public addresses (about 26) and its trust store (4.09). RDS PostgreSQL db.t4g.micro Multi-AZ with 20 GB gp3 (42.75). ElastiCache Valkey cache.t4g.micro: production's primary and replica, staging's single node (42.05) | about 198 USD |
| Notifications | A message in the dead-letter list after an HTTP 429 from Telegram (`roombook_notifications_total{result="dead"}`) | App change: the worker paces messages to Telegram's limits and honours `retry_after`, or sends one reminder per time slot instead of one per booking | no extra cost |
| Bigger servers | Available memory under 15% at peak; peak traffic above half of what one server carries; or surplus CPU credits charged (`CPUSurplusCreditsCharged`) on 5 working days in a row | t3a.large (2 vCPU, 8 GB), then t3a.xlarge (4 vCPU, 16 GB): a new launch template version, which the group rolls through one server at a time with no downtime | about 267 USD, then about 405 USD |
| Bigger database | At peak, connections above 80% of the limit, CPU above 60%, or freeable memory under 100 MB (RDS metrics in CloudWatch) | db.t4g.small (2 GB, about twice the connections). Multi-AZ changes the standby first and then fails over to it: 1 to 2 minutes of failed database calls, in a maintenance window | about 235 USD |
| Containers | Several teams or services, or load that changes by the hour | ECS or EKS. The EKS control plane alone is 73 USD a month | about 275 USD and up |

The step back is one server with PostgreSQL and Redis in containers and backups in S3, for about
41 USD a month. It survives the loss of its host only through a rebuild, and that of its zone only
through a restore from S3: about 30 minutes each, close to half of a month's error budget.

## Not planned

- **Scaling out on load.** The load is flat and known (office hours), and peak traffic is about
  250 times below what one server served in the local test, so scaling policies would never fire.
  The Auto Scaling group keeps two servers in two zones and replaces a failed one; it does not
  follow load.
- **Servers in private subnets.** Their outbound calls (the image registry, Parameter Store,
  Grafana Cloud, Telegram) would need a NAT gateway in each zone, about 86 USD a month. They keep
  public addresses instead, with no inbound rule except port 80 from the load balancer.
- **A second region.** A regional outage is accepted; the database snapshots live in the same
  region. Copying them to a second region is the first step if that changes.
- **Kubernetes** before the containers step.

## How it is checked

- The load test runs against staging outside office hours, with production running and only one
  server in the target group, because one server must carry the whole load. It records the highest
  rate within the SLO, p95 at that rate, the first resource to saturate, and memory per container,
  in the table above.
- The failure drills of the table in What keeps it up are run on purpose: a server terminated, a
  forced RDS failover (`make drill what=database`) and an ElastiCache test failover
  (`make drill what=cache`), each while k6 books rooms, to measure the interruption
  ([results](evidence/day-5/README.md)).
- Each trigger comes from a signal in the monitoring: request rate and latency
  (`roombook_http_request_duration_seconds`), host memory and disk, dead letters
  (`roombook_notifications_total`), and in CloudWatch the CPU credits of the servers and the
  connections, CPU and freeable memory of the database.
