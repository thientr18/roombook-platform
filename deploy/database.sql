-- The first build of all: one environment's role and database, made by the RDS admin user.
-- From then on both travel in every snapshot (docs/adr/0006-database.md).
--
--   psql --set name=roombook_staging, with the role's password in NEW_ROLE_PASSWORD
--
-- Safe to run again, and on two servers at once.
\getenv password NEW_ROLE_PASSWORD
SELECT pg_advisory_lock(7351002) \g /dev/null

SELECT format('CREATE ROLE %I LOGIN', :'name')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'name') \gexec
ALTER ROLE :"name" LOGIN PASSWORD :'password';

-- Not even the RDS admin is a superuser: it can hand a database to a role only as its member.
GRANT :"name" TO CURRENT_USER;
SELECT format('CREATE DATABASE %I OWNER %I', :'name', :'name')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'name') \gexec
-- Any role may connect to a new database. This closes it to the other environment.
REVOKE ALL ON DATABASE :"name" FROM PUBLIC;
REVOKE :"name" FROM CURRENT_USER;
