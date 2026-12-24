# ADR 1: Two EC2 servers in two zones, not Kubernetes

Status: accepted, December 2026

## Context

One app for 250 people in office hours, about 1 request a second at peak ([scaling.md](../scaling.md)). The SLO is 99.5% of requests over 30 days, which leaves about 72 minutes of failure in a month's office hours. One engineer runs it.

## Decision

An Auto Scaling group of two `t3a.medium` servers, one per availability zone, running Docker Compose behind an Application Load Balancer. PostgreSQL and Valkey are managed services. About 198 USD a month if it ran 24/7.

The second server is there for availability, not for load: one server carries everything alone.

## Options rejected

| Option | Why not |
| --- | --- |
| One EC2 server, databases in containers (about 41 USD) | A lost host or zone means a rebuild and a restore, about 30 minutes each: close to half of a month's error budget |
| One VPS (24 USD) | The same, and without IAM roles SSH keys and stored credentials come back |
| EKS (about 350 USD) | The control plane and the NAT gateways cost 159 USD a month and solve nothing this app has |
| ECS Fargate | Removes the servers to patch, but blue/green, one-off migrations and two environments on one budget become more services to configure. The closest alternative |

## Consequences

- The loss of a server, the database host or a zone needs nobody.
- We patch the operating system ourselves: unattended upgrades, and a new image at every `make cloud-up`.
- Both environments share the servers ([ADR 10](0010-staging.md)).

## What would change it

Several teams or services, or load that changes by the hour: then containers on ECS or EKS. A business that accepts an hour of outage: then one server.
