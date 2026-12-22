-- cleanup-dirty-runtime-role.sql — undo the cluster-wide leftovers of
-- fixtures/dirty-runtime-role.sql in the throwaway database the harness used.
--
-- Only the helper role is cluster-wide; everything else the fixture created lives
-- in the throwaway database, which the harness drops. Run as the superuser before
-- the drop, so a re-run starts from the same state whether the previous run
-- finished or failed halfway.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'wasla_role_probe_admin') THEN
    EXECUTE 'DROP OWNED BY wasla_role_probe_admin';
    EXECUTE 'DROP ROLE wasla_role_probe_admin';
  END IF;
END
$$;
