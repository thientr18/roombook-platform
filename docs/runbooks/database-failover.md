# Database failover

**You notice:** `/api/readyz` answers 503 with `database: fail`, and the page opens but shows no rooms. The servers stay in service, because the load balancer asks `/healthz`, which does not look at the database.

RDS does this by itself: it promotes the standby in the other zone under the same address. AWS says 60 to 120 seconds. No confirmed booking is lost, because the standby has confirmed every write.

1. Is it a failover, and is it over?

   ```bash
   aws rds describe-events --source-type db-instance --source-identifier roombook --duration 60 --query 'Events[].[Date,Message]' --output text
   ```

   Look for `Multi-AZ instance failover started` and `completed`. The zone that `describe-db-instances` shows can be several minutes behind.

2. Does it work again?

   ```bash
   curl -s https://rooms.tran-thien.id.vn/api/readyz
   ```

3. **It is `completed`, but `/api/readyz` still fails after another minute.** The api closes a silent connection after about 13 seconds and opens a new one, so this should not happen. On each server (`make session id=<instance id>`):

   ```bash
   sudo docker ps --format '{{.Names}}' | grep -E 'api|worker' | xargs -n 1 sudo docker logs --since 5m 2>&1 | grep '"level":50' | tail
   sudo docker ps --format '{{.Names}}' | grep -E 'production.*(api|worker)' | xargs sudo docker restart
   ```

   One server after the other, so that one always serves.

4. **There is no failover event.** Then the database is up and something between it and the servers is not. `aws rds describe-db-instances --db-instance-identifier roombook --query 'DBInstances[0].DBInstanceStatus'` says `stopped` after the nightly stop: `make cloud-up`. After a password change: [rotate-secrets.md](rotate-secrets.md).

**Afterwards:** reminders that were due in between are sent late, not lost: the worker looks for them every minute.

A failover of Valkey is shorter and quieter. Logins fail for some seconds, bookings go on. A notice that could not be queued is lost, and the api log says `could not queue notification`.
