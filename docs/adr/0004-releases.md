# ADR 4: Releases are blue/green on each server, and servers are replaced, not changed

Status: accepted, December 2026

## Context

Two servers behind a load balancer run staging and production. A release must not cost a visitor a request, a broken one must not reach anybody, and going back must take seconds. The servers' own configuration changes less often, and must never differ between the two.

## Decision

**A release is one commit of `main`**: the images tagged with it, and its `deploy/` folder with the Compose file, the settings and the script. They go out together and come back together.

**Each environment has two colours on each server.** `make release` starts the release in the idle colour of every server and tests it there. Only when all of them are ready does the traffic move, one server after the other. Then the public address has to answer with the new release and pass a smoke test, or every server goes back.

**The switch is a file, not a reload.** Caddy reads the live colour from `/etc/roombook/active/<environment>` on every request.

**A server is built once.** The launch template names one commit of `ansible/`. A change there makes a new template version, and the Auto Scaling group replaces the servers one at a time. A new one takes traffic only after it runs the current releases.

## Options rejected

| Option | Why not |
| --- | --- |
| Restart the containers in place | The new version meets visitors before anyone has tested it there |
| A target group for each colour | The deploy role could change the load balancer. And with load balancer health checks on, one unhealthy target group is enough for the group to replace a server, so an idle colour could take a live one down |
| A new server for every release | About 4 minutes a server to change three containers |
| `caddy reload` to switch | It closes idle connections while the load balancer still uses them: 159 failed requests in 33 reloads, none in 1,610 switches of the file |
| Ansible on running servers (`ansible-pull` on a timer) | Each server is the sum of all its runs, and a mistake reaches both at once |
| An image baked with Packer | Boots faster, but it is one more pipeline and an image to rebuild for every Ubuntu patch |

## Consequences

- For a moment one server has the new release and the other still the old one. Both have the files of both, so an open page always finds its scripts.
- The old release still serves while the migration runs, so a migration may only add. Removing something takes two releases.
- The previous release keeps running: it costs about 80 MB of memory for each environment and server, and going back is a switch. Its worker is stopped, so no notification goes out twice.
- A changed secret needs `make release` with the same tag. It is a new release, tested like any other.
- A change in `ansible/` takes about 10 minutes to reach both servers, and a fix made by hand is lost with its server.

## What would change it

Many services, or many releases a day: then an orchestrator does this (ECS, EKS). Servers that have to boot in seconds: then a baked image.
