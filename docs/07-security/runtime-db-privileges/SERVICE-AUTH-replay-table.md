# Service-token replay table under the runtime role

**Claim:** CLM-0815 · **Work item:** M1-03 · **Status:** fixed on branch `fix/replay-schema-runtime-role` · **Review:** F-7 (round 26, MEDIUM; raised as a hypothesis, measured as a FACT)

## Rule

A service process connects as the least-privilege runtime role. That role has DML only (SELECT, INSERT, UPDATE, DELETE on tables) and no CREATE on the schema. DDL belongs to the migrator role.

## Finding

At every boot, `createServiceTokenReplayStore` called `ensureServiceTokenReplaySchema`, which ran `CREATE TABLE IF NOT EXISTS wasla_service_token_replay …` and `CREATE INDEX IF NOT EXISTS …` (`packages/service-auth/src/replay-postgres.ts`).

PostgreSQL checks CREATE on the schema before it checks whether the object exists. So a DML-only role is refused even when the table already exists. This is the same limit that removed `ensurePublicIdSequence` from identity (market#96). The result is that every service using the Postgres replay store would fail to boot under the runtime role.

## Fix

`ensureServiceTokenReplaySchema` first runs a read-only probe, `SERVICE_TOKEN_REPLAY_PROBE`. The probe calls `to_regclass` plus `has_table_privilege(…, 'SELECT, INSERT, UPDATE, DELETE')`.

- **Table exists and is usable:** no DDL runs, and the runtime role boots.
- **Table is missing:** the DDL runs as before. Under the migrator or owner role it creates the table. Under the runtime role it is refused, and boot fails with `ReplayStoreConfigError`, which names the cause (fail closed, unchanged).

## Proof

`packages/service-auth/src/__tests__/replay-runtime-role.integration.test.ts` runs on real PostgreSQL in CI `db-integration`, leg `service-auth`. It creates a `NOLOGIN` role with exactly the grants listed under Rule, and sessions take it via `-c role=`. It has three cases:
1. FACT: the raw `CREATE TABLE IF NOT EXISTS` is refused for that role even though the table exists.
2. With the table provisioned by the owner role, `ensureServiceTokenReplaySchema` runs no DDL, and the guard returns `accepted` and then `replayed`.
3. With no table, boot fails with `permission denied`.

Measured locally on PostgreSQL 18.7: 3/3 with the fix, plus the existing `replay-postgres.integration.test.ts` 7/7. With the probe short-circuit removed, case 2 fails, which confirms F-7 as a FACT rather than a hypothesis.

Unit tests (`replay-postgres.test.ts`, `replay-store.test.ts`) assert the probe-then-DDL order and the no-DDL path: 220/220 locally.

## Open item

No migration provisions `wasla_service_token_replay` in each service database yet. Under the runtime role, the table must be created once by the migrator role, for example by running the same `SERVICE_TOKEN_REPLAY_DDL` in each database's migration step (see market#75 for runtime migrations). Until then, deployments under the runtime role need that one-time step. No production deployment is affected, because none is verified.
