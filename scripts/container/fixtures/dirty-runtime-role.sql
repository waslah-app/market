-- dirty-runtime-role.sql — a pre-existing, deliberately contaminated wasla_runtime.
--
-- Applied by scripts/container/verify-runtime-role-hardening.sh, as the database
-- superuser, to a throwaway database before infra/db/roles/least-privilege.sql
-- runs there. It reproduces the state a real deployment drifts into: the role was
-- created earlier, kept grants from before the migrator/runtime split, owns objects
-- a runtime role must never own, and is a member of a stronger role.
--
-- Every defect here is one the reviewer of #75 named as uncovered, so the harness
-- can require the probe to report it and require least-privilege.sql to remove it.
-- The file is idempotent: re-running it leaves the same contaminated state.
--
-- This is a test fixture for a throwaway database. It grants, on purpose, the
-- privileges the architecture forbids; it is never applied to production.

-- Objects a migrated database already has, owned by the migrator, with the DML a
-- service legitimately uses — so the harness also proves the cleanup keeps the
-- privileges it is supposed to keep.
CREATE TABLE IF NOT EXISTS public.role_probe_table (id integer PRIMARY KEY, note text);
CREATE SEQUENCE IF NOT EXISTS public.role_probe_seq;
ALTER TABLE public.role_probe_table OWNER TO wasla_migrator;
ALTER SEQUENCE public.role_probe_seq OWNER TO wasla_migrator;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.role_probe_table TO wasla_runtime;
GRANT USAGE, SELECT, UPDATE ON SEQUENCE public.role_probe_seq TO wasla_runtime;

-- 1. Database-level excess: CREATE (DDL in any schema it can use) and TEMP.
DO $$
BEGIN
  EXECUTE format('GRANT CREATE, TEMP ON DATABASE %I TO wasla_runtime', current_database());
END
$$;

-- 2. Schema-level excess: CREATE on public is the DDL path into every table.
GRANT CREATE ON SCHEMA public TO wasla_runtime;

-- 3. Table-level excess: TRUNCATE, TRIGGER and REFERENCES are exactly what the
--    runtime role must never hold.
GRANT TRUNCATE, TRIGGER, REFERENCES ON public.role_probe_table TO wasla_runtime;

-- 4. Column-level excess: a table-level REVOKE does not remove this one.
GRANT REFERENCES (note) ON public.role_probe_table TO wasla_runtime;

-- 5. Ownership: a table and a sequence the runtime role must not own. Ownership is
--    not a grant, so GRANT/REVOKE alone can never fix this.
CREATE TABLE IF NOT EXISTS public.role_probe_owned (id integer);
CREATE SEQUENCE IF NOT EXISTS public.role_probe_owned_seq;
ALTER TABLE public.role_probe_owned OWNER TO wasla_runtime;
ALTER SEQUENCE public.role_probe_owned_seq OWNER TO wasla_runtime;

-- 6. Schema ownership: same rule, one level up.
CREATE SCHEMA IF NOT EXISTS role_probe_schema;
ALTER SCHEMA role_probe_schema OWNER TO wasla_runtime;

-- 6ب. USAGE outside `public`: the runtime role only needs `public`, so USAGE on
--     another schema is outside the privilege model even without an object grant.
--     Cover the direct path and the indirect PUBLIC path separately. The PUBLIC
--     schema has no object grants; this isolates schema-level USAGE from table or
--     sequence privileges, and the probe must name each effective grant.
CREATE SCHEMA IF NOT EXISTS role_probe_usage_direct;
ALTER SCHEMA role_probe_usage_direct OWNER TO wasla_migrator;
GRANT USAGE ON SCHEMA role_probe_usage_direct TO wasla_runtime;

CREATE SCHEMA IF NOT EXISTS role_probe_usage_public;
ALTER SCHEMA role_probe_usage_public OWNER TO wasla_migrator;
GRANT USAGE ON SCHEMA role_probe_usage_public TO PUBLIC;

-- 7. Membership in a stronger role. NOINHERIT stops the automatic use of it but
--    SET ROLE still works, so this is a live escalation path.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'wasla_role_probe_admin') THEN
    CREATE ROLE wasla_role_probe_admin NOLOGIN;
  END IF;
END
$$;
GRANT wasla_role_probe_admin TO wasla_runtime;
GRANT CREATE ON SCHEMA public TO wasla_role_probe_admin;

-- 8. A default privilege that would hand TRUNCATE to every table the migrator
--    creates later — the same defect one step into the future.
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT TRUNCATE ON TABLES TO wasla_runtime;

-- 9. The PUBLIC path. Every role is a member of PUBLIC, so these grants are held by
--    the runtime role too, even though no grant names it. Revoking from the role
--    alone would leave TRUNCATE, TRIGGER and REFERENCES reachable right through
--    here; a PUBLIC default privilege would also hand them to every future table.
GRANT TRUNCATE, TRIGGER, REFERENCES ON public.role_probe_table TO PUBLIC;
GRANT REFERENCES (note) ON public.role_probe_table TO PUBLIC;
GRANT ALL ON SEQUENCE public.role_probe_seq TO PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT TRUNCATE ON TABLES TO PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT UPDATE ON SEQUENCES TO PUBLIC;

-- 10. The same PUBLIC path one level up: a global default for the migrator. It is
--     not overridden by the schema-specific REVOKE, so cleaning only `IN SCHEMA
--     public` leaves it applying to every future object in `public`. The setup must
--     revoke this global entry too, and the assertion must check the scope it
--     actually cleans.
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator
  GRANT TRUNCATE ON TABLES TO PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator
  GRANT UPDATE ON SEQUENCES TO PUBLIC;

-- 11. A default outside the policy: owned by the administrative role, not the
--     migrator. It grants PUBLIC on future objects that role creates, which this
--     system does not create, so the setup must neither clean it nor fail on it.
--     This is the false-positive control for the narrowed assertion scope. The
--     database is thrown away at the end, so there is nothing to undo here.
DO $$
BEGIN
  EXECUTE format('ALTER DEFAULT PRIVILEGES FOR ROLE %I IN SCHEMA public GRANT SELECT ON TABLES TO PUBLIC',
                 current_user);
END
$$;
