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
--     and REASSIGN OWNED ... need one). It contains no password and no
--     environment-specific name.
--
-- This file must hold for a role that already exists and is already dirty, not
-- only for a role created a moment ago: `db:migrate:runtime` reuses whatever
-- `wasla_runtime` it finds. A plain GRANT cannot remove a privilege that is
-- already there, and it cannot remove ownership at all, so the file repairs the
-- three escalation paths in order and then refuses to finish if any survived:
--
--   1. ownership    — REASSIGN OWNED moves every object the runtime role owns to
--                     the migrator. REVOKE never cures ownership.
--   2. membership   — every role granted to the runtime role is revoked.
--                     NOINHERIT blocks automatic use of a membership but does
--                     NOT block SET ROLE, so the membership itself must go.
--   3. privileges   — direct grants on the database, on schemas, on tables
--                     (including column-level grants in pg_attribute.attacl),
--                     on sequences and the migrator's default privileges are
--                     revoked first and re-granted at the minimum afterwards.
--
-- Step 4 is an assertion, not a comment: after the repairs, the file re-reads the
-- catalogs as `wasla_runtime` and raises an exception naming every surviving
-- problem. If some grant path this file cannot safely undo remains, the setup
-- fails closed instead of reporting success over a privileged role.
--
-- It is idempotent: running it again changes nothing.
--
-- Proven on real PostgreSQL in CI by scripts/container/verify-image-migrations.sh
-- (job image-supply-chain) in two states: (a) a clean role — migrations run from
-- the CI-built image as wasla_migrator, then wasla_runtime is refused CREATE
-- TABLE, CREATE INDEX, ALTER/DROP TABLE, TRUNCATE, DISABLE TRIGGER, DISABLE ROW
-- LEVEL SECURITY, CREATE SCHEMA/FUNCTION/TEMP TABLE, SET session_replication_role
-- and DDL on sequences, while it holds SELECT/INSERT/UPDATE/DELETE; and (b) a
-- deliberately contaminated pre-existing role — owned table/sequence/schema, a
-- membership in a stronger role, and excess database/schema/table/column/sequence
-- grants — which scripts/container/verify-runtime-role-hardening.sh requires this
-- file to clean and then re-measure.
--
-- Declared limit: function EXECUTE privileges are not audited here. The runtime
-- role's ability to call a function it was granted directly is out of scope for
-- this file; the DDL reach of such a function is a property of the function, not
-- of this grant model.
--
-- Not covered here: production. Applying this to any real database is an owner
-- decision and a separate operational change.

-- 0. Role attributes: neither role is privileged; the runtime role does not inherit.
ALTER ROLE wasla_migrator NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER ROLE wasla_runtime  NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;

-- 1. Ownership first — REVOKE cannot cure it.
REASSIGN OWNED BY wasla_runtime TO wasla_migrator;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_database d JOIN pg_roles r ON r.oid = d.datdba
     WHERE d.datname = current_database() AND r.rolname = 'wasla_runtime'
  ) THEN
    EXECUTE format('ALTER DATABASE %I OWNER TO wasla_migrator', current_database());
  END IF;
END
$$;

-- 2. Role memberships: the runtime role needs none, whoever granted them.
DO $$
DECLARE
  granted record;
BEGIN
  FOR granted IN
    SELECT g.rolname
      FROM pg_auth_members m
      JOIN pg_roles g ON g.oid = m.roleid
      JOIN pg_roles u ON u.oid = m.member
     WHERE u.rolname = 'wasla_runtime'
  LOOP
    EXECUTE format('REVOKE %I FROM wasla_runtime', granted.rolname);
  END LOOP;
END
$$;

-- 3. Database: nobody by default (this also removes TEMP from PUBLIC). The migrator
-- may CREATE (schemas such as drizzle's bookkeeping schema, trusted extensions
-- such as pg_trgm); the runtime role may only connect, and keeps no leftover
-- CREATE/TEMP of its own.
DO $$
BEGIN
  EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
  EXECUTE format('REVOKE ALL ON DATABASE %I FROM wasla_runtime', current_database());
  EXECUTE format('GRANT CONNECT, CREATE ON DATABASE %I TO wasla_migrator', current_database());
  EXECUTE format('GRANT CONNECT ON DATABASE %I TO wasla_runtime', current_database());
END
$$;

