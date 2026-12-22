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
--   4. PUBLIC       — every role is a member of PUBLIC, so a privilege granted to
--                     PUBLIC is one the runtime role really holds. Schema USAGE
--                     outside `public`, tables, views, sequences, column grants in
--                     other schemas and the migrator's default privileges are
--                     revoked from PUBLIC too, and the assertion measures effective
--                     privilege with has_*_privilege, which sees a PUBLIC path a
--                     grantee-oid scan would miss.
--
-- Step 4 is an assertion, not a comment: after the repairs, the file re-reads the
-- catalogs as `wasla_runtime` and raises an exception naming every surviving
-- problem. If some grant path this file cannot safely undo remains, the setup
-- fails closed instead of reporting success over a privileged role.
--
-- It is idempotent: running it again changes nothing. That is measured, not
-- asserted: the gate applies this file twice in a row and requires both runs and
-- the probe after them to pass.
--
-- Atomicity belongs to the caller: sent as one statement string (as
-- scripts/container/pg-probe.mjs sql-file does) PostgreSQL applies it in a single
-- transaction. A client that splits the file and submits statements one by one
-- gets no such guarantee, and this file does not claim one.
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
-- Functions — SECURITY DEFINER is the escalation path no table grant covers.
-- PostgreSQL grants EXECUTE on a new function to PUBLIC by default and every role is
-- a member of PUBLIC, so a SECURITY DEFINER function the migrator created is
-- callable by the runtime role and runs with the *migrator's* privileges. That is
-- DDL reach through a grant that names no table. Measured, not assumed: on
-- PostgreSQL 18, a pre-existing SECURITY DEFINER function left the runtime role able
-- to DROP TABLE a table it did not own while every table, schema and sequence check
-- in this file reported success.
--
-- Scope is SECURITY DEFINER on purpose, not every function. A SECURITY INVOKER
-- function runs with the caller's own privileges, so being able to execute it grants
-- the runtime role nothing it did not already hold — and some are required: the
-- search migration installs `pg_trgm`, which places 31 invoker functions in `public`
-- that the runtime role must keep calling (`similarity()` and friends). Measured on
-- PostgreSQL 18: all 31 are invoker functions and all 31 stay executable. A blanket
-- REVOKE on ALL ROUTINES would break the product and would be a false reading of the
-- risk. So EXECUTE is revoked only where the definer's privileges would be borrowed,
-- from PUBLIC and from the runtime role, and it is granted back only to what
-- ALLOWED_FUNCTIONS names. The list is empty deliberately: this schema defines no
-- SECURITY DEFINER function, and a trigger fires without any EXECUTE on its
-- function (the privilege is checked when the trigger is created, not when it fires).
--
-- Scope: `public` only, the same scope the table and sequence rules use. Outside
-- `public` the runtime role has no schema USAGE — section 4 removes it and the
-- assertion measures it — so a function there is not reachable even when PUBLIC
-- holds EXECUTE on it.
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
-- it only ever needs `public`. CREATE and USAGE both go for the role, and any
-- PUBLIC grant is revoked too: every role is a member of PUBLIC, so USAGE through
-- PUBLIC is still effective access outside the declared scope even when no grant
-- names the runtime role.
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
    EXECUTE format('REVOKE ALL ON SCHEMA %I FROM PUBLIC', s.nspname);
  END LOOP;
END
$$;

-- 5. Existing objects: revoke everything the runtime role was granted, then grant
-- back the minimum. Order matters — a later GRANT cannot remove TRUNCATE,
-- TRIGGER or REFERENCES that were already there. Ownership stays with the
-- migrator, so ALTER/DROP/DISABLE TRIGGER/DISABLE RLS stay impossible.
-- PUBLIC is revoked as well, and not merely for tidiness: every role is a member of
-- PUBLIC, so a privilege granted to PUBLIC is a privilege the runtime role really
-- holds. Revoking the role alone would leave TRUNCATE or TRIGGER reachable through
-- the PUBLIC path.
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM wasla_runtime;
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM wasla_runtime;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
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
    SELECT n.nspname, cl.relname, a.attname, p.privilege_type,
           (p.grantee = 0) AS is_public
      FROM pg_attribute a
      JOIN pg_class cl ON cl.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = cl.relnamespace
      CROSS JOIN LATERAL aclexplode(a.attacl) p
      LEFT JOIN pg_roles g ON g.oid = p.grantee
     WHERE a.attacl IS NOT NULL
       AND (g.rolname = 'wasla_runtime' OR p.grantee = 0)
       AND n.nspname NOT LIKE 'pg\_%'
       AND n.nspname <> 'information_schema'
  LOOP
    -- grantee 0 is PUBLIC; every role holds what PUBLIC holds, the runtime role included.
    EXECUTE format('REVOKE %s (%I) ON TABLE %I.%I FROM %s',
                   c.privilege_type, c.attname, c.nspname, c.relname,
                   CASE WHEN c.is_public THEN 'PUBLIC' ELSE 'wasla_runtime' END);
  END LOOP;
