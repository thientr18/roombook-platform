# ADR 12: ElastiCache Valkey, node-based

Status: accepted, December 2026

## Context

Two servers must share one login counter and one notification queue, and losing a zone must not lose the queue.

## Decision

ElastiCache for Valkey with cluster mode disabled: a primary and a replica in two zones for production, one node for staging.

## Options rejected

| Option | Why not |
| --- | --- |
| Valkey in a container on each server | Two counters and two queues that do not know of each other |
| ElastiCache Serverless | Needs a cluster-mode client, which the frozen app does not have |
| Redis OSS on ElastiCache | The same for this app, and 20% more expensive |

## Consequences

- Failover takes a few seconds. Replication is asynchronous, so a notice queued in the last moment can be lost; bookings are in PostgreSQL.
- Every session starts with empty caches.

## What would change it

A queue whose messages must never be lost: then SQS.
