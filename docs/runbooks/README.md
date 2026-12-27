# Runbooks

What to do when something is wrong. Each one starts with how you notice it.

| What happened | Runbook | Practise it with |
| --- | --- | --- |
| Database calls fail for a minute or two, then work again | [Database failover](database-failover.md) | `make drill what=database` |
| Rows were deleted, by a person or by a bad migration | [Point-in-time restore](point-in-time-restore.md) | `make drill what=mistake` |
| `make cloud-up` says that the restored database is not complete | [Restore from a snapshot](snapshot-restore.md) | every `make cloud-up` |
| A password or a key may be known to somebody else | [Rotate the database passwords and `JWT_SECRET`](rotate-secrets.md) | `make rotate what=database env=staging` |

A bad release needs none of these: `make release env=production tag=sha-<commit>` goes back to the one before ([Releases](../cloud.md#releases)).

All commands run on the laptop, after `aws login --profile roombook`.
