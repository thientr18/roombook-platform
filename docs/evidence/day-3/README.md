# Day 3: servers that configure themselves, and releases

Goal: a plain Ubuntu becomes a RoomBook server without anybody, `make release` brings a release to both servers without a failed request, and a broken release never reaches a visitor.

## Measured on AWS

| What | How | Result |
| --- | --- | --- |
| Launch to first traffic, for one server | `make evidence` | 200 s and 199 s, for two servers that started together on an empty database; cloud-init took 173 s and 180 s of that |
| Both environments on one server, idle | `make evidence` | 9 containers, all healthy: 0.9 of 3.8 GB of memory, 3.9 of 29 GB of disk |
| A release on both servers | `time make release env=production` | 51 s. With the smoke test, and visitors all the time: [day 4](../day-4/README.md) |
| Rollback: the same with the tag before it | `time make release env=production tag=<the release before>` | 55 s |
| Requests during a release | k6, five new visitors a second, started by `scripts/release.sh` | 1142 to staging and 799 to production, none failed |
| The visitor's address in the api log, not Cloudflare's | `make evidence`: 16 requests to staging, counted in the logs | All 16, 8 on each server |
| A commit in `ansible/` replaces both servers while the site answers | `aws autoscaling describe-instance-refreshes --auto-scaling-group-name roombook` | _the next session on AWS_ |

## Rehearsed without AWS

Three Ubuntu 24.04 containers with systemd, 4 CPUs together, started with the rendered cloud-init file. PostgreSQL and Valkey stood in for RDS and ElastiCache (TLS and passwords on), moto for the AWS API, Caddy for the load balancer (health check every 2 seconds). Visitors requested the page, its script and the api through the load balancer the whole time.

| What | Result |
| --- | --- |
| Two servers boot at once on an empty database | Both ready; one created each database, the other waited for it and found it |
| A release on both servers | 68 s; 38,994 requests, none failed, the slowest 303 ms |
| A release that crashes at start | Refused by both servers after 29 s; 15,789 requests, none failed |
| The switch fails on the second server only (read-only file system) | Both back on the previous release; 39,610 requests, none failed |
| A third server boots in the middle of a release | The release waits for it, then runs on all three; 183,879 requests, none failed |
| Log in, open the schedule on a laptop and a phone screen | The browser blocks nothing: no error from the Content-Security-Policy |

`ansible/tests/server.sh`, the `server` job of `ci.yml`, repeats the single-server part for every pull request. On GitHub's runner it takes 4 minutes and a half; the first run there sent 112,200 requests, none failed, and went back to the previous release in 10 s.

## Found while building it

| Problem | How it showed | Fix |
| --- | --- | --- |
| `caddy reload` drops requests | 159 failed requests in 33 reloads with 20 connections open | Caddy reads the live colour from a file on every request; a release replaces the file |
| Both upstreams of a page could be the same colour | 4 of 69,900 requests got a 404 for their script. Caddy evaluates `map` again at every use, so a switch in the middle of a request changed it | `vars` reads the file once for each request: 80,000 requests across 1,610 switches, none failed |
| A missing script was cached for a year | Nginx added `immutable` to every answer under `/assets/`, also to a 404 | `no-store` on a 404 |
| The first boot installed 500 MB of Ansible modules nobody uses | `ansible-core` recommends the `ansible` package | `APT::Install-Recommends "false"` |
| A first session that fails halfway would have locked the servers out of an empty database | Its final snapshot exists, but has no databases in it | The servers may create them until both environments have answered once |

## Screenshots to add

- [ ] The run of `release.yml` with both image digests in its summary
- [ ] Both packages in GitHub's registry, public
- [ ] `make release env=staging` with the output of both servers
- [ ] The page footer of staging and production: commit and colour
- [ ] The activity history of the Auto Scaling group: launched, waiting for its first boot, in service
