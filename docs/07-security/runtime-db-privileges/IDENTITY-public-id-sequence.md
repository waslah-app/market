# Identity: `wasla_public_id_seq` owned by the migration

**Claim:** CLM-0812 · **Work item:** M1-01 · **Status:** fixed on branch `fix/identity-public-id-seq-migration`

## Rule

A service process connects as the least-privilege runtime role: DML only, with USAGE and SELECT on sequences, no ownership and no CREATE on any schema. DDL belongs to the migrator role.

## Finding

`services/identity/src/http/server.ts` called `ensurePublicIdSequence(db)` at every boot. It ran `CREATE SEQUENCE IF NOT EXISTS wasla_public_id_seq START 1`, which needs CREATE on the schema even when the sequence already exists. PostgreSQL checks the namespace privilege before the existence check. Under the runtime role, identity therefore could not boot. The sequence also was not part of `contracts/schema.sql` or any migration.

## Fix

- The migration owns the sequence: `drizzle/0004_public_id_sequence.sql` (plus a `.down.sql`) and `contracts/schema.sql` both run `CREATE SEQUENCE IF NOT EXISTS`. A database where the old runtime already created the sequence keeps it and its value.
- `ensurePublicIdSequence` is removed. Runtime calls `assertPublicIdSequence(db)`, which is read-only: `to_regclass` plus `has_sequence_privilege(…, 'USAGE')`. If either check fails it throws `PublicIdSequenceUnavailableError`, which names the fix (run `db:migrate`, or grant USAGE), and the service does not boot.

## Proof

`services/identity/src/__tests__/postgres-repository.integration.test.ts`, block "public-id sequence: migration-owned, runtime read-only". It runs in an isolated schema with a `NOLOGIN` DML-only role set via `-c role=`, so no password is involved. The cases:
- the migrator applies only `schema.sql`, then the runtime role passes the check and draws `nextval`;
- the old runtime `CREATE SEQUENCE` is refused for the runtime role;
- the check fails closed with a clear error when the migration has not run;
- the check fails closed when USAGE has been revoked.

Before the contract change, the first case failed and the main suite's setup failed too, because the sequence did not exist.
