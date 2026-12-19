/**
 * Integration test: applying contracts/schema.sql a second time is a no-op.
 *
 * Measured defect (2026-12-16, follow-up to PR #71): `db/migrate.ts` promised
 * "all `CREATE … IF NOT EXISTS`, so running it twice is safe", but the two
 * partial indexes were plain `CREATE INDEX`. A second `db:migrate:runtime`
 * from the image failed with `relation "idx_credentials_tenant" already
 * exists`, so a retried deploy could not re-run migrations.
 *
 * Verifies:
 * - every CREATE statement in the contract is guarded by IF NOT EXISTS
 * - a second application succeeds and keeps rows and indexes intact
 */

import { describe, it, expect, beforeAll, afterAll } from "vitest";
import { applyPartnersSchema, readSchemaContract } from "../db/migrate.js";
import { newUuid } from "../infrastructure/pg.js";
import { PG_ENABLED, setupPostgres, countRows, type PgFixture } from "./pg-harness.js";

describe("partners schema contract text", () => {
  it("guards every CREATE TABLE / CREATE INDEX with IF NOT EXISTS", () => {
    const unguarded = readSchemaContract()
      .split("\n")
      .filter((line) => /^\s*CREATE\s+(UNIQUE\s+)?(TABLE|INDEX)\b/i.test(line))
      .filter((line) => !/\bIF\s+NOT\s+EXISTS\b/i.test(line));
    expect(unguarded).toEqual([]);
  });
});

describe.skipIf(!PG_ENABLED)("applyPartnersSchema twice", () => {
  let fixture: PgFixture;

  beforeAll(async () => {
    fixture = await setupPostgres(); // first application (drop + apply)
  });

  afterAll(async () => {
    await fixture.close();
  });

  it("second application succeeds and preserves data and indexes", async () => {
    await fixture.pool.query(
      `INSERT INTO partner_lifecycle (tenant_store_id, state) VALUES ($1, 'pending')`,
      [newUuid()],
    );

    await expect(applyPartnersSchema(fixture.pool)).resolves.toBeUndefined();

    expect(await countRows(fixture.pool, "partner_lifecycle")).toBe(1);
    const indexes = await fixture.pool.query<{ readonly indexname: string }>(
      `SELECT indexname FROM pg_indexes
        WHERE schemaname = current_schema()
          AND indexname IN ('idx_credentials_tenant', 'idx_webhooks_tenant')
        ORDER BY indexname`,
    );
    expect(indexes.rows.map((r) => r.indexname)).toEqual([
      "idx_credentials_tenant",
      "idx_webhooks_tenant",
    ]);
  });
});
