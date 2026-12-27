# Day 5: failover and data safety

Goal: no confirmed booking is lost when a server, the database host or a whole zone fails, and a data mistake is undone in under 30 minutes.

## Measured on AWS

_The next session on AWS. Each command prints its own result._

| What | How | Goal | Result |
| --- | --- | --- | --- |
| The database fails over while people book | `make drill what=database` | Bookings work again within 2 minutes, none confirmed is lost | |
| Production's Valkey fails over | `make drill what=cache` | No booking fails | |
| 20 bookings deleted, and back by a point-in-time restore | `make drill what=mistake` | Under 30 minutes | |
| The rows of every table after a restore from the final snapshot | `make cloud-down`, then `make cloud-up` | The same numbers | |
| A new database password, under visitors | `make rotate what=database env=staging` | A few failed requests at most | |

| Target | Goal | Measured |
| --- | --- | --- |
| RPO when the database host fails | 0 | |
| RPO for a data mistake | Nothing from before the mistake | |
| RTO for a data mistake | 30 minutes | |

## Rehearsed without AWS

December 27, 2026, on the stack of `make up` with a real PostgreSQL, Valkey and k6. A stand-in for the AWS CLI killed the container and started it again; it says nothing about how long AWS takes.

| What | Seen by k6 |
| --- | --- |
| PostgreSQL gone for 15 s | Pages: 71 requests, none failed. Schedule: 21 of 141 failed. Bookings: 3 of 17 failed, and worked again after 12 s. 14 confirmed, none lost |
| Valkey gone for 8 s | Bookings and schedule: none of 137 failed. Logins: 4 of 31 failed. 3 notices could not be queued, and the api log says so |

`scripts/data.test.sh` runs the row counts, the restore and the new passwords against a real PostgreSQL for every pull request.

## Found while building it

| Problem | How it showed | Fix |
| --- | --- | --- |
| A database host that disappears without closing its connections stops the whole site, long after the standby has taken over | Packets of the open connections dropped, new connections possible: `/api/readyz` had no answer in 40 s, when the test ended. The app sets no time limit on a query, and Linux sends again for about 15 minutes. `/healthz` stays green, so no server is replaced | `net.ipv4.tcp_retries2=5` in the containers: the same test answers again after 13 s. No change in the app, which is frozen |
| Counting the rows needs a moment when nobody writes, and people book until the end | Bookings come in between the count and the final snapshot | Count what was a minute old at that time. RoomBook never deletes a row, so the number stays true however much is added |
| A new database password cannot be tried before the database has it | The release tests itself against the database | The server signs in with the password before, from the history of Parameter Store, and changes it itself. No password is an argument of a command, which AWS would keep |
| A restored copy that is left behind would block `make cloud-down` | It uses the subnets that Terraform deletes | `make cloud-down` deletes the copy first |

## Not done

The copy of the backups in a second region with a vault lock, a Plus item of the plan. A final snapshot can still be deleted by whoever is admin of the account.
