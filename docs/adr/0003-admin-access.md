# ADR 3: Session Manager instead of SSH

Status: accepted, December 2026

## Context

Someone needs a shell on a server now and then. SSH means an open port, keys to hand out and take back, and no record of who did what.

## Decision

AWS Systems Manager Session Manager (`make session`). No server has an SSH key or an inbound rule for port 22. Every session belongs to an IAM identity, and closes after 20 idle minutes.

## Options rejected

| Option | Why not |
| --- | --- |
| SSH with keys, open to the office address | A key is a long-lived secret on a laptop, and office addresses change |
| A bastion host | One more server to patch, and still SSH |
| Tailscale | Good, but a second identity system beside IAM, and an agent with network access to everything |

## Consequences

- CloudTrail records who opened a session, and S3 keeps what was typed and shown ([ADR 14](0014-audit-trail.md)).
- What is typed is in the log, so a secret must never be typed into a shell.
- If the SSM agent does not start, there is no way in: replace the server.

## What would change it

Servers outside AWS, or tools that need plain SSH.
