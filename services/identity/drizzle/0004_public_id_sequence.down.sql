-- Rollback: drop wasla_public_id_seq.
-- WARNING: re-applying 0004 after this restarts the counter at 1. Existing Public IDs keep
-- their UNIQUE constraint, so a reissue fails loudly (23505) rather than silently.
-- Only roll back together with the identity tables (full down), never on its own in production.
-- @wasla-upgrade-proof: all-non-baseline

DROP SEQUENCE IF EXISTS "wasla_public_id_seq";
