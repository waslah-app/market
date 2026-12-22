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
| marketplace | @wasla/marketplace | 6 entries | yes | yes | RUNNER_PRESENT |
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

## Runtime migrations from the image (CLM-0779, follow-up to #71)

- Every service with `db:migrate` now also has `db:migrate:runtime`: `node --conditions=wasla-runtime [--import @wasla/ownership/gate] dist/db/migrate-cli.js`, with the gate exactly when the package depends on `@wasla/ownership`. Run it with `WASLA_START_SCRIPT=db:migrate:runtime` through the image entrypoint (see `CONTAINER_IMAGES.md` §3.2).
- `services/partners/contracts/schema.sql`: `idx_credentials_tenant` and `idx_webhooks_tenant` gained `IF NOT EXISTS`. Before this, a second application failed (`relation "idx_credentials_tenant" already exists`), contradicting the idempotency promise in `db/migrate.ts`. No column, constraint or data change.
- `services/billing` has `src/db/migrate-cli.ts` but no `db:migrate` script, so it has no image migration path; unchanged here and recorded as a gap.
- Any migration against a production database still requires owner approval.

### Migrator role vs runtime role (CLM-0779, review of #75)

- **Two connections, two roles.** `db:migrate` / `db:migrate:runtime` connect with `MIGRATION_DATABASE_URL` (the migrator/owner role, DDL). The running service connects with `DATABASE_URL` (the least-privilege runtime role, DML only). Every `services/*/src/db/migrate-cli.ts` (16 packages) resolves its URL through `migrationConnectionString` in `packages/resilience/src/migration-connection.ts`:
  - `MIGRATION_DATABASE_URL` set ⇒ used.
  - `NODE_ENV=production` (the image's runtime layer) without it ⇒ refused, `MIGRATION_DATABASE_URL_REQUIRED`. `DATABASE_URL` is never used for DDL there.
  - `NODE_ENV=production` and the migrator URL names the same database user as `DATABASE_URL` ⇒ refused, `MIGRATION_ROLE_NOT_SEPARATE`.
  - Outside production, `DATABASE_URL` stays the fallback, so local development and the CI jobs that migrate a throwaway database as its owner (`core-e2e`, `dr-isolated-restore-proof`, `risk-0067-l1-isolated-load`) are unchanged.
  - Errors never contain a connection string. Unit tests: `packages/resilience/src/__tests__/migration-connection.test.ts`.
- **Role design:** [`infra/db/roles/least-privilege.sql`](../../infra/db/roles/least-privilege.sql) (idempotent, no password, run once per database as a superuser). It is written for a role that already exists and may already be over-privileged, not only for a fresh one: it reassigns objects owned by `wasla_runtime` to `wasla_migrator`, revokes every membership from `pg_auth_members`, then revokes before granting at database, schema, table, sequence, column and default-privilege level. A `NOINHERIT` attribute does not remove membership or block `SET ROLE`, so memberships are revoked explicitly rather than assumed harmless. It revokes from `PUBLIC` as well as from the role, because every role is a member of `PUBLIC`: a `TRUNCATE`, `TRIGGER` or `REFERENCES` grant to `PUBLIC`, or a default privilege for `PUBLIC`, is a privilege `wasla_runtime` really holds even though no grant names it. It closes with an assertion that measures effective privilege with `has_table_privilege`/`has_column_privilege`, so a `PUBLIC` path a grantee-name scan would miss still fails the setup; if any grant path outside the file survives — a role attribute, a membership, ownership, an allow-listed ACL entry, or a `PUBLIC` default privilege — the setup raises and aborts instead of leaving an over-privileged runtime role behind. Declared limit: function `EXECUTE` privileges are not audited. `wasla_migrator` owns schema `public` and may `CREATE` on the database (drizzle's bookkeeping schema, trusted extensions such as `pg_trgm`). `wasla_runtime` has `CONNECT`, `USAGE` on `public`, and through default privileges `SELECT/INSERT/UPDATE/DELETE` on tables and `USAGE/SELECT/UPDATE` on sequences the migrator creates — no `TRUNCATE`, `TRIGGER`, `REFERENCES`, ownership, `TEMP`, `BYPASSRLS` or superuser, and no `USAGE` outside `public` whether granted directly or through `PUBLIC`. `PUBLIC` loses `CREATE` on `public`, `USAGE` on every non-public user schema, and every database privilege.
- **Proven in CI, not only described:** job `image-supply-chain` runs `scripts/container/verify-image-migrations.sh` on the image it just built, against a `postgres:17` service pinned by digest. It creates both roles with random passwords (bind parameter, never printed or in argv), applies the SQL, migrates every active/partially-frozen package twice as `wasla_migrator` under `NODE_ENV=production`, checks both refusals above, then `scripts/container/pg-probe.mjs probe-runtime` connects as `wasla_runtime` and requires SQLSTATE 42501 for `CREATE TABLE`, `CREATE TABLE IF NOT EXISTS` on an existing table, `CREATE INDEX`, `ALTER TABLE ADD COLUMN`, `DROP TABLE`, `TRUNCATE`, `DISABLE TRIGGER ALL`, `DISABLE ROW LEVEL SECURITY`, `CREATE SCHEMA`, `CREATE FUNCTION`, `CREATE TEMP TABLE`, `SET session_replication_role`, `CREATE ROLE`, and DML on every migrated table. Each attempt is rolled back.
- **Contaminated pre-existing role, proven before migrations:** `scripts/container/verify-runtime-role-hardening.sh` runs ahead of the migrations inside the same gate. It creates a throwaway database, applies `fixtures/dirty-runtime-role.sql` (database `CREATE`/`TEMP`, schema `CREATE`, direct and `PUBLIC`-inherited `USAGE` on schemas outside `public`, table `TRUNCATE`/`TRIGGER`/`REFERENCES`, column-level `REFERENCES`, table/sequence/schema ownership, membership in a higher role, and the same privileges granted through `PUBLIC`), requires the probe to name those defects including the `PUBLIC` path, then applies this SQL twice — the second run is the idempotence proof — and requires a clean probe. A setup that re-grants without revoking fails there, at the gate, not in production.
- **Negative control:** `scripts/container/verify-image-migrations-mutation.sh` (same job, every head) builds two derived images — `tsx` in marketplace's `db:migrate:runtime`, and a `tsx` executable back in the image — and requires the migration check to fail on each for its stated reason. Because every sequence privilege the role needs (`USAGE`, `SELECT`, `UPDATE`) is one the file grants deliberately, an effective-privilege reading cannot distinguish a `PUBLIC` grant on a sequence from the intended one; the assertion therefore rejects any `PUBLIC` entry on a sequence's ACL, and the probe reports it. The gate also creates a table and a sequence after the setup (as the migrator, through `SET ROLE`) and measures the runtime role on them, so a defective default privilege shows up as a real privilege on a new object rather than as a catalog row. It also mutates the role gate six ways: a `GRANT`-only setup (M3), contamination removed from the fixture (M4), a probe with the membership/ownership reporting stripped (M5), a setup that stops revoking from `PUBLIC` (M6, which must abort on the assertion's own `survived for PUBLIC` message), a setup that stops revoking from `PUBLIC` on sequences only (M7, which must abort with `still grants`), and a setup that keeps the `PUBLIC` default privilege on sequences (M8, which must abort with `on object type S survived for PUBLIC`); each must fail its gate with the stated marker.
- **Known gaps (not fixed here, recorded for follow-up):**
  - Runtime DDL at service boot: `ensureServiceTokenReplaySchema` (`packages/service-auth/src/replay-postgres.ts`, `CREATE TABLE IF NOT EXISTS wasla_service_token_replay` when the replay store is Postgres) and `ensurePublicIdSequence` (`services/identity/src/http/server.ts`). Measured on PostgreSQL 18: `CREATE TABLE IF NOT EXISTS` on an existing table is still `permission denied for schema public` for a role without `CREATE`, so such a service fails closed at boot under `wasla_runtime` until the migrator creates those objects.
  - `services/search` `rebuildAll` → `clearAll` issues `TRUNCATE`, which `wasla_runtime` is refused; a full search rebuild needs the migrator role or a `DELETE`-based path.
  - No startup self-check yet that refuses to boot a service whose `DATABASE_URL` role holds `CREATE` on its schema.
  - `services/billing` reads `BILLING_DATABASE_URL` for both migration and runtime and has no `db:migrate`; unchanged.
  - Applying this role design to any real database (including production) is an owner decision and a separate change.
