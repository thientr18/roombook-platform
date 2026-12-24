# ADR 14: CloudTrail and shell logs in S3

Status: accepted, December 2026

## Context

After an incident, the first question is who did what. The AWS event history answers it for 90 days, management calls only, and not what was typed in a shell.

## Decision

One CloudTrail trail for all regions, with log file validation, that also records every write to the Terraform state. Session Manager logs each shell, and deploys send their full output, to the same bucket. Logs are kept for a year. No `roombook-*` role can delete them, change the bucket or stop the trail; the servers can only add logs.

## Options rejected

| Option | Why not |
| --- | --- |
| Event history only | 90 days, and no data events |
| CloudWatch Logs | Searchable at once, but paid by the GB for logs nobody watches live |
| S3 Object Lock | Also stops an administrator, and a mistake with it cannot be undone for a year. Worth it once somebody other than the administrator relies on the logs |

## Consequences

- The first copy of management events is free; the rest is cents a month.
- An administrator can still delete the logs. The trail records that call, but the record is in the same bucket.
- A shell log is uploaded when the session ends, so it is lost if the server dies during the session.
- Run Command has no setting that forces the upload: `release.yml` must name the bucket in every deploy.

## What would change it

A compliance rule or a second administrator: then a separate log account with Object Lock.
