# G9: search rebuild without `TRUNCATE`

**Claim:** CLM-0810 · **Work item:** M5-12 · **Status:** fixed on branch `fix/g9-search-rebuild-no-truncate`

## Rule

A service process connects as the least-privilege runtime role: DML only (SELECT, INSERT, UPDATE, DELETE on tables; USAGE and SELECT on sequences). It owns nothing and holds no TRUNCATE or DDL privilege. DDL belongs to the migrator role. This folder has one file per place where runtime code needed more than that.

## Finding

`services/search` `PostgresProjectionStore.clearAll()` (called by `rebuildAll`) ran `TRUNCATE … RESTART IDENTITY CASCADE`:
- `TRUNCATE` needs the TRUNCATE privilege;
- `RESTART IDENTITY` needs ownership of `search_outbox_id_seq`.

A rebuild under the runtime role failed with `permission denied for table search_relay_checkpoint`.

## Fix

The seven tables are cleared with `DELETE` inside one transaction, after `LOCK TABLE … IN EXCLUSIVE MODE`. PostgreSQL allows that lock mode with UPDATE or DELETE privilege, so no DDL privilege is needed. The clear stays all-or-nothing, and a concurrent relay batch waits rather than writing into a half-cleared model. `search_outbox.id` is no longer reset, so ids stay monotonic across a rebuild.

## Proof

`services/search/src/__tests__/relay.integration.test.ts`, case "G9: rebuildAll runs under the DML-only runtime role":
- creates a `NOLOGIN` role with exactly the grants listed under Rule;
- runs the relay and `rebuildAll` through a pool with `-c role=…`, so no password exists;
- asserts that `TRUNCATE` is refused for that role.

Results: the case failed before the fix and passes after it.
