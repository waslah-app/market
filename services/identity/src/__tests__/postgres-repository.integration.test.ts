/**
 * Postgres integration test for the Identity persistence layer.
 *
 * Verifies the Phase 01 Exit Gate behavior against a real Postgres:
 * create a user from Telegram, idempotent resolve, identity stable across a
 * username change, history recorded, outbox events emitted — using the
 * PostgresIdentityRepository / PostgresOutbox / PostgresPublicIdSequence
 * adapters wired into the resolveTelegramIdentity use case.
 *
 * Excluded from the default `pnpm -r test` (see vitest.config.ts). Run with:
 *   DATABASE_URL=postgres://... pnpm --filter @wasla/identity-service test:integration
 *
 * Skipped entirely when DATABASE_URL is unset (no DB available, e.g. CI before
 * MR 4 wires a GitLab postgres service).
 */
import { describe, it, expect, beforeAll, afterAll } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

import pg from "pg";
import { drizzle } from "drizzle-orm/node-postgres";

import * as identitySchema from "../infrastructure/drizzle/schema.js";

import {
  assertPublicIdSequence,
  createDb,
  PublicIdSequenceUnavailableError,
  PostgresIdentityRepository,
  PostgresOutbox,
  PostgresPublicIdSequence,
  SystemClock,
  CryptoIdGenerator,
  resolveTelegramIdentity,
  type Db,
} from "../index.js";

const DATABASE_URL = process.env.DATABASE_URL;
// The test runs from the package root (pnpm --filter ... test:integration),
// so resolve the canonical DDL relative to the working directory.
const SCHEMA_SQL_PATH = resolve(process.cwd(), "contracts/schema.sql");

const ENABLED = Boolean(DATABASE_URL);

describe.skipIf(!ENABLED)("Identity Postgres integration", () => {
  let db: Db;
  let close: () => Promise<void>;

  beforeAll(async () => {
    const { pool, db: d } = createDb({
      connectionString: DATABASE_URL!,
    });
    db = d;
    close = () => pool.end();

    // Clean slate + apply the canonical DDL + the public-id sequence.
    await pool.query(
      "DROP TABLE IF EXISTS identity_sessions, identity_outbox, identity_recovery_requests, identity_history, identity_links, identity_users CASCADE",
    );
    const schemaSql = await readFile(SCHEMA_SQL_PATH, "utf-8");
    await pool.query(schemaSql);
    await assertPublicIdSequence(db);
  });

  afterAll(async () => {
    await close();
  });

  it("creates a user from Telegram and is idempotent", async () => {
    const repo = new PostgresIdentityRepository(db);
    const outbox = new PostgresOutbox(db);
    const publicIdSeq = new PostgresPublicIdSequence(db);
    const clock = new SystemClock();
    const idGen = new CryptoIdGenerator();

    const deps = { repo, outbox, publicIdSeq, clock, idGen };

    const first = await resolveTelegramIdentity(deps, {
      telegram_user_id: 500111222,
      telegram_username: "ali_initial",
      source: "customer_bot",
    });

    expect(first.wasla_public_id).toMatch(/^WS-[0-9]{10}$/);
    expect(first.created).toBe(true);

    // Same Telegram id + same username -> resolves to the same user, not new.
    const again = await resolveTelegramIdentity(deps, {
      telegram_user_id: 500111222,
      telegram_username: "ali_initial",
      source: "customer_bot",
    });
    expect(again.wasla_public_id).toBe(first.wasla_public_id);
    expect(again.created).toBe(false);
  });

  it("keeps the identity stable across a Telegram username change", async () => {
    const repo = new PostgresIdentityRepository(db);
    const outbox = new PostgresOutbox(db);
    const publicIdSeq = new PostgresPublicIdSequence(db);
    const clock = new SystemClock();
    const idGen = new CryptoIdGenerator();
    const deps = { repo, outbox, publicIdSeq, clock, idGen };

    const created = await resolveTelegramIdentity(deps, {
      telegram_user_id: 600333444,
      telegram_username: "sami_v1",
      source: "customer_bot",
    });

    const changed = await resolveTelegramIdentity(deps, {
      telegram_user_id: 600333444,
      telegram_username: "sami_v2",
      source: "customer_bot",
    });

    // Same Public ID + internal user — no new user created.
    expect(changed.wasla_public_id).toBe(created.wasla_public_id);
    expect(changed.created).toBe(false);

    // History records both usernames.
    const history = await repo.listHistory(
      changed.internal_uuid,
      "telegram_username",
    );
    expect(history.map((h) => h.newValue)).toEqual([
      "sami_v1",
      "sami_v2",
    ]);

    // A username-change event was emitted to the outbox.
    const events = await outbox.unread();
    expect(
      events.some(
        (e) => e.event_type === "identity.telegram_username.changed",
      ),
    ).toBe(true);
  });

  it("rejects linking a Telegram id already owned by another user", async () => {
    const repo = new PostgresIdentityRepository(db);
    const outbox = new PostgresOutbox(db);
    const publicIdSeq = new PostgresPublicIdSequence(db);
    const clock = new SystemClock();
    const idGen = new CryptoIdGenerator();
    const deps = { repo, outbox, publicIdSeq, clock, idGen };

    // First user owns telegram id 700555666.
    await resolveTelegramIdentity(deps, {
      telegram_user_id: 700555666,
      telegram_username: "owner_user",
      source: "customer_bot",
    });

    // A second user is created with a different telegram id...
    const other = await resolveTelegramIdentity(deps, {
      telegram_user_id: 800777888,
      telegram_username: "other_user",
      source: "customer_bot",
    });

    // ...then attempting to add the first user's telegram id to them throws.
    await expect(
      repo.addLink({
        userInternalUuid: other.internal_uuid,
        provider: "telegram",
        externalId: "700555666",
        verified: true,
        linkedAt: clock.now(),
      }),
    ).rejects.toMatchObject({ code: "IDENTITY_LINK_ALREADY_LINKED" });
  });
});

