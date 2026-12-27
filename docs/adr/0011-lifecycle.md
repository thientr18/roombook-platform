# ADR 11: Built for each session, destroyed after it

Status: accepted, December 2026

## Context

This is a portfolio project with real AWS prices: 198 USD a month if left on.

## Decision

`make cloud-up` builds everything from code and restores the last database snapshot; `make cloud-down` takes a snapshot, destroys everything and checks that nothing is left that bills by the hour. What must survive (state, roles, secrets, audit logs) is a separate Terraform stack, `foundation/`.

## Options rejected

| Option | Why not |
| --- | --- |
| Always on | 198 USD a month |
| Stop instead of destroy | The load balancer and Valkey cannot be stopped and cost about 2.4 USD a day |

## Consequences

- About 0.27 USD an hour, and a full rebuild and restore are rehearsed every session.
- `make cloud-up` takes about 22 minutes, most of it RDS and ElastiCache.
- A forgotten session is limited by the stops at 23:00 and 03:00 and the budget alert.

## What would change it

Real users. The same code then simply stays up.
