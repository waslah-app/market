-- wasla_public_id_seq moves from runtime to the migration (least-privilege runtime role).
--
-- Why: db.ts ran `CREATE SEQUENCE IF NOT EXISTS wasla_public_id_seq` at every boot, which
-- needs CREATE on the schema. The runtime role is DML-only, so the migrator owns the
-- sequence now and runtime only checks it (assertPublicIdSequence, fail closed).
--
-- Upgrade-safe: IF NOT EXISTS, so a database where the old runtime already created the
-- sequence keeps it and its current value (no Public ID is ever reissued).
-- @wasla-upgrade-proof: all-non-baseline

CREATE SEQUENCE IF NOT EXISTS "wasla_public_id_seq" START 1;
