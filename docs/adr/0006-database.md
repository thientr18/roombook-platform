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
- During a failover, database calls fail for 1 to 2 minutes.
- About 80 connections: pool sizes matter ([scaling.md](../scaling.md)).

## What would change it

At peak: connections above 80% of the limit, CPU above 60%, or freeable memory under 100 MB. Then `db.t4g.small`.
