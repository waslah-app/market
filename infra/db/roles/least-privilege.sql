-- least-privilege.sql — migrator/owner role vs least-privilege runtime role (CLM-0779).
--
-- Architecture rule: the migrator (owner) role runs DDL; the runtime role the
-- services connect with is DML only — no CREATE, no TRUNCATE, no trigger
-- disabling, no RLS bypass, no superuser-only settings.
--
--   MIGRATION_DATABASE_URL  → wasla_migrator   (db:migrate / db:migrate:runtime only)
--   DATABASE_URL            → wasla_runtime    (the long-running service)
--
-- Preconditions (done by whoever provisions the database, out of band):
--   * both roles exist with LOGIN and a password set through a channel that never
--     puts the password in a process argument, a log or a dump;
--   * this file runs once per database, as a superuser (ALTER ROLE ... NOSUPERUSER
--     etc. needs one). It contains no password and no environment-specific name.
--
-- It is idempotent: running it again changes nothing.
--
-- Proven on real PostgreSQL in CI by scripts/container/verify-image-migrations.sh
-- (job image-supply-chain): the migrations run from the CI-built image as
-- wasla_migrator, then wasla_runtime is refused CREATE TABLE, CREATE INDEX,
-- ALTER/DROP TABLE, TRUNCATE, DISABLE TRIGGER, DISABLE ROW LEVEL SECURITY,
-- CREATE SCHEMA/FUNCTION/TEMP TABLE and SET session_replication_role, while it
-- holds SELECT/INSERT/UPDATE/DELETE on every migrated table.
--
-- Not covered here: production. Applying this to any real database is an owner
-- decision and a separate operational change.

-- Role attributes: neither role is privileged; the runtime role does not inherit.
ALTER ROLE wasla_migrator NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER ROLE wasla_runtime  NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;

-- Database: nobody by default (this also removes TEMP from PUBLIC). The migrator
-- may CREATE (schemas such as drizzle's bookkeeping schema, trusted extensions
-- such as pg_trgm); the runtime role may only connect.
DO $$
BEGIN
  EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
  EXECUTE format('GRANT CONNECT, CREATE ON DATABASE %I TO wasla_migrator', current_database());
  EXECUTE format('GRANT CONNECT ON DATABASE %I TO wasla_runtime', current_database());
END
$$;

-- Schema: the migrator owns it (DDL); the runtime role may only use it.
REVOKE ALL ON SCHEMA public FROM PUBLIC;
ALTER SCHEMA public OWNER TO wasla_migrator;
GRANT USAGE ON SCHEMA public TO wasla_runtime;

-- Everything the migrator creates later is DML-only for the runtime role.
-- (No TRUNCATE, no TRIGGER, no REFERENCES; ownership stays with the migrator, so
-- ALTER/DROP/DISABLE TRIGGER/DISABLE RLS stay impossible for the runtime role.)
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO wasla_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO wasla_runtime;

-- Objects that already exist (a database migrated before this file ran).
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO wasla_runtime;
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO wasla_runtime;
