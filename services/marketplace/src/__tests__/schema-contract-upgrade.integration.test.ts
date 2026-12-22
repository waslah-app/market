/**
 * D6 (CLM-0765): `db:migrate` ينفّذ `contracts/schema.sql` حرفاً. على قاعدةٍ أُنشئت
 * قبلَ CLM-0731 (ترحيلات 0000–0003 فقط) كان التنفيذُ يسقطُ بـ
 * `column "core_owner_identity_id" does not exist` لأنّ العمودَ لم يكن إلّا داخلَ
 * `CREATE TABLE IF NOT EXISTS stores`. هذا الاختبارُ يبني تلك الحالةَ فعلاً، ثمّ يطبّقُ العقدَ الحاليَّ ويقيسُ العمودَ والفهرس.
 */
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

import pg from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { applyMarketplaceSchema } from "../db/migrate.js";
import { DATABASE_URL, PG_ENABLED } from "./pg-harness.js";

function urlFor(url: string, name: string): string {
  const u = new URL(url);
  u.pathname = `/${name}`;
  return u.toString();
}

async function applyDrizzle(client: pg.Client, tag: string): Promise<void> {
  const raw = await readFile(resolve(process.cwd(), "drizzle", `${tag}.sql`), "utf8");
  for (const chunk of raw.split("--> statement-breakpoint")) {
    const body = chunk
      .split("\n")
      .filter((l) => !l.trimStart().startsWith("--"))
      .join("\n")
      .trim();
    if (body.length > 0) await client.query(chunk);
  }
}

describe.skipIf(!PG_ENABLED)("schema.sql يرقّي قاعدةً أقدمَ من CLM-0731 (D6)", () => {
  const dbName = DATABASE_URL
    ? `${new URL(DATABASE_URL).pathname.replace(/^\//, "")}_schema_upgrade`
    : "";
  let pool: pg.Pool;
  let applyError: unknown = null;

  beforeAll(async () => {
    const admin = new pg.Client({ connectionString: urlFor(DATABASE_URL!, "postgres") });
    await admin.connect();
    await admin.query(`DROP DATABASE IF EXISTS ${dbName} WITH (FORCE)`);
    await admin.query(`CREATE DATABASE ${dbName}`);
    await admin.end();

    const journal = JSON.parse(
      await readFile(resolve(process.cwd(), "drizzle/meta/_journal.json"), "utf8"),
    ) as { entries: Array<{ idx: number; tag: string }> };
    const pre = journal.entries.filter((e) => e.idx <= 3);
    expect(pre.length).toBe(4);

    const c = new pg.Client({ connectionString: urlFor(DATABASE_URL!, dbName) });
    await c.connect();
    for (const e of pre) await applyDrizzle(c, e.tag);
    const cols = await c.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_name='stores' AND column_name='core_owner_identity_id'`,
    );
    expect(cols.rowCount, "الحالةُ القديمةُ يجبُ ألّا تحويَ العمود").toBe(0);
    await c.end();

    pool = new pg.Pool({ connectionString: urlFor(DATABASE_URL!, dbName) });
    try {
      await applyMarketplaceSchema(pool);
    } catch (err) {
      applyError = err;
    }
  });

  afterAll(async () => {
    await pool?.end().catch(() => undefined);
    if (!DATABASE_URL) return;
    const admin = new pg.Client({ connectionString: urlFor(DATABASE_URL, "postgres") });
    await admin.connect();
    await admin.query(`DROP DATABASE IF EXISTS ${dbName} WITH (FORCE)`);
    await admin.end();
  });

  it("تطبيقُ العقدِ لا يسقط", () => {
    expect(applyError).toBeNull();
  });

  it("العمودُ (قابلٌ للفراغ) والفهرسُ موجودان", async () => {
    const col = await pool.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_name='stores' AND column_name='core_owner_identity_id'`,
    );
    expect(col.rowCount).toBe(1);
    const idx = await pool.query(`SELECT 1 FROM pg_indexes WHERE indexname='ix_stores_core_owner'`);
    expect(idx.rowCount).toBe(1);
    const nullable = await pool.query(
      `SELECT is_nullable FROM information_schema.columns
        WHERE table_name='stores' AND column_name='core_owner_identity_id'`,
    );
    expect(nullable.rows).toEqual([{ is_nullable: "YES" }]);
  });
});
