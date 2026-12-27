# Restore from a snapshot

Every `make cloud-up` does this: it creates the database from the newest final snapshot and compares the rows of every table with the count of the last `make cloud-down`. This page is for when that goes wrong.

**You notice:** `the database is not what the last cloud-down left in roombook-final-...`, with both counts. The environment is up. Tell people not to book yet: whatever you go back to will not have it.

1. **What is there?**

   ```bash
   aws rds describe-db-snapshots --snapshot-type manual --query 'sort_by(DBSnapshots,&SnapshotCreateTime)[].[DBSnapshotIdentifier,SnapshotCreateTime,Status]' --output text
   aws ssm get-parameter --name /roombook/operator/row-counts --query Parameter.Value --output text
   ```

   The three newest are kept. The count belongs to the snapshot that it names.

2. **More rows than counted** is no loss. Somebody has inserted rows with an old date, by hand. Nothing to restore.

3. **Fewer rows, and they were there after `make cloud-up`:** something has deleted them in this session. [Point-in-time restore](point-in-time-restore.md).

4. **Fewer rows from the start:** go back to an older snapshot. `make cloud-up` takes the newest one, so the newer ones have to go, and you lose what was booked after the one you choose. Keep a copy of each under a name that does not start with `roombook-final-`:

   ```bash
   make cloud-down        # takes one more snapshot, of the incomplete database
   aws rds copy-db-snapshot --source-db-snapshot-identifier roombook-final-<newer> --target-db-snapshot-identifier roombook-kept-<newer>
   aws rds wait db-snapshot-available --db-snapshot-identifier roombook-kept-<newer>
   aws rds delete-db-snapshot --db-snapshot-identifier roombook-final-<newer>
   make cloud-up
   ```

   `make cloud-down` deletes all but the three newest. If the one you need is the oldest of three, copy it to a `roombook-kept-` name first.

5. Delete the `roombook-kept-` snapshots when you no longer need them: `make cost-check` lists them.

`nobody counted the rows` is only a warning: the last `make cloud-down` ran without a server, after the nightly stop for example. Look at the schedule yourself.