/**
 * The public-id sequence belongs to the MIGRATION, and runtime only reads it.
 *
 * Runs in an isolated schema so the main suite's state is untouched:
 *  · the migrator (this test's superuser) applies `contracts/schema.sql`, and nothing else;
 *  · the runtime role is `NOLOGIN` with DML on tables and USAGE/SELECT on sequences, and no
 *    CREATE on the schema. It mirrors the runtime grants in
 *    `infra/db/roles/least-privilege.sql` (#75) without depending on them. Sessions take
 *    it via `-c role=`, so no password exists.
 */
describe.skipIf(!ENABLED)("public-id sequence: migration-owned, runtime read-only", () => {
  const SCHEMA = "identity_seq_probe";
  const EMPTY = "identity_seq_probe_empty";
  const ROLE = "wasla_identity_runtime_probe";
  let admin: pg.Pool;
  const pools: pg.Pool[] = [];
  const dbAs = (opts: string): Db => {
    const pool = new pg.Pool({ connectionString: DATABASE_URL!, max: 2, options: opts });
    pools.push(pool);
    return drizzle(pool, { schema: identitySchema }) as Db;
  };

  beforeAll(async () => {
    admin = new pg.Pool({ connectionString: DATABASE_URL!, max: 2 });
    await admin.query(`DROP SCHEMA IF EXISTS ${SCHEMA} CASCADE`);
    await admin.query(`DROP SCHEMA IF EXISTS ${EMPTY} CASCADE`);
    await admin.query(`CREATE SCHEMA ${SCHEMA}`);
    await admin.query(`CREATE SCHEMA ${EMPTY}`);
    // The migrator applies the contract and nothing else (no runtime ensure call).
    const migrator = new pg.Pool({ connectionString: DATABASE_URL!, max: 1, options: `-c search_path=${SCHEMA}` });
    await migrator.query(await readFile(SCHEMA_SQL_PATH, "utf-8"));
    await migrator.end();
    await admin.query(`DO $$ BEGIN CREATE ROLE ${ROLE} NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$`);
    for (const schema of [SCHEMA, EMPTY]) {
      await admin.query(`GRANT USAGE ON SCHEMA ${schema} TO ${ROLE}`);
      await admin.query(`GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA ${schema} TO ${ROLE}`);
      await admin.query(`GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA ${schema} TO ${ROLE}`);
    }
  });

  afterAll(async () => {
    await Promise.all(pools.map((p) => p.end()));
    await admin.query(`DROP SCHEMA IF EXISTS ${SCHEMA} CASCADE`);
    await admin.query(`DROP SCHEMA IF EXISTS ${EMPTY} CASCADE`);
    await admin.end();
  });

  it("the migration (schema.sql) creates the sequence and the runtime role can draw from it", async () => {
    const runtime = dbAs(`-c role=${ROLE} -c search_path=${SCHEMA}`);
    await assertPublicIdSequence(runtime);
    const n = await new PostgresPublicIdSequence(runtime).next();
    expect(n).toBeGreaterThanOrEqual(1);
  });

  it("the runtime role holds no DDL: the old runtime CREATE SEQUENCE is refused", async () => {
    const pool = new pg.Pool({ connectionString: DATABASE_URL!, max: 1, options: `-c role=${ROLE} -c search_path=${SCHEMA}` });
    pools.push(pool);
    await expect(pool.query("CREATE SEQUENCE IF NOT EXISTS wasla_public_id_seq START 1")).rejects.toThrow(
      /permission denied/,
    );
  });

  it("fails closed with a clear error when the migration has not run", async () => {
    const runtime = dbAs(`-c role=${ROLE} -c search_path=${EMPTY}`);
    await expect(assertPublicIdSequence(runtime)).rejects.toBeInstanceOf(PublicIdSequenceUnavailableError);
    await expect(assertPublicIdSequence(runtime)).rejects.toThrow(/does not exist.*db:migrate/);
  });

  it("fails closed when the runtime role lacks USAGE on the sequence", async () => {
    await admin.query(`REVOKE USAGE, SELECT ON SEQUENCE ${SCHEMA}.wasla_public_id_seq FROM ${ROLE}`);
    try {
      const runtime = dbAs(`-c role=${ROLE} -c search_path=${SCHEMA}`);
      await expect(assertPublicIdSequence(runtime)).rejects.toThrow(/lacks USAGE/);
    } finally {
      await admin.query(`GRANT USAGE, SELECT ON SEQUENCE ${SCHEMA}.wasla_public_id_seq TO ${ROLE}`);
    }
  });
});
