/**
 * CLM-0765 · برهانُ ترحيلِ `0007_customer_review_audit_chain` على قاعدةٍ **مأهولةٍ بتقييمات**.
 *
 * قاعدةٌ عند `0006` فيها تقييمٌ بلا مراجعاتٍ وتقييمٌ بمراجعتين (تعديلٌ ثمّ سحبٌ إداريّ)؛ تُرقّى
 * إلى `0007`، فيجب أن تُحسَب البصماتُ لكلِّ صفٍّ قائمٍ وتتسلسل، وأن يخلوَ
 * `customer_review_audit_problems()` من أيّ مشكلة، وأن يرفضَ التراجعُ ما دامت تقييماتٌ موجودة
 * (فالتراجعُ يُسقط البصماتِ ولا يُستعادُ إثباتُها).
 */

import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

import pg from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { DATABASE_URL, PG_ENABLED } from "./pg-harness.js";

const AUDIT_TAG = "0007_customer_review_audit_chain";

async function journalTags(): Promise<string[]> {
  const journal = JSON.parse(await readFile(resolve(process.cwd(), "drizzle/meta/_journal.json"), "utf8")) as {
    entries: Array<{ idx: number; tag: string }>;
  };
  return journal.entries.sort((a, b) => a.idx - b.idx).map((e) => e.tag);
}

async function applySqlFile(client: pg.Client, file: string): Promise<void> {
  const raw = await readFile(resolve(process.cwd(), "drizzle", file), "utf8");
  for (const chunk of raw.split("--> statement-breakpoint")) {
    const meaningful = chunk
      .split("\n")
      .filter((line) => !line.trimStart().startsWith("--"))
      .join("\n")
      .trim();
    if (meaningful.length > 0) await client.query(chunk);
  }
}

function withDatabase(url: string, name: string): string {
  const u = new URL(url);
  u.pathname = `/${name}`;
  return u.toString();
}

const CATEGORY = "11111111-1111-4111-8111-111111111111";
const STORE = "22222222-2222-4222-8222-222222222222";
const LONE = "33333333-3333-4333-8333-333333333333";
const CHAINED = "44444444-4444-4444-8444-444444444444";

