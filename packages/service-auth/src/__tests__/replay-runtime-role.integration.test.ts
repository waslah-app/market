/**
 * Review F-7 (round 26): can a least-privilege runtime role (DML only, no CREATE on
 * the schema) boot the replay store? The test runs on real PostgreSQL in CI
 * (`db-integration`, leg `service-auth`).
 *
 *  1. FACT probe: PostgreSQL refuses the raw `CREATE TABLE IF NOT EXISTS` under that
 *     role even when the table exists. This is the hypothesis in F-7.
 *  2. With the table provisioned by the owner role, `ensureServiceTokenReplaySchema`
 *     runs no DDL, and the guard accepts and then refuses a replay under the runtime role.
 *  3. With no table, the runtime role cannot create it, so boot fails closed and
 *     names the cause.
 *
 * The role is NOLOGIN and sessions take it via `-c role=`, so no password exists.
 * This mirrors services/identity's public-id-sequence probe.
 */

import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import {
  ensureServiceTokenReplaySchema,
  PostgresServiceTokenReplayGuard,
  SERVICE_TOKEN_REPLAY_DDL,
  type ReplaySqlExecutor,
} from "../replay-postgres.js";

const DATABASE_URL = process.env.DATABASE_URL;
if (!DATABASE_URL) {
  throw new Error("DATABASE_URL is required (db-integration sets it); no silent skip.");
}

const ROLE = "wasla_replay_runtime_probe";
const SCHEMA = "replay_runtime_probe";
const EMPTY = "replay_runtime_probe_empty";

const exec = (pool: Pool): ReplaySqlExecutor => ({
  query: (sql, params) =>
    pool.query(sql, params as unknown[]) as Promise<{ rowCount: number | null }>,
});

let admin: Pool;
const runtimePools: Pool[] = [];
const runtime = (schema: string): Pool => {
  const p = new Pool({
    connectionString: DATABASE_URL,
    max: 2,
    options: `-c role=${ROLE} -c search_path=${schema}`,
  });
  runtimePools.push(p);
  return p;
};

beforeAll(async () => {
  admin = new Pool({ connectionString: DATABASE_URL, max: 2 });
  for (const s of [SCHEMA, EMPTY]) {
    await admin.query(`DROP SCHEMA IF EXISTS ${s} CASCADE`);
    await admin.query(`CREATE SCHEMA ${s}`);
  }
  // Provision the table as the owner role (what a migration would do).
  await admin.query(`SET search_path TO ${SCHEMA}`);
  for (const ddl of SERVICE_TOKEN_REPLAY_DDL) await admin.query(ddl);
  await admin.query("RESET search_path");
  await admin.query(
    `DO $$ BEGIN CREATE ROLE ${ROLE} NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$`,
  );
  await admin.query(`GRANT ${ROLE} TO CURRENT_USER`);
  for (const s of [SCHEMA, EMPTY]) {
    await admin.query(`REVOKE CREATE ON SCHEMA ${s} FROM PUBLIC`);
    await admin.query(`GRANT USAGE ON SCHEMA ${s} TO ${ROLE}`);
    await admin.query(
      `GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA ${s} TO ${ROLE}`,
    );
  }
});

afterAll(async () => {
  for (const p of runtimePools) await p.end();
  for (const s of [SCHEMA, EMPTY]) await admin.query(`DROP SCHEMA IF EXISTS ${s} CASCADE`);
  await admin.query(`DROP OWNED BY ${ROLE}`).catch(() => {});
  await admin.query(`DROP ROLE IF EXISTS ${ROLE}`).catch(() => {});
  await admin.end();
});

describe("replay store under a DML-only runtime role (review F-7)", () => {
  it("FACT: raw CREATE TABLE IF NOT EXISTS is refused even though the table exists", async () => {
    const pool = runtime(SCHEMA);
    await expect(pool.query(SERVICE_TOKEN_REPLAY_DDL[0])).rejects.toThrow(/permission denied/);
  });

  it("provisioned table: ensure runs no DDL and the guard works", async () => {
    const pool = runtime(SCHEMA);
    await ensureServiceTokenReplaySchema(exec(pool));
    const guard = new PostgresServiceTokenReplayGuard(exec(pool), {
      now: () => new Date("2026-12-19T10:00:00.000Z"),
    });
    const record = { kid: "k1", jti: "f7-probe", expiresAtMs: Date.parse("2026-12-19T10:05:00Z") };
    expect(await guard.remember(record)).toBe("accepted");
    expect(await guard.remember(record)).toBe("replayed");
  });

  it("no table: the runtime role cannot create it, so boot fails closed", async () => {
    const pool = runtime(EMPTY);
    await expect(ensureServiceTokenReplaySchema(exec(pool))).rejects.toThrow(/permission denied/);
  });
});
