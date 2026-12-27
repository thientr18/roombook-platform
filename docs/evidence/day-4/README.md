# Day 4: a merge reaches staging by itself, and production after one approval

Goal: nobody copies a tag or runs a command between a merge and production, and a bad release never reaches users.

## Measured on AWS

December 27, 2026: [#16](https://github.com/thientr18/roombook-platform/pull/16) merged while both servers ran the release before it, and k6 sent five new visitors a second through Cloudflare during each change ([the run](https://github.com/thientr18/roombook-platform/actions/runs/51983493765)).

| Time after the merge | What happened |
| --- | --- |
| 0:06 | Both images are being built |
| 1:34 | Scanned, pushed and signed, with their SBOMs |
| 1:54 | Both servers verify the signatures and start the release beside the live one |
| 2:31 | The traffic goes to it, one server after the other |
| **3:11** | Staging runs it on both servers and has passed the smoke test. **1142 requests, none failed**, the slowest took 1.8 s |
| 3:35 | Approved |
| **4:51** | Production runs it on both servers. **799 requests, none failed**, the slowest took 1.3 s |

The goal was 15 minutes. Nobody ran a command.

| What | How | Result |
| --- | --- | --- |
| Rollback | `time make release env=production tag=<the release before>` | **55 s** for both servers, and 51 s forward again. Without the smoke test and the visitors: no Docker was running on the laptop |
| An image that nobody has signed | `make session`, then `sudo /opt/roombook/deploy.sh staging sha-340a241d8ee2ef77ad620bffb0156f8d03fab639`: Day 3's release, from before the signatures | Refused: "no signatures found", then "has no signature of release.yml on main for this commit" |
| Both servers replaced by a change of their configuration | The `infra` run of a change in `ansible/`, approved while the visitors kept coming | _the next session on AWS_ |

## Every failure, on purpose

| Failure | How to cause it | What has to happen | What happened |
| --- | --- | --- | --- |
| A test fails | A pull request that deletes the line `save "$previous"` in `scripts/release.sh` | `repo checks` is red: the next server would start with the broken release. Merging is blocked | December 26, 2026, [#13](https://github.com/thientr18/roombook-platform/pull/13): "FAIL a release that fails on a server that boots during it is taken back everywhere". Merging was blocked |
| A CRITICAL vulnerability that has a fix | A pull request that deletes `RUN apk upgrade --no-cache` in `frontend/Dockerfile` | `image (frontend)` is red: on December 25, 2026 the base image had 1 CRITICAL and 32 HIGH ones. `release.yml` has the same gate before the push | The same pull request, red as well. The other six required checks were green |
| The api cannot start | `make param-set name=/roombook/staging/jwt-secret`, type `too-short`, then `make release env=staging` | Both servers refuse it and show why: "must be at least 32 characters". Staging never stops | December 27, 2026: refused with that message, by one server after 8 s and by the other after 15 s. "sha-2165410… is removed again, green still serves" |
| It fails after the switch | In staging, log in as the admin and close every room. Then the next release | The smoke test finds no room to book, and both servers go back | [This run](https://github.com/thientr18/roombook-platform/actions/runs/51986580435): "✗ there are rooms". Both servers were back 18 s later; 1143 requests, none failed. Nobody was asked about production |
| It fails on one server only | `make session`, then `sudo chattr +i /etc/roombook/active/staging`: this server cannot switch any more. Then the next release | The other server goes back too. If this one was first, the other one never started | [This run](https://github.com/thientr18/roombook-platform/actions/runs/51987343150): one server had the new release live, the other one said "Operation not permitted". Both were back 19 s later; 743 requests, none failed |

Afterwards: for the secret, set it to `unset`, then `make params-generate` and `make release env=staging`; open the rooms again; `sudo chattr -i /etc/roombook/active/staging`.

## One failure that nobody planned

On December 25, 2026 the laptop fell asleep 13 minutes into the first `make cloud-up`, and woke up a day later. The AWS login had expired and Terraform stopped halfway: a load balancer, a database and two caches had run for a day, about 4 USD, for nobody. The nightly stop is there for exactly that, but did not exist yet.

The state had been saved, and RDS had finished the database that Terraform had given up on. `scripts/tf.sh platform untaint aws_db_instance.main` and another `make cloud-up` completed the environment in 279 s.

| Gap | Fix ([#11](https://github.com/thientr18/roombook-platform/pull/11)) |
| --- | --- |
| The nightly stop referred to the database, so Terraform created it after the database | It only names the database, and exists before the first hour is paid for |
| A cache that the broken-off run had built would have been kept, with a password that nobody knows any more | `make cloud-up` builds again what such a run left half done |
| With the login gone, Terraform cannot save its state and writes `errored.tfstate`. The next run would not know what it had built | No command runs before that file is pushed, and the error says how |

## Rehearsed without AWS

Two Ubuntu 24.04 containers with systemd, configured by the playbook, behind a Caddy with HTTPS for both names. PostgreSQL, Valkey and moto as on [day 3](../day-3/README.md), a stand-in for Run Command, and a test CA instead of Sigstore. `scripts/release.sh` ran as `release.yml` runs it, and k6 sent five new visitors a second through the public address the whole time.

| What | Result | Requests of the visitors |
| --- | --- | --- |
| A release to staging | Live on both servers and smoke-tested after 28 s | 387, none failed |
| The same release to production | After 27 s | 384, none failed |
| The api cannot start | Refused by both servers after 7 s | 93, none failed |
| The api dies on the second server while the first one switches | The first one goes back; on the second one it never went live | 510, none failed |
| It fails on the first server once it is live | Back after 4 s; the second server never started | 285, 12 failed |
| It fails on the second server once it is live | Both back after 10 s | 513, 15 failed |
| Everything answers, but nobody can book | Only the smoke test notices; both back after 10 s | 522, none failed |
| An unsigned release | `release.sh` stops before any server hears of it; `deploy.sh` on a server refuses it as well | |
| An older run of the workflow, started again | Refused: "staging has sha-…, which is newer" | |
| Rollback of production by hand | 24 s, smoke test included | |
| No servers | Saved for the next `make cloud-up`; production is not asked | |

A release that fails only once it is live costs what one server answers in about five seconds, which is how long it gets to prove itself. That is the price of blue/green without a canary.

**Signing, for real:** a [test run on GitHub](https://github.com/thientr18/roombook-platform/actions/runs/51732870816) signed both images and their SBOMs with keyless cosign, in a registry on the runner. `verify.sh` found the signatures and refused them, because another workflow on another branch had made them. `ansible/tests/server.sh` repeats that part with a test CA for every pull request: not signed, signed on a branch, signed for another commit.

`scripts/release.test.sh` plays every path through the script on two made-up servers in a few seconds, also for every pull request.

## Found while building it

| Problem | How it showed | Fix |
| --- | --- | --- |
| A release that had died while it waited for its turn got the traffic | 16 of 420 requests failed in the rehearsal | `activate` tests it once more right before the switch |
| Testing a dead release took the live one down | 7 of 555 requests got a 503 from a healthy release. With `fail_duration`, Caddy remembers a failure under the name in the Caddyfile, `roombook-staging-{vars.live}-api-1`, and that is the same for both colours | No `fail_duration`: every request tries both copies |
| A smoke test that breaks off halfway passes | k6 exits with 0 when the script throws | The script counts its own end, and a threshold asks for that count |
| A tag that was moved to another signed image | `cosign verify` was content with any image of the workflow | `--certificate-github-workflow-sha`: the signature has to be for the commit that is released |
| An environment without a reviewer asks nobody. GitHub creates one like that when a workflow names it first | Documentation of GitHub Environments | The production job looks for the approval of its own run and stops without one |
| The plan on a pull request failed, although it waited for the state lock | [#13](https://github.com/thientr18/roombook-platform/pull/13): the run on `main` let go of the lock between Terraform's two requests, and Terraform does not try again after that | Nobody applies that plan, so it takes no lock any more, and its role cannot write one |
| The `server` check was red twice in an hour | `Data limit exceeded`: Amazon's public registry gives an address 500 GB a month, and GitHub's runners share theirs | The test takes the same image, by its digest, from Docker Hub, which does not count GitHub's runners. The servers stay with Amazon, which does not count servers inside AWS |
| The first release after a merge stopped at `docker push`: GitHub's registry did not know a layer that it had just taken | [The run](https://github.com/thientr18/roombook-platform/actions/runs/51980881134) of [#15](https://github.com/thientr18/roombook-platform/pull/15): `unknown blob`. Nothing was released, and no server heard of it | The push and both signatures are tried up to three times |
| A failed release called a server "not started" that was still at work | The api that cannot start, above: the script gave up on the second server 7 s before that one had an answer | Run Command calls a command failed as soon as one server has failed. `release.sh` now waits for all that have started, and shows what each of them says |
| Any workflow on `main` could use the role that plans the infrastructure, once `release.yml` had a token too | Review of the trust policies | The roles also check `job_workflow_ref` |

## Screenshots

| File | What it shows |
| --- | --- |
| [release-run.png](release-run.png) | [#16](https://github.com/thientr18/roombook-platform/pull/16) from the merge to production |
| [pull-request-blocked.png](pull-request-blocked.png) | [#13](https://github.com/thientr18/roombook-platform/pull/13) cannot be merged. Two of its four red checks are the mistakes that were made on purpose; the lock and the `server` check above were the others |