describe.skipIf(!PG_ENABLED)("CLM-0765 · ترحيلُ سلسلةِ التدقيقِ على تقييماتٍ قائمة", () => {
  let db: pg.Client;
  const dbName = `${new URL(DATABASE_URL ?? "postgres://x/x").pathname.replace(/^\//u, "")}_audit_backfill`;

  beforeAll(async () => {
    const admin = new pg.Client({ connectionString: withDatabase(DATABASE_URL!, "postgres") });
    await admin.connect();
    await admin.query(`DROP DATABASE IF EXISTS ${dbName} WITH (FORCE)`);
    await admin.query(`CREATE DATABASE ${dbName}`);
    await admin.end();
    db = new pg.Client({ connectionString: withDatabase(DATABASE_URL!, dbName) });
    await db.connect();

    const tags = await journalTags();
    const auditAt = tags.indexOf(AUDIT_TAG);
    expect(auditAt, `${AUDIT_TAG} غائبٌ عن الـjournal`).toBeGreaterThan(0);
    for (const tag of tags.slice(0, auditAt)) await applySqlFile(db, `${tag}.sql`);

    await db.query(`INSERT INTO store_categories (category_id, slug, depth, label_ar) VALUES ($1, 'dates', 1, 'تمور')`, [CATEGORY]);
    await db.query(
      `INSERT INTO stores (store_id, owner_public_id, slug, title_ar, category_id, state, first_approved_at)
       VALUES ($1, 'WS-1000000001', 'jeddah-dates', 'تمور جدة', $2, 'approved', '2026-05-01T00:00:00Z')`,
      [STORE, CATEGORY],
    );
    await db.query(
      `INSERT INTO customer_reviews (review_id, store_id, reviewer_public_id, rating, body, submitted_at, revision_window_started_at, order_public_id)
       VALUES ($1, $2, 'WS-2000000001', 5, 'ممتاز', '2026-06-01T00:00:00Z', '2026-06-01T00:00:00Z', 'WS-4000000001')`,
      [LONE, STORE],
    );
    await db.query(
      `INSERT INTO customer_reviews (review_id, store_id, reviewer_public_id, rating, body, status, revision, submitted_at, revised_at, retracted_at, revision_window_started_at, order_public_id)
       VALUES ($1, $2, 'WS-2000000002', 3, 'متوسط', 'retracted', 3, '2026-06-01T00:00:00Z', '2026-06-09T00:00:00Z', '2026-06-09T00:00:00Z', '2026-06-01T00:00:00Z', 'WS-4000000002')`,
      [CHAINED, STORE],
    );
    await db.query(
      `INSERT INTO customer_review_revisions (revision_id, review_id, revision, action, actor_type, actor_public_id, admin_reason_code, previous_rating, new_rating, previous_body, new_body, revised_at)
       VALUES (gen_random_uuid(), $1, 2, 'amended', 'reviewer', 'WS-2000000002', NULL, 4, 3, 'جيّد', 'متوسط', '2026-06-02T00:00:00Z'),
              (gen_random_uuid(), $1, 3, 'retracted', 'admin', 'WS-9000000001', 'policy_violation', 3, NULL, 'متوسط', NULL, '2026-06-09T00:00:00Z')`,
      [CHAINED],
    );

    await applySqlFile(db, `${AUDIT_TAG}.sql`);
  });

  afterAll(async () => {
    await db?.end().catch(() => undefined);
    if (!DATABASE_URL) return;
    const admin = new pg.Client({ connectionString: withDatabase(DATABASE_URL, "postgres") });
    await admin.connect();
    await admin.query(`DROP DATABASE IF EXISTS ${dbName} WITH (FORCE)`);
    await admin.end();
  });

  it("كلُّ صفٍّ قائمٍ نال بصمتَه، والمراجعاتُ متسلسلةٌ من بصمةِ التأسيس، ولا مشكلةَ في التدقيق", async () => {
    const { rows: reviews } = await db.query(`SELECT review_id::text AS id, genesis_hash FROM customer_reviews ORDER BY review_id`);
    expect(reviews).toHaveLength(2);
    for (const r of reviews) expect(r.genesis_hash).toMatch(/^[0-9a-f]{64}$/u);
    const genesis = reviews.find((r) => r.id === CHAINED)!.genesis_hash;
    const { rows: chain } = await db.query(
      `SELECT revision, prev_hash, entry_hash FROM customer_review_revisions WHERE review_id = $1 ORDER BY revision`,
      [CHAINED],
    );
    expect(chain.map((r) => r.revision)).toEqual([2, 3]);
    expect(chain[0].prev_hash).toBe(genesis);
    expect(chain[1].prev_hash).toBe(chain[0].entry_hash);
    const { rows: problems } = await db.query(`SELECT * FROM customer_review_audit_problems()`);
    expect(problems).toEqual([]);
  });

  it("بعدَ الترقيةِ تُضافُ المراجعةُ الجديدةُ على رأسِ السلسلةِ المُعبَّأة", async () => {
    await db.query(`UPDATE customer_reviews SET rating = 4, revision = 2, revised_at = '2026-06-02T00:00:00Z' WHERE review_id = $1`, [LONE]);
    await db.query(
      `INSERT INTO customer_review_revisions (revision_id, review_id, revision, action, actor_type, actor_public_id, previous_rating, new_rating, previous_body, new_body, revised_at)
       VALUES (gen_random_uuid(), $1, 2, 'amended', 'reviewer', 'WS-2000000001', 5, 4, 'ممتاز', 'ممتاز', '2026-06-02T00:00:00Z')`,
      [LONE],
    );
    const { rows: problems } = await db.query(`SELECT * FROM customer_review_audit_problems()`);
    expect(problems).toEqual([]);
  });

  it("التراجعُ يرفضُ ما دامت تقييماتٌ موجودة — فلا تُسقَطُ البصماتُ بصمت", async () => {
    await expect(applySqlFile(db, `${AUDIT_TAG}.down.sql`)).rejects.toThrow();
    const { rows } = await db.query(
      `SELECT count(*)::int AS n FROM information_schema.columns WHERE table_name = 'customer_reviews' AND column_name = 'genesis_hash'`,
    );
    expect(rows[0].n).toBe(1);
  });
});
