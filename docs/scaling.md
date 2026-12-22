# Capacity and scaling

RoomBook serves one company during office hours, so its load is small and predictable. This page
answers three questions: how much one server can carry, what runs out first, and which measured
signal moves RoomBook to the next step, at what price.

Prices are on-demand in ap-southeast-1 for running 24/7 (730 hours a month), from the AWS Price
List of December 2026.

## What grows

| What grows | Today | What it adds |
|---|---|---|
| Employees | 250 | Reads: schedule views, "my bookings", logins |
| Rooms | 6 meeting rooms and a phone booth | Writes and messages: bookings, cancellations, reminders |
| Cost of an outage | SLO: 99.5% of `/api/*` requests succeed over 30 days | The case for a second server |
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

## What one server must carry

One server must serve **20 API requests a second for 15 minutes**, with 95% of them within
300 ms and fewer than 0.5% failing. It must do this with both environments and both colours
running, and the CPU at its baseline with no burst credits. That is 20 times today's estimated
peak.

Indicative numbers, from a development machine with the api limited to 0.3 CPU and PostgreSQL to
0.1 (together about the server's baseline), Node.js 22. The mix was the four reads a visit makes
most: rooms, a day's bookings, "my bookings" and me. p97.5 is stricter than the SLO's p95. The load
test on the server replaces these numbers.

| Load | p50 | p97.5 | Errors |
|---|---|---|---|
| 20 requests/s | 11 ms | 92 ms | 0 |
| 100 requests/s | 59 ms | 248 ms | 0 |
| 250 requests/s (the most it served) | 85 ms | 292 ms | 0 |
| Logins, 5 at a time: about 6 a second | 0.8 s | 1.2 s | 0 |

So throughput is not the limit. Even if these estimates are wrong by a factor of 10, one server
carries several thousand employees.

| Measured on the server | Release | Highest rate within the SLO | p95 at that rate | First resource to saturate |
|---|---|---|---|---|
| not run yet | | | | |

## What runs out first

In the order that growth reaches them:

1. **Telegram's group limit.** A bot may send 20 messages a minute to a group, and about one a
   second to a chat. Reminders go out 15 minutes before each booking, so on the hour there is one
   per booked room in the same minute. "Booked" and "cancelled" messages come on top, and staging's
   too if it shares the chat. Today's burst is up to 7 messages, sent back to back, which Telegram
   tolerates only in short bursts. A refused message is retried after 2 and 4 seconds and then
   moved to the dead-letter list, so a burst over the limit loses reminders. The limit is reached at
   about 20 rooms.
2. **Memory.** The server runs 16 app processes: 2 environments × 2 colours × (2 api, 1 worker,
   1 web), plus PostgreSQL and Redis for each environment, Caddy, Alloy and the OS. Expected use is
   about 2 GB of 4 GB:

   | Process | Measured | On the server |
   |---|---|---|
   | api | 72 MB idle, 87 MB at 250 requests/s, 190 MB at 1,800 requests/s with no CPU limit | 8 |
   | worker | 72 MB | 4 |
   | web (Nginx) | about 10 MB (estimate) | 4 |
   | PostgreSQL | 60 to 90 MB with a small database | 2 |
   | Redis | 7 MB | 2 |
   | Caddy, Alloy, OS, Docker, SSM agent | about 750 MB (estimate) | 1 each |

   Memory grows with replicas, colours and environments, not with employees. Stopping staging's
   idle colour after a release frees about 0.25 GB.
3. **CPU.** t3a.medium sustains 20% of each vCPU and banks up to 576 credits for bursts such as
   releases, migrations and the logins before 09:00. Logins are the most expensive request (one
   scrypt hash each). The baseline handles about 6 a second; peak need is under 1. A login flood is
   a security problem for the edge, not a reason to scale: Cloudflare's free plan includes one
   rate-limiting rule, enough for `/api/auth/login`. In standard credit mode, a rebuilt server starts
   with no credits.
4. **Database connections.** Each environment opens up to 44 of PostgreSQL's 100: 2 colours × 2 api
   × `DB_POOL_MAX` 10, plus 2 per worker. This matters only at step 3.
5. **Disk.** 30 GB holds the OS, two colours of images (about 300 MB backend and 90 MB web each),
   rotated logs, the database and its WAL. Growing a gp3 volume is done online and costs 0.096 USD
   per GB-month.

Availability does not depend on load. The single server is a single point of failure: a host
failure costs minutes, and an availability-zone outage costs hours. Over about 239 office hours a
month, the 99.5% SLO allows about 72 minutes of total outage. One rebuild within the 30-minute RTO
uses almost half of that. The self-healing step below makes that rebuild automatic; step 3 removes
the single point of failure.

## When to move, and to what

| Step | Move when | Change | Total a month, 24/7 |
|---|---|---|---|
| 1, now | | One t3a.medium: instance 34.46 USD, public IPv4 3.65 USD, 30 GB gp3 2.88 USD, S3 backups | about 41 USD |
| 1, self-healing | A recovery had to wait for a person: the server failed its instance status check, or its availability zone went down. EC2's default recovery covers only a failed host, in the same zone | An Auto Scaling group of exactly one server across both subnets. It replaces a server that fails its EC2 status checks or loses its zone, through the same path as `make cloud-up`: restore from S3, then deploy. The new server attaches an Elastic IP at boot (its role may call `ec2:AssociateAddress` on that address only), so the DNS records stay right. A replacement loses up to 5 minutes of bookings and takes as long as a cloud-up | about 41 USD: the Elastic IP replaces the public IPv4 at the same price |
| 1, resized | Available memory under 15% at peak; peak traffic above half the measured capacity; or the CPU credit balance (`CPUCreditBalance` in CloudWatch) falls through office hours on 5 working days in a row | t3a.large (2 vCPU, 8 GB), then t3a.xlarge (4 vCPU, 16 GB). A stop and start of a few minutes, in a maintenance window | about 75 USD, then about 144 USD |
| Notifications | A message in the dead-letter list after an HTTP 429 from Telegram (`roombook_notifications_total{result="dead"}`) | App change: the worker paces messages to Telegram's limits and honours `retry_after`, or sends one reminder per time slot instead of one per booking | no extra cost |
| 2 | Database care takes more than an hour a month, or the RPO must be near zero | Production's PostgreSQL moves to RDS: db.t4g.micro, Single-AZ, 20 GB gp3, in the VPC's two subnets. `DATABASE_SSL_CA` already verifies its certificate | about 62 USD |
| 3 | An office-hours outage costs more than this step (about 120 USD a month), or server faults spend the error budget twice in a quarter | The Auto Scaling group grows to two servers, one per availability zone, behind an ALB, whose health checks also catch an app that stops answering. RDS Multi-AZ. Redis moves to ElastiCache (Valkey, primary and replica), because the queue and the login limit must be shared. At `DB_POOL_MAX` 10 the two servers would open about 90 connections, near a micro instance's limit, so it drops to 5 | about 180 USD |
| 4 | Several teams or services, or load that changes by the hour | Containers on ECS or EKS | about 240 USD and up |

Step 3 adds the second server (41 USD), the ALB with its two public addresses (about 29 USD), RDS
Multi-AZ (22 USD) and ElastiCache (28 USD).

## Not planned

- **Scaling out on load.** The load is flat and known (office hours), and peak traffic is about
  250 times below what one server served in the local test, so scaling policies would never fire.
  Scaling out also needs the database and Redis off the server first (steps 2 and 3). The Auto
  Scaling group exists only to replace a failed server.
- **A second region.** A regional outage is accepted; the backups live in the same region.
- **Kubernetes** before step 4.

## How it is checked

- The load test runs against staging outside office hours, with production running. It records the
  highest rate within the SLO, p95 at that rate, the first resource to saturate, and memory per
  container, in the table above.
- Each trigger comes from a signal in the monitoring: request rate and latency
  (`roombook_http_request_duration_seconds`), host memory and disk, dead letters
  (`roombook_notifications_total`), and the CPU credit balance in CloudWatch.
