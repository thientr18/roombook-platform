# Point-in-time restore: somebody deleted bookings

**You notice:** people say that their bookings are gone. RoomBook itself never deletes a row, it only marks a booking as cancelled. So rows are missing after a command in the database or a bad migration.

Goal: back in under 30 minutes. RDS can go back to any second of this session, up to about five minutes ago. For an earlier session: [snapshot-restore.md](snapshot-restore.md).

1. **Stop the cause.** End the session or the script that deletes. If it was a release, go back to the one before.
2. **Find a time when the rows were still there.** Ask who noticed what and when. A minute too early does no harm: only rows that are missing now come back.
3. **Bring them back**, with your time zone in the time:

   ```bash
   make restore-point env=production time=2026-12-28T10:41:00+07:00
   ```

   RDS builds a copy, `roombook-restore`, as the database was then. This takes most of the time. The command then lists how many users, rooms and bookings are missing, asks for `yes`, puts them back and deletes the copy. People go on working meanwhile.

4. **Read the last lines.** `not put back, something else has taken its place` names a booking whose room was booked again since. The database refuses two bookings at the same time, so call one of the two people.

If the laptop sleeps or the login ends, run the same command again: it goes on with the copy that is there.

**Rows were changed, not deleted.** The command finds nothing, because it compares by ID, and deletes the copy. Build one by hand with the `aws rds restore-db-instance-to-point-in-time` of [`scripts/restore.sh`](../../scripts/restore.sh), under another name, and compare with `psql` from a server. Do not point RoomBook at the copy: every booking since then would be gone.

`make cloud-down` deletes a copy that was left behind. Until then it costs about 0.03 USD an hour, and the nightly stop does not stop it.