-- 4. Schema: the migrator owns it (DDL); the runtime role may only use it.
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM wasla_runtime;
ALTER SCHEMA public OWNER TO wasla_migrator;
GRANT USAGE ON SCHEMA public TO wasla_runtime;

-- Any other schema the runtime role was granted something on is leftover state:
-- it only ever needs `public`. CREATE and USAGE both go, so a stray CREATE on a
-- second schema cannot become a DDL path.
DO $$
DECLARE
  s record;
BEGIN
  FOR s IN
    SELECT n.nspname FROM pg_namespace n
     WHERE n.nspname NOT LIKE 'pg\_%'
       AND n.nspname <> 'information_schema'
       AND n.nspname <> 'public'
  LOOP
    EXECUTE format('REVOKE ALL ON SCHEMA %I FROM wasla_runtime', s.nspname);
  END LOOP;
END
$$;

-- 5. Existing objects: revoke everything the runtime role was granted, then grant
-- back the minimum. Order matters — a later GRANT cannot remove TRUNCATE,
-- TRIGGER or REFERENCES that were already there. Ownership stays with the
-- migrator, so ALTER/DROP/DISABLE TRIGGER/DISABLE RLS stay impossible.
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM wasla_runtime;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM wasla_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES    IN SCHEMA public TO wasla_runtime;
GRANT USAGE, SELECT, UPDATE          ON ALL SEQUENCES IN SCHEMA public TO wasla_runtime;

-- Column-level grants survive a table-level REVOKE (PostgreSQL keeps them in
-- pg_attribute.attacl). The runtime role needs none: the table-level grant above
-- already covers the DML it is allowed, so any column grant is excess.
DO $$
DECLARE
  c record;
BEGIN
  FOR c IN
    SELECT n.nspname, cl.relname, a.attname, p.privilege_type
      FROM pg_attribute a
      JOIN pg_class cl ON cl.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = cl.relnamespace
      CROSS JOIN LATERAL aclexplode(a.attacl) p
      JOIN pg_roles g ON g.oid = p.grantee
     WHERE a.attacl IS NOT NULL
       AND g.rolname = 'wasla_runtime'
       AND n.nspname NOT LIKE 'pg\_%'
       AND n.nspname <> 'information_schema'
  LOOP
    EXECUTE format('REVOKE %s (%I) ON TABLE %I.%I FROM wasla_runtime',
                   c.privilege_type, c.attname, c.nspname, c.relname);
  END LOOP;
END
$$;

-- Objects outside `public`: the runtime role gets nothing there, so any grant it
-- holds is revoked rather than re-granted.
DO $$
DECLARE
  t record;
BEGIN
  FOR t IN
    SELECT n.nspname, cl.relname, cl.relkind
      FROM pg_class cl
      JOIN pg_namespace n ON n.oid = cl.relnamespace
     WHERE cl.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
       AND n.nspname NOT LIKE 'pg\_%'
       AND n.nspname <> 'information_schema'
       AND n.nspname <> 'public'
  LOOP
    IF t.relkind = 'S' THEN
      EXECUTE format('REVOKE ALL ON SEQUENCE %I.%I FROM wasla_runtime', t.nspname, t.relname);
    ELSE
      EXECUTE format('REVOKE ALL ON TABLE %I.%I FROM wasla_runtime', t.nspname, t.relname);
    END IF;
  END LOOP;
END
$$;

-- 6. Everything the migrator creates later is DML-only for the runtime role.
-- (No TRUNCATE, no TRIGGER, no REFERENCES; ownership stays with the migrator.)
-- Revoke first: a default privilege granted earlier would otherwise survive the
-- GRANT below and hand the runtime role DDL on every future table.
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  REVOKE ALL ON TABLES FROM wasla_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  REVOKE ALL ON SEQUENCES FROM wasla_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  REVOKE ALL ON FUNCTIONS FROM wasla_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  REVOKE ALL ON TYPES FROM wasla_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO wasla_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO wasla_runtime;

-- 7. Assertion: re-read the catalogs and fail closed if anything survived. This is
-- what makes the repairs above verifiable instead of merely intended; a grant path
-- outside this file fails the setup instead of passing silently.
DO $$
DECLARE
  rt oid;
  problems text[] := ARRAY[]::text[];
  x record;