END
$$;

-- 5ب. SECURITY DEFINER functions in public. EXECUTE is a privilege like any other,
-- and PostgreSQL grants it to PUBLIC by default — so this is not abstract hardening.
-- A SECURITY DEFINER function the migrator created before this file ran is callable
-- by the runtime role through that PUBLIC grant, and it executes with the migrator's
-- rights: measured on PostgreSQL 18, the runtime role dropped a table it did not own
-- this way while every check above passed. Only definer functions are revoked, for
-- the reason in the header: an invoker function borrows nothing, and `pg_trgm`'s 31
-- invoker functions in `public` are required. Both grant paths go, because revoking
-- the role alone leaves the PUBLIC path effective.
DO $$
DECLARE
  -- Empty on purpose. A SECURITY DEFINER function the runtime role must execute is a
  -- reviewed widening of this model: add its exact 'schema.name(argtypes)' here and
  -- to the allowlist in the assertion below, where the same list is what keeps the
  -- setup from failing on it.
  allowed_functions text[] := ARRAY[]::text[];
  fn record;
BEGIN
  FOR fn IN
    SELECT n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) AS args
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.prosecdef
       AND p.prokind IN ('f', 'p')
  LOOP
    -- ON ROUTINE, not ON FUNCTION: the loop selects prokind 'f' and 'p', and
    -- PostgreSQL refuses `REVOKE ... ON FUNCTION` on a procedure ("... is not a
    -- function"), which aborted the whole setup on any database holding a SECURITY
    -- DEFINER procedure (measured on PostgreSQL 17, CLM-0830). ROUTINE (PG 11+)
    -- names a function or a procedure, so both kinds are revoked by the same line.
    EXECUTE format('REVOKE ALL ON ROUTINE %I.%I(%s) FROM PUBLIC',
                   fn.nspname, fn.proname, fn.args);
    EXECUTE format('REVOKE ALL ON ROUTINE %I.%I(%s) FROM wasla_runtime',
                   fn.nspname, fn.proname, fn.args);
  END LOOP;

  -- The allowlist is granted back after the revokes, so a reviewed exception is not
  -- clipped by the sweep. Naming a function that does not exist fails the setup
  -- closed here rather than passing as an inert line.
  FOR fn IN
    SELECT name FROM unnest(allowed_functions) AS t(name)
  LOOP
    EXECUTE format('GRANT EXECUTE ON ROUTINE %s TO wasla_runtime', fn.name);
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
      EXECUTE format('REVOKE ALL ON SEQUENCE %I.%I FROM PUBLIC', t.nspname, t.relname);
    ELSE
      EXECUTE format('REVOKE ALL ON TABLE %I.%I FROM wasla_runtime', t.nspname, t.relname);
      EXECUTE format('REVOKE ALL ON TABLE %I.%I FROM PUBLIC', t.nspname, t.relname);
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
-- Same reason as the table revokes above: a default privilege for PUBLIC hands the
-- runtime role the privilege on every table the migrator creates from now on.
--
-- Scope: the migrator's defaults for schema `public` plus its global defaults
-- (`defaclnamespace = 0`). Both apply to objects created in `public`: a global
-- default is not overridden by a schema-specific REVOKE, it is combined with it,
-- so cleaning only `IN SCHEMA public` would leave the global path alive. Defaults
-- the migrator declares for other schemas are outside this file's scope: the
-- runtime role has no USAGE there (section 4 removed it), so they cannot become an
-- effective privilege for it. The assertion below measures exactly this scope.
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator
  REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator
  REVOKE ALL ON SEQUENCES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator
  REVOKE ALL ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator
  REVOKE ALL ON TYPES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  REVOKE ALL ON SEQUENCES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  REVOKE ALL ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  REVOKE ALL ON TYPES FROM PUBLIC;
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
  -- Keep in step with the grant loop in section 5ب: this is the same allowlist, and
  -- the assertion rejects every function the runtime role can execute that is not
  -- named here. A function added to one list and not the other fails the setup.
  allowed_functions text[] := ARRAY[]::text[];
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

  -- USAGE is not DDL, but outside `public` it is still outside the declared
  -- privilege model. Effective privilege catches both a direct grant and a PUBLIC
  -- grant, which a scan naming only wasla_runtime would miss.
  FOR x IN
    SELECT n.nspname
      FROM pg_namespace n
     WHERE n.nspname NOT LIKE 'pg\_%'
       AND n.nspname <> 'information_schema'
       AND n.nspname <> 'public'
       AND has_schema_privilege(rt, n.oid, 'USAGE')
  LOOP
    problems := problems || format('effective schema USAGE on %s survived outside public', x.nspname);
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

  -- Effective, not catalog-entry: has_table_privilege answers for the role as it can
  -- really act, so it catches a PUBLIC grant (every role is a member of PUBLIC) and
  -- any other indirect path a grantee-oid scan alone would miss.
  FOR x IN
    SELECT n.nspname, c.relname, v.priv
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      CROSS JOIN (VALUES ('TRUNCATE'), ('TRIGGER'), ('REFERENCES')) AS v(priv)
     WHERE c.relkind IN ('r', 'p')
       AND n.nspname NOT LIKE 'pg\_%'
       AND n.nspname <> 'information_schema'
       AND has_table_privilege(rt, c.oid, v.priv)
  LOOP
    problems := problems || format('effective %s on %s.%s survived (granted to PUBLIC or through another role)',
                                   x.priv, x.nspname, x.relname);
  END LOOP;

  -- Column privileges are separate from the table's ACL; a PUBLIC column grant is
  -- equally effective, and REFERENCES there is excess in any case.
  FOR x IN
    SELECT n.nspname, c.relname, a.attname
      FROM pg_attribute a
      JOIN pg_class c ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relkind IN ('r', 'p')
       AND a.attnum > 0
       AND NOT a.attisdropped
       AND n.nspname = 'public'
       AND has_column_privilege(rt, a.attrelid, a.attnum, 'REFERENCES')
  LOOP
    problems := problems || format('effective column REFERENCES on %s.%s(%s) survived',
                                   x.nspname, x.relname, x.attname);
  END LOOP;

  -- Function EXECUTE, on SECURITY DEFINER functions only. Measured with
  -- has_function_privilege, so the PUBLIC default grant is caught — the path that
  -- actually existed, and the one a scan of grants naming the role would miss.
  -- An invoker function is not a finding here: it borrows no privilege, so being
  -- executable is not excess, and `pg_trgm`'s invoker functions must stay callable.
  FOR x IN
    SELECT format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) AS signature
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.prosecdef
       AND p.prokind IN ('f', 'p')
       AND has_function_privilege(rt, p.oid, 'EXECUTE')
       AND NOT (format('%I.%I(%s)', n.nspname, p.proname,
                       pg_get_function_identity_arguments(p.oid)) = ANY (allowed_functions))
  LOOP
    problems := problems || format(
      'effective EXECUTE on SECURITY DEFINER function %s survived (it runs with the owner''s privileges, including DDL)',
      x.signature);
  END LOOP;

  -- Sequences carry no privilege that would be excess for the role — USAGE, SELECT
  -- and UPDATE are all intended — so effective privilege cannot separate a PUBLIC
  -- grant from the intended one. The catalog can: any ACL entry for PUBLIC on a
  -- sequence is configuration this file meant to remove, and it is exactly what a
  -- probe reading only the role's own entries would miss.
  FOR x IN
    SELECT n.nspname, c.relname, p.privilege_type
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      CROSS JOIN LATERAL aclexplode(c.relacl) p
     WHERE c.relkind = 'S'
       AND p.grantee = 0
       AND n.nspname NOT LIKE 'pg\_%'
       AND n.nspname <> 'information_schema'
  LOOP
    problems := problems || format('sequence %s.%s still grants %s to PUBLIC',
                                   x.nspname, x.relname, x.privilege_type);
  END LOOP;

  -- PUBLIC defaults are checked for the same scope they are cleaned in: the
  -- migrator's global defaults and its defaults for `public`. A default owned by
  -- another role, or one the migrator declares for a schema the runtime role
  -- cannot use, is not a privilege this file can turn into runtime access, so
  -- failing on it would be a false positive outside the policy.
  FOR x IN
    SELECT d.defaclobjtype, p.privilege_type,
           COALESCE(n.nspname, '<global>') AS scope_name
      FROM pg_default_acl d
      JOIN pg_roles dr ON dr.oid = d.defaclrole
      LEFT JOIN pg_namespace n ON n.oid = d.defaclnamespace
      CROSS JOIN LATERAL aclexplode(d.defaclacl) p
     WHERE p.grantee = 0
       AND dr.rolname = 'wasla_migrator'
       AND (d.defaclnamespace = 0 OR n.nspname = 'public')
  LOOP
    problems := problems || format('default privilege %s on object type %s survived for PUBLIC (scope %s)',
                                   x.privilege_type, x.defaclobjtype, x.scope_name);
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
