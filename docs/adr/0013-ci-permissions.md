# ADR 13: What CI may do on AWS

Status: accepted, December 2026

## Context

GitHub Actions plans, applies and deploys. A pull request runs code nobody has reviewed yet, and Terraform must be able to create IAM roles, which usually means being able to become administrator.

## Decision

No stored AWS key: every job gets a short-lived role through OIDC, and each role trusts one event, branch or environment of this repository. Where a role can change something, it also trusts only one workflow file, as it is on `main`.

| Role | Trusts | Can |
| --- | --- | --- |
| `gha-plan` | pull requests | Read, but no secret and no audit log |
| `gha-plan-main` | `infra.yml` on `main` | Read, and save a plan |
| `gha-apply` | `infra.yml` on `main`, in the `infra` environment, after approval | Change everything but identities outside the project and its own guards |
| `gha-deploy-staging`, `gha-deploy-production` | `release.yml` on `main`, in that environment; production after approval | Send that environment's deploy document, which runs `deploy.sh <env> <tag> <step>` and nothing else |

- **The approved plan is the applied plan.** `main` saves the plan file in the state bucket, and its checksum travels through the workflow. The apply job runs that file or fails.
- **A permissions boundary on every `roombook-*` role.** A role without it cannot be created or given a policy, and no role can change the boundary, the GitHub roles or the audit trail. Those change from the laptop only.
- **Plans use a Cloudflare token that only reads.**

## Options rejected

| Option | Why not |
| --- | --- |
| One role with administrator rights | A bad merge, or a stolen workflow run, owns the account |
| Plan again at apply time | What gets applied is not what was approved |
| The plan as a workflow artifact | In a public repository, any signed-in GitHub user can download it, and a plan file holds values its text hides |
| `AWS-RunShellScript` for deploys | Any command as root, on both environments |
| A separate AWS account per environment | The stronger answer, and the next step for a company; too much for one shared pair of servers |

## Consequences

- Approvals exist only while the repository is public (or on GitHub Enterprise): required reviewers are not enforced on private repositories on Free, Pro and Team.
- A pull request plan compares code and state, not AWS. Drift shows in the plan on `main`.
- A change to the GitHub roles needs `make foundation-apply` after the merge.
- The apply role is still strong: it can delete the database and read the secrets. The approval and the snapshots are what stand behind it.

## What would change it

A second engineer: then nobody approves their own run. Production data: then separate accounts.
