# WASLA Migration Owner Inventory

**Last Updated:** 2026-09-18
**Related:** M2-05, ADR-005, ADR-024
**Machine-readable source:** [`infra/migrations/migration-owners.json`](../../infra/migrations/migration-owners.json)

## Overview

This inventory documents schema ownership and migration runner status for every WASLA service. It is the first step of M2-05 (unified migrations). The upgrade/repair drill and runner unification remain as next steps.

## Summary

- **13 services** with `contracts/schema.sql` — all have schema owners assigned
- **13 services** with `drizzle/meta/_journal.json` — all are "regulated" (منتظمة)
- **13 services** with `src/db/migrate.ts` (all services now have migration runners)
- **13 services** with `src/db/migrate-cli.ts` (all services have CLI entrypoints)
- **0 services** with migration runner MISSING

## Service Status

| Service | Schema Owner | Journal | Migrate Runner | Migrate CLI | Status |
|---|---|---|---|---|---|
| customers | @wasla/customers | 3 entries | yes | yes | RUNNER_PRESENT |
| delivery | @wasla/delivery | 9 entries | yes | yes | RUNNER_PRESENT |
| dispatch | @wasla/dispatch | 3 entries | yes | yes | RUNNER_PRESENT |
| drivers | @wasla/drivers | 3 entries | yes | yes | RUNNER_PRESENT |
| geography | @wasla/geography | 3 entries | yes | yes | RUNNER_PRESENT |
| identity | @wasla/identity | 4 entries | yes | yes | RUNNER_PRESENT |
| marketplace | @wasla/marketplace | 8 entries | yes | yes | RUNNER_PRESENT |
| matching | @wasla/matching | 3 entries | yes | yes | RUNNER_PRESENT |
| negotiations | @wasla/negotiations | 3 entries | yes | yes | RUNNER_PRESENT |
| orders | @wasla/orders | 3 entries | yes | yes | RUNNER_PRESENT |
| reputation | @wasla/reputation | 3 entries | yes | yes | RUNNER_PRESENT |
| search | @wasla/search | 3 entries | yes | yes | RUNNER_PRESENT |
| subscriptions | @wasla/subscriptions | 3 entries | yes | yes | RUNNER_PRESENT |

## Identity: the public-id sequence (CLM-0812)

| Migration | Object | Owner | Notes |
|---|---|---|---|
| `0004_public_id_sequence` | sequence `wasla_public_id_seq` | @wasla/identity | Used to be created at runtime (`CREATE SEQUENCE IF NOT EXISTS` in `db.ts`). It is now created by the migration and by `contracts/schema.sql`. Runtime runs `assertPublicIdSequence`, a read-only check (it exists and the connecting role has USAGE), and fails closed. `IF NOT EXISTS` keeps an existing sequence and its value. |

## Delivery: WASLA CORE bridge ledgers (CLM-0704 · CLM-0741)

| Migration | Table | Owner | Holds | Does not hold |
|---|---|---|---|---|
| `0007_core_fulfillment_bridge` | `delivery_core_fulfillment_requests`, `delivery_core_inbox` | @wasla/delivery | the fulfillment request outbox to CORE and CORE's status; the de-duplication inbox for `core.*` events | driver, vehicle or trip data (MOVE's, via CORE) |
| `0008_core_notification_requests` | `delivery_core_notification_requests` | @wasla/delivery | the notification request outbox to CORE (`market.notification.requested` v1): a CORE identity id, a template key, named facts, and relay state | a message subject or body, an address, or a channel credential — those are CORE's (wasla-core ADR 0026) |

Both are additive, with tested down migrations (`migration-upgrade-with-data.integration.test.ts`). The delivery outcome of a notification is CORE's notification log, not this table.

**Measured drift, not reconciled here (2026-12-10):** this inventory dates from 2026-09-18. Today 16 services have a Drizzle journal (`audit`, `billing` and `support` are missing from the table above), and the journal counts of most rows have changed since then. Only the `delivery` row is corrected in this change; the rest needs a separate inventory refresh with the guard.

**Drizzle snapshots lag the schema (measured 2026-12-10, CLM-0752):** with `drizzle-kit` 0.31.11, `drizzle-kit check` passes in all 15 services that have a `drizzle.config.ts`. But `drizzle-kit generate` writes a new migration in 13 of them; only `customers` and `reputation` report "No schema changes". The same run on `origin/main` with the old versions (`billing` on 0.28.1, `audit` on 0.31.10) generates the same SQL. For `audit`, `delivery` and `identity` the output is byte-identical. For `billing` the only difference is 0.28's `CREATE TABLE IF NOT EXISTS` versus 0.31's `CREATE TABLE`. So the upgrade in CLM-0749 does not cause this drift; it already existed. It does not reach the runtime path: `src/db/migrate.ts` applies `contracts/schema.sql` with `pg` directly, not the `drizzle/` folder (see "What is proven" below). The generated files were not committed. Reconciling the snapshots, or retiring `drizzle-kit generate`, is part of the inventory refresh.

## What is proven

- Every `services/*/contracts/schema.sql` has an assigned schema owner and migration owner
- Every service has a Drizzle journal (`drizzle/meta/_journal.json`) with 3 entries
- All 13 services now have `migrate.ts` and `migrate-cli.ts` — migration runners are unified
- The runner pattern follows the established design: `pool.query(readSchemaContract())` via `pg` directly

## What remains for M2-05

- **Upgrade/repair drill:** requires PostgreSQL test database to verify migration apply + rollback
- **Common entrypoint evaluation:** all services now follow the same pattern, but no shared runner exists yet

## Test-tooling note (CLM-0757)

- `packages/channel-postgres/package.json` changes only `vitest` 4.1.12 → 5.1.2 (devDependency). Schemas, migration files, the `pg` driver and drizzle-kit are unchanged, and the `db-integration` job re-applies every migration against real PostgreSQL.

## Runtime note (CLM-0754)

- `packages/channel-postgres` and every service migration runner now execute on Node 26.15.0 (CI container `node:26.15.0-alpine` and the production image). Only `@types/node` 26 changed in `packages/channel-postgres/package.json`; the `pg` driver (8.23.1) and drizzle-kit (0.31.11) versions, schemas and migration files are unchanged, and the `db-integration` job re-applies all migrations on Node 26 against real PostgreSQL.

## Runtime note (CLM-0774, M2-02)

- `packages/channel-postgres/package.json` gains only a `"wasla-runtime": "./dist/index.js"` export condition. The production image now runs every migration runner from compiled `dist/` (`node --conditions=wasla-runtime …`) instead of `tsx`.
- Migration files, schemas, the `pg` driver and drizzle-kit are unchanged. Measured locally on PostgreSQL 18.7: the compiled `migrate.js` resolves its schema paths. CI `db-integration` still re-applies every migration against real PostgreSQL.
