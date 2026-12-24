# ADR 10: Staging shares the servers

Status: accepted, December 2026

## Context

Every release goes through staging first. A second full environment would nearly double the bill.

## Decision

Staging runs on the same two servers and the same RDS instance as production, with its own Compose project, database, role, Valkey node, secrets, deploy role and deploy document.

## Options rejected

| Option | Why not |
| --- | --- |
| A second set of servers and databases | About 125 USD a month more, 24/7 |
| No staging | The first place a bad release shows would be production |

## Consequences

- Staging cannot read production's data, and the staging deploy job cannot deploy to production ([ADR 13](0013-ci-permissions.md)).
- CPU, memory and database connections are shared. Container limits and pool sizes contain a runaway staging, they do not isolate it.
- The servers' IAM role reads the secrets of both environments, so root on a server is root in both.

## What would change it

A compliance rule, real customer data, or a staging incident that slows production. Then separate AWS accounts, not only separate servers.
