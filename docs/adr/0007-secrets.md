# ADR 7: Parameter Store for the app secrets

Status: accepted, December 2026

## Context

Each environment has five secrets. They must not be in Git, in the Terraform state, in a plan or in a file on a server.

## Decision

SSM Parameter Store, SecureString, one folder per environment. Terraform creates the names with write-only values; people type the values (`make param-set`) or let a script generate them. RDS keeps its admin password in Secrets Manager and rotates it.

## Options rejected

| Option | Why not |
| --- | --- |
| Secrets Manager for everything | 0.40 USD a month per secret for a rotation the app does not support |
| SOPS files in Git | A key to look after, and every old secret stays in the history |
| `.env` files on the servers | Unencrypted, and lost with every rebuild |

## Consequences

- Access is an IAM question, and some defaults are wider than they look: `AmazonSSMManagedInstanceCore` reads every parameter, and `GetParametersByPath` ignores denies below the path it is asked for. Both are closed with explicit denies in `infra/terraform/foundation/`.
- Refreshing a parameter reads its value, so pull request plans run without a refresh ([ADR 13](0013-ci-permissions.md)).
- A container gets its secrets as environment variables when it is created. Docker keeps them with the container, on the server's encrypted disk, where only root reads them.
- A changed secret takes effect at the next release; the same release again is enough ([ADR 4](0004-releases.md)).

## What would change it

A secret that must rotate on a schedule.