BEGIN
  SELECT oid INTO rt FROM pg_roles WHERE rolname = 'wasla_runtime';
  IF rt IS NULL THEN
    RAISE EXCEPTION 'least-privilege: role wasla_runtime does not exist; provision it first (this file only narrows an existing role)';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_roles
     WHERE oid = rt
       AND (rolsuper OR rolbypassrls OR rolcreaterole OR rolcreatedb OR rolreplication)
  ) THEN
    problems := problems || 'role still carries a privileged attribute'::text;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_auth_members WHERE member = rt) THEN
    problems := problems || 'role is still a member of another role (SET ROLE path)'::text;
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_class WHERE relowner = rt AND relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
  ) THEN
    problems := problems || 'role still owns a table, view or sequence'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspowner = rt) THEN
    problems := problems || 'role still owns a schema'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc WHERE proowner = rt) THEN
    problems := problems || 'role still owns a function'::text;
  END IF;

  IF has_database_privilege(rt, current_database(), 'CREATE') THEN
    problems := problems || 'role can still CREATE in the database'::text;
  END IF;
  IF has_database_privilege(rt, current_database(), 'TEMP') THEN
    problems := problems || 'role can still create TEMP objects'::text;
  END IF;
  IF NOT has_database_privilege(rt, current_database(), 'CONNECT') THEN
    problems := problems || 'role can no longer CONNECT (the minimum was lost)'::text;
  END IF;

  FOR x IN
    SELECT n.nspname
      FROM pg_namespace n
     WHERE n.nspname NOT LIKE 'pg\_%'
       AND n.nspname <> 'information_schema'
       AND has_schema_privilege(rt, n.oid, 'CREATE')
  LOOP
    problems := problems || format('role can still CREATE in schema %s', x.nspname);
  END LOOP;

  FOR x IN
    SELECT p.privilege_type
      FROM pg_database d
      CROSS JOIN LATERAL aclexplode(d.datacl) p
     WHERE d.datname = current_database()
       AND p.grantee = rt
       AND p.privilege_type <> 'CONNECT'
  LOOP
    problems := problems || format('database grant %s survived', x.privilege_type);
  END LOOP;

  FOR x IN
    SELECT n.nspname, p.privilege_type
      FROM pg_namespace n
      CROSS JOIN LATERAL aclexplode(n.nspacl) p
     WHERE p.grantee = rt
       AND NOT (n.nspname = 'public' AND p.privilege_type = 'USAGE')
  LOOP
    problems := problems || format('schema grant %s on %s survived', x.privilege_type, x.nspname);
  END LOOP;

  FOR x IN
    SELECT n.nspname, c.relname, p.privilege_type
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      CROSS JOIN LATERAL aclexplode(c.relacl) p
     WHERE p.grantee = rt
       AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
       AND NOT (
         (c.relkind = 'S' AND p.privilege_type IN ('USAGE', 'SELECT', 'UPDATE'))
         OR (c.relkind <> 'S' AND p.privilege_type IN ('SELECT', 'INSERT', 'UPDATE', 'DELETE'))
       )
  LOOP
    problems := problems || format('%s.%s: grant %s survived', x.nspname, x.relname, x.privilege_type);
  END LOOP;

  FOR x IN
    SELECT n.nspname, c.relname, a.attname, p.privilege_type
      FROM pg_attribute a
      JOIN pg_class c ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      CROSS JOIN LATERAL aclexplode(a.attacl) p
     WHERE a.attacl IS NOT NULL
       AND p.grantee = rt
  LOOP
    problems := problems || format('%s.%s(%s): column grant %s survived',
                                   x.nspname, x.relname, x.attname, x.privilege_type);
  END LOOP;

  FOR x IN
    SELECT d.defaclobjtype, p.privilege_type
      FROM pg_default_acl d
      CROSS JOIN LATERAL aclexplode(d.defaclacl) p
     WHERE p.grantee = rt
       AND NOT (
         (d.defaclobjtype = 'r' AND p.privilege_type IN ('SELECT', 'INSERT', 'UPDATE', 'DELETE'))
         OR (d.defaclobjtype = 'S' AND p.privilege_type IN ('USAGE', 'SELECT', 'UPDATE'))
       )
  LOOP
    problems := problems || format('default privilege %s on object type %s survived',
                                   x.privilege_type, x.defaclobjtype);
  END LOOP;

  IF array_length(problems, 1) > 0 THEN
    RAISE EXCEPTION 'least-privilege: wasla_runtime is not clean after setup: %',
                    array_to_string(problems, '; ')
      USING HINT = 'A grant path outside this file still gives the runtime role more than DML on public. Fix that grant; do not widen this file.';
  END IF;
END
$$;
