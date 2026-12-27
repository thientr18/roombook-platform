# Rotate the database passwords and `JWT_SECRET`

**When:** somebody may have seen one, a person with access leaves, or for practice. Staging first.

## The password of an environment's database role

```bash
make rotate what=database env=staging
make rotate what=database env=production
```

It saves a random password in Parameter Store, gives it to the role in PostgreSQL, and releases the version that runs already, so that new containers start with it: blue/green, one server after the other.

**What people notice:** connections that are open keep working. The old containers cannot open new ones from the change until the switch, about a minute, so a few requests may fail when many people come at once. The release counts them. Outside office hours nobody notices.

If it breaks off, run it again. The server signs in with one of the last passwords, which Parameter Store keeps as earlier versions. If the database takes none of them, Parameter Store gets the old value back and nothing changes for RoomBook.

Without any failed request it would take two roles that own the tables together and take turns. For a change once a year outside office hours that is not worth it.

## `JWT_SECRET`

```bash
make rotate what=jwt env=production
```

Everybody has to log in again, also whoever had a stolen token: that is the point. While the two servers switch, a login from one may not count on the other, for a few seconds.

## Check

```bash
curl -s https://rooms.tran-thien.id.vn/api/readyz   # the new password works
make params                                         # nothing is unset
```

The release before this one still runs in the other colour, but with the old secret. After a new database password it is no longer a way back: to go back to an older version, `make release` with its tag, which starts it with today's secrets.

## The others

| Secret | How |
| --- | --- |
| The RDS admin user | Nothing to do: RDS keeps it in Secrets Manager and changes it every seven days. Nobody uses it after the first build |
| Valkey's tokens | New in every session (`make cloud-down`, `make cloud-up`) |
| Telegram's token | `/revoke` at BotFather, `make param-set name=/roombook/production/telegram-bot-token`, then `make release env=production tag=<the release that runs>` |
| Cloudflare's tokens | Roll it in the Cloudflare dashboard, then `make param-set name=/roombook/operator/cloudflare-api-token` |
