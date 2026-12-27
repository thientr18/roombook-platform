# ADR 6: RDS PostgreSQL, Multi-AZ

Status: accepted, December 2026

## Context

Bookings are the only data that must not be lost, and the database must survive the loss of a zone.

## Decision

RDS PostgreSQL 18 on `db.t4g.micro`, Multi-AZ, with a database and a role per environment. A standby in the other zone confirms every write and takes over in 1 to 2 minutes under the same endpoint.

## Options rejected

| Option | Why not |
| --- | --- |
| PostgreSQL in a container with pgBackRest | Up to 5 minutes of bookings lost and a restore by hand; failover would be ours to build and watch |
| Aurora | Its strengths, read replicas and fast storage growth, are for loads far above this one |
| A replica we run ourselves | The hard part is deciding when to fail over, and that is what RDS sells |

## Consequences

- Backups, point-in-time restore and minor versions come with it. `make cloud-down` leaves a final snapshot and `make cloud-up` restores it.
- `make cloud-down` counts the rows of every table, and `make cloud-up` fails when the restored database lacks one.
- Deleted rows come back from a copy that RDS builds as of the second before (`make restore-point`), while people go on working. The database itself is never replaced by the copy: that would undo everybody's bookings since then.
- During a failover, database calls fail for 1 to 2 minutes. A host that disappears without closing its connections would have kept the frozen app waiting for about 15 minutes, so the containers give up on a silent connection after about 13 seconds (`tcp_retries2` in `deploy/compose.yaml`).
- About 80 connections: pool sizes matter ([scaling.md](../scaling.md)).

## What would change it

At peak: connections above 80% of the limit, CPU above 60%, or freeable memory under 100 MB. Then `db.t4g.small`.
