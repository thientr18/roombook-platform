# Architecture decision records

Why RoomBook is built the way it is: for each decision the options that lost, what it costs us, and what would change it. Prices are on-demand in Singapore, December 2026.

| ADR | Decision |
| --- | --- |
| 1 | [Two EC2 servers in two zones, not Kubernetes](0001-hosting.md) |
| 2 | [x86 AMD servers](0002-cpu.md) |
| 3 | [Session Manager instead of SSH](0003-admin-access.md) |
| 4 | [Releases are blue/green on each server, and servers are replaced, not changed](0004-releases.md) |
| 5 | [Cloudflare in front of a load balancer that trusts only this zone](0005-edge.md) |
| 6 | [RDS PostgreSQL, Multi-AZ](0006-database.md) |
| 7 | [Parameter Store for the app secrets](0007-secrets.md) |
| 8 | Monitoring: Grafana Cloud (to be written with the dashboards) |
| 9 | [Servers run only images that release.yml on main has signed](0009-supply-chain.md) |
| 10 | [Staging shares the servers](0010-staging.md) |
| 11 | [Built for each session, destroyed after it](0011-lifecycle.md) |
| 12 | [ElastiCache Valkey, node-based](0012-cache.md) |
| 13 | [What CI may do on AWS](0013-ci-permissions.md) |
| 14 | [CloudTrail and shell logs in S3](0014-audit-trail.md) |
