# Changelog

Changes to the RoomBook application in `backend/` and `frontend/`. The platform around it (containers, pipelines, infrastructure) is described in its own pull requests and ADRs.
Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions: [Semantic Versioning](https://semver.org/).

## [1.1.0] - 2026-12-19

What the platform needs from the application, made before the application code freeze at the tag `app-v1.1.0`. The HTTP API and the database schema are unchanged.

### Added

- `APP_ENV` (`development`, `test`, `staging`, `production`) and `DEPLOY_SLOT` (`blue`, `green` or unset). `GET /api/version` also returns `environment` and `slot`.
- Metric `roombook_build_info{version, commit, environment, slot}`, always 1, on the api and the worker.
- Request IDs: the `X-Request-Id` a reverse proxy sends is kept, or a UUID is created. It is returned on every response, logged as `reqId` on the access log line and on error log lines, and returned as `requestId` in a 500 answer.
- Web app: a "Staging" or "Development" badge in the top bar outside production; the footer shows the version, the build and the blue/green slot.
- `DATABASE_SSL_CA`: a PEM bundle to verify the database server's certificate against, for example the RDS bundle.

### Changed

- Notifications from staging and development start with `[staging]` or `[development]`. Production messages are unchanged.
- `DATABASE_SSL=true` now verifies the server's certificate and host name. **Upgrade note:** with RDS, also set `DATABASE_SSL_CA` to the AWS bundle, or the programs cannot connect. `DATABASE_SSL=no-verify` keeps the old behaviour for debugging.
- `backend/.env.example` shows `APP_ENV=development`.
- `.gitattributes` keeps every text file on LF line endings, also in Windows checkouts.

### Security

- `seed --demo` refuses to run when `APP_ENV=production`, so the demo accounts and their published password never reach production.
- TLS to PostgreSQL can no longer be intercepted by a man in the middle (see `DATABASE_SSL` above).

## [1.0.0]

The application as the development team handed it over.

[1.1.0]: ../../compare/app-v1.0.0...app-v1.1.0
[1.0.0]: ../../tree/app-v1.0.0
