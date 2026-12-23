/**
 * تقييماتُ العملاءِ للمتاجر فوق Postgres وعبر حدِّ Fastify الحقيقيّ (ADR-078 · CLM-0760 · M5-16).
 *
 * ما يُثبته هذا الملفُّ وحدَه:
 *  - المُقيِّمُ من `obo` الرمز: تعديلُ تقييمِ غيرِه `404`، وتقييمٌ بلا `obo` يُرفض قبل المخزن؛
 *  - تقييمٌ نشطٌ واحدٌ لكلِّ عميلٍ في كلِّ متجر — حتى في سباقٍ متزامن (القيدُ في القاعدة)؛
 *  - المالكُ وطاقمُه النشطُ لا يقيّمون متجرَهم، ولا تقييمَ لمتجرٍ غيرِ معتمَد؛
 *  - المدّةُ: غيرُ مضبوطةٍ ⇒ التعديلُ الذاتيُّ مُعطَّل؛ مضبوطةٌ ⇒ يُقبل داخلها ويُرفض بعدها
 *    بـ`window_closed_at`، والمسارُ الإداريُّ يمرّ بعدها بسببٍ من القائمة؛
 *  - التعارضُ بـ`expected_revision` — كاتبان متزامنان: واحدٌ يمرّ والثاني `409` بلا كتابةٍ ثانية؛
 *  - السجلُّ الإلحاقيُّ يحفظ النصَّ السابقَ والفاعلَ وسببَه؛
 *  - إشاراتُ CORE: تُكتب فقط مع موضوعٍ ومستأجر، والتعديلُ = سحبُ المرجعِ القديمِ ثمّ تقييمُ الجديد،
 *    والمُرحِّلُ يحفظ الترتيبَ لكلِّ تقييمٍ ويُميت الرفضَ الدائمَ ويُعيد العابر.
 *
 *  - لا تقييمَ بلا شراءٍ مكتملٍ يتحقّق منه الخادم (CLM-0765): المرجعُ يُقرأ من مُتحقِّقٍ، والطلبُ
 *    لعميلٍ آخر أو لمتجرٍ آخر أو غيرُ مُسلَّمٍ أو مُستردٌّ يُرفض بلا صفّ، وتعذُّرُ التحقّقِ `503`؛
 *  - السحبُ ثمّ إعادةُ التقديم لا يفتحان المدّة: البدايةُ تُورَث، وبعد انقضائها لا تقييمَ جديد.
 *
 * حدٌّ مُعلَن: خدمةُ التسليمِ هنا مُتحقِّقٌ بديلٌ في العمليّة (`FakeStoreOrders`) — ومحوِّلُ HTTP
 * الحقيقيُّ مُثبَتٌ في `customer-review.test.ts` بعقدِ `GET /store-orders/{id}`.
 * وCORE هنا مُرسِلٌ بديلٌ في العمليّة. الإرسالُ الحقيقيُّ إلى `POST /v1/events`
 * وقبولُ CORE للغلافين مُثبَتٌ في `core-e2e` بالبانيَين نفسيهما — لا يُدّعى هنا تكاملٌ إنتاجيّ.
 */
import type { FastifyInstance, LightMyRequestResponse } from "fastify";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";

import { InMemoryServiceTokenReplayGuard } from "@wasla/service-auth";

import { MarketplaceCatalogService } from "../app/catalog.js";
import { MarketplaceCustomerReviewService, type StoreOrderVerifier } from "../app/customer-reviews.js";
import { MarketplaceProductService } from "../app/products.js";
import { ReviewSignalRelay, type ReviewSignalSendOutcome } from "../app/review-signal-relay.js";
import { MarketplaceStoreService } from "../app/stores.js";
import type { CoreReviewSignalRecord } from "../db/customer-reviews.js";
import { MarketplaceUnitOfWork } from "../db/unit-of-work.js";
import type { VerifiedStoreOrder } from "../domain/customer-review.js";
import type { Clock } from "../domain/time.js";
import { createMarketplaceApp } from "../http/app.js";
import { reviewSignalEnvelope } from "../http/core-review-signal-sender.js";
import { ALL_MARKETPLACE_SCOPES, createTestKeyRegistry, signFor } from "./service-identity-support.js";
import { MEMBER, MODERATOR, OTHER_OWNER, OWNER, PG_ENABLED, resetData, seedLeafCategory, setupPostgres, type PgFixture } from "./pg-harness.js";

const CATEGORY = "electronics-phones";
const SLUG = "jeddah-dates";
const CUSTOMER = "WS-2000000001";
const CUSTOMER_2 = "WS-2000000002";
const ADMIN = "WS-9000000009";
const CORE_OWNER = "11111111-1111-4111-8111-111111111111";
const ORG = "e83f50cc-5808-4873-b58a-722cc3f58070";

class MovableClock implements Clock {
  constructor(private current: string) {}
  now(): string {
    return this.current;
  }
  set(iso: string): void {
    this.current = iso;
  }
}

/** طلباتُ متاجرَ كما «تعرفها» خدمةُ التسليم — بديلٌ في العمليّة، والحكمُ عليها في السوق. */
class FakeStoreOrders implements StoreOrderVerifier {
  readonly orders = new Map<string, VerifiedStoreOrder>();
  failing = false;
  calls = 0;
  readonly askedFor: string[] = [];
  async findStoreOrder(orderPublicId: string, onBehalfOf: { readonly publicId: string }): Promise<VerifiedStoreOrder | undefined> {
    this.calls += 1;
    this.askedFor.push(onBehalfOf.publicId);
    if (this.failing) throw new Error("delivery down");
    return this.orders.get(orderPublicId);
  }
  place(order: Partial<VerifiedStoreOrder> & { readonly customerPublicId: string }): string {
    const orderPublicId = order.orderPublicId ?? `WS-4${String(++orderSeed).padStart(9, "0")}`;
    this.orders.set(orderPublicId, {
      orderPublicId,
      storeSlug: SLUG,
      fulfillmentState: "delivered",
      paymentState: "captured",
      ...order,
    });
    return orderPublicId;
  }
}

let orderSeed = 0;
let keySeed = 0;
const idemKey = () => `idem-cr-${String(++keySeed).padStart(8, "0")}`;

describe.skipIf(!PG_ENABLED)("ADR-078 · تقييماتُ العملاءِ فوق Postgres", () => {
  let pg: PgFixture;
  let app: FastifyInstance;
  let keys: ReturnType<typeof createTestKeyRegistry>;
  let clock: MovableClock;
  let uow: MarketplaceUnitOfWork;
  let orders: FakeStoreOrders;

  beforeAll(async () => {
    pg = await setupPostgres();
  });
  afterEach(async () => {
    await app?.close();
  });
  afterAll(async () => {
    await pg?.close();
  });

  async function build(
    config: { windowHours?: number; organization?: string; noVerifier?: boolean } = {},
  ): Promise<void> {
    await resetData(pg.pool);
    await seedLeafCategory(pg.stores, CATEGORY);
    clock = new MovableClock("2026-06-01T00:00:00.000Z");
    uow = new MarketplaceUnitOfWork(pg.db);
    const deps = { uow, clock };
    keys = createTestKeyRegistry();
    orders = new FakeStoreOrders();
    app = createMarketplaceApp({
      mode: "postgres",
      services: {
        stores: new MarketplaceStoreService(deps),
        products: new MarketplaceProductService(deps),
        catalog: new MarketplaceCatalogService(deps),
        customerReviews: new MarketplaceCustomerReviewService({
          ...deps,
          ...(config.windowHours === undefined ? {} : { reviewRevisionWindowHours: config.windowHours }),
          ...(config.organization === undefined ? {} : { coreOrganizationId: config.organization }),
          ...(config.noVerifier === true ? {} : { storeOrders: orders }),
        }),
      },
      serviceIdentity: { keys, replayGuard: new InMemoryServiceTokenReplayGuard() },
    });
    await app.ready();
  }

  async function call(
    method: "GET" | "POST",
    url: string,
    opts: { obo?: string; body?: unknown; scopes?: readonly string[]; key?: string } = {},
  ): Promise<LightMyRequestResponse> {
    return await app.inject({
      method,
      url,
      headers: {
        ...signFor(method, url, {
          keys,
          serviceName: "partner-bot",
          ...(opts.obo === undefined ? {} : { onBehalfOfPublicId: opts.obo }),
          ...(opts.scopes === undefined ? {} : { scopes: opts.scopes }),
        }),
        ...(method === "POST" ? { "idempotency-key": opts.key ?? idemKey(), "content-type": "application/json" } : {}),
      },
      ...(opts.body === undefined ? {} : { payload: JSON.stringify(opts.body) }),
    });
  }

  async function approvedStore(opts: { coreOwner?: string } = {}): Promise<void> {
    const registered = await call("POST", "/stores", {
      obo: OWNER,
      body: { owner_public_id: OWNER, store_slug: SLUG, title_ar: "تمور جدة", category_slug: CATEGORY },
    });
    expect(registered.statusCode, registered.body).toBe(201);
    const requested = await call("POST", `/stores/${SLUG}/review-requests`, {
      obo: OWNER,
      body: { requested_by_public_id: OWNER },
    });
    expect(requested.statusCode, requested.body).toBe(201);
    const decided = await call("POST", `/stores/${SLUG}/decisions`, {
      body: { decision: "approved", actor_type: "moderator", actor_public_id: MODERATOR },
    });
    expect(decided.statusCode, decided.body).toBe(201);
    if (opts.coreOwner !== undefined) {
      // الربطُ بـCORE يمرّ في مسارِه المُثبَتِ بالتحقّق (core-owner-http)؛ هنا نكتبه مباشرةً لأنّ
      // موضوعَ هذا الملفِّ لقطةُ المالكِ لحظةَ التقييم لا التحقّقُ من الهويّة.
      await pg.pool.query(`UPDATE stores SET core_owner_identity_id = $1 WHERE slug = $2`, [opts.coreOwner, SLUG]);
    }
  }

  /**
   * تقديمُ تقييم. ما لم يحمل الجسمُ `order_public_id` يُوضع له طلبٌ مكتملٌ للعميلِ نفسِه في هذا
   * المتجر — فيبقى كلُّ اختبارٍ سابقٍ يقيس ما كان يقيسه، واختباراتُ CLM-0765 تضع طلبَها بنفسها.
   */
  async function submit(obo = CUSTOMER, body: unknown = { rating: 4, body: "تمرٌ ممتاز" }, key?: string) {
    const withOrder =
      typeof body === "object" && body !== null && !("order_public_id" in body)
        ? { order_public_id: orders.place({ customerPublicId: obo }), ...body }
        : body;
    return await call("POST", `/stores/${SLUG}/customer-reviews`, { obo, body: withOrder, ...(key === undefined ? {} : { key }) });
  }

  async function signals(): Promise<ReadonlyArray<{ event_type: string; review_reference: string; status: string; organization_id: string; payload: Record<string, unknown> }>> {
    const { rows } = await pg.pool.query(
      `SELECT event_type, review_reference, status, organization_id::text AS organization_id, payload
         FROM customer_review_core_signals ORDER BY signal_sequence`,
    );
    return rows;
  }

  // --- الإنشاء -----------------------------------------------------------------

  it("يُنشئ تقييماً من `obo` ويُعيده؛ والإعادةُ بنفسِ المفتاحِ تُعيد الجوابَ المحفوظ بلا صفٍّ ثانٍ", async () => {
    await build();
    await approvedStore();
    const key = idemKey();
    const order = orders.place({ customerPublicId: CUSTOMER });
    const first = await submit(CUSTOMER, { order_public_id: order, rating: 5, body: "رائع" }, key);
    expect(first.statusCode, first.body).toBe(201);
    const review = first.json();
    expect(review).toMatchObject({ reviewer_public_id: CUSTOMER, rating: 5, body: "رائع", status: "active", revision: 1, revised_at: null, retracted_at: null });
    // مرجعُ الطلبِ داخليٌّ: لا يظهر في المورد (التقييماتُ تُقرأ علناً).
    expect(review).not.toHaveProperty("order_public_id");
    // والإعادةُ تُجاب بالمحفوظِ ولو تعطّل التسليم — الحرسُ قبل التحقّق.
    orders.failing = true;
    const callsBefore = orders.calls;
    const replay = await submit(CUSTOMER, { order_public_id: order, rating: 5, body: "رائع" }, key);
    expect(orders.calls).toBe(callsBefore);
    expect(replay.statusCode, replay.body).toBe(201);
    expect(replay.json()).toEqual(review);
    const { rows } = await pg.pool.query(`SELECT count(*)::int AS n FROM customer_reviews`);
    expect(rows[0].n).toBe(1);
  });

  it("تقييمٌ نشطٌ ثانٍ للعميلِ نفسِه `409 CUSTOMER_REVIEW_ALREADY_EXISTS` — وفي سباقٍ متزامنٍ يمرّ واحدٌ فقط", async () => {
    await build();
    await approvedStore();
    const results = await Promise.all([submit(), submit(), submit(), submit()]);
    const statuses = results.map((r) => r.statusCode).sort();
    expect(statuses).toEqual([201, 409, 409, 409]);
    for (const r of results.filter((x) => x.statusCode === 409)) expect(r.json().error.code).toBe("CUSTOMER_REVIEW_ALREADY_EXISTS");
    const { rows } = await pg.pool.query(`SELECT count(*)::int AS n FROM customer_reviews`);
    expect(rows[0].n).toBe(1);
  });

  // R-124-1 (CLM-0847): السباقُ الرباعيُّ مكرَّراً 200 مرّةً بلا مدّةٍ مضبوطة (المسارُ الذي كان يرمي
  // 422 حين يرى الكاتبُ صفَّ منافسِه في قراءةِ المدّةِ ولا يراه في قراءةِ «النشط»). الجوابُ دائماً
  // `[201, 409, 409, 409]` بـ`CUSTOMER_REVIEW_ALREADY_EXISTS`، ولا 422 إطلاقاً.
  it("R-124-1: السباقُ الرباعيُّ 200 مرّةً — دائماً `[201, 409, 409, 409]` ولا 422", async () => {
    await build();
    await approvedStore();
    const seen = new Map<string, number>();
    for (let round = 0; round < 200; round += 1) {
      const reviewer = `WS-3${String(round).padStart(9, "0")}`;
      const results = await Promise.all([submit(reviewer), submit(reviewer), submit(reviewer), submit(reviewer)]);
      const statuses = results.map((r) => r.statusCode).sort();
      const key = statuses.join(",");
      seen.set(key, (seen.get(key) ?? 0) + 1);
      expect(statuses, `round ${round}: ${results.map((r) => r.body).join(" | ")}`).toEqual([201, 409, 409, 409]);
      for (const r of results.filter((x) => x.statusCode === 409)) expect(r.json().error.code).toBe("CUSTOMER_REVIEW_ALREADY_EXISTS");
    }
    expect([...seen.keys()]).toEqual(["201,409,409,409"]);
    const { rows } = await pg.pool.query(`SELECT count(*)::int AS n, count(DISTINCT reviewer_public_id)::int AS r FROM customer_reviews`);
    expect(rows[0]).toEqual({ n: 200, r: 200 });
  }, 180_000);

  it("المالكُ وعضوُ الطاقمِ النشطُ `422 CUSTOMER_REVIEW_SELF_REVIEW` ولو بطلبٍ مكتملٍ باسمهم (CLM-0765)؛ ومالكُ متجرٍ آخرَ يُقيِّم", async () => {
    await build();
    await approvedStore();
    const added = await call("POST", `/stores/${SLUG}/staff`, {
      obo: OWNER,
      body: { member_public_id: MEMBER, role: "staff", added_by_public_id: OWNER },
    });
    expect(added.statusCode, added.body).toBe(201);
    for (const actor of [OWNER, MEMBER]) {
      const res = await submit(actor);
      expect(res.statusCode, res.body).toBe(422);
      expect(res.json().error.code).toBe("CUSTOMER_REVIEW_SELF_REVIEW");
    }
    const outsider = await call("POST", `/stores/${SLUG}/customer-reviews`, { obo: OTHER_OWNER, body: { order_public_id: orders.place({ customerPublicId: OTHER_OWNER }), rating: 3 } });
    expect(outsider.statusCode, outsider.body).toBe(201);
  });

  it("متجرٌ غيرُ معتمَدٍ لا يُقيَّم (`STORE_NOT_APPROVED`) ومتجرٌ مجهولٌ `404`", async () => {
    await build();
    const registered = await call("POST", "/stores", {
      obo: OWNER,
      body: { owner_public_id: OWNER, store_slug: SLUG, title_ar: "تمور جدة", category_slug: CATEGORY },
    });
    expect(registered.statusCode).toBe(201);
    const draft = await submit();
    expect(draft.statusCode, draft.body).toBe(422);
    expect(draft.json().error.code).toBe("STORE_NOT_APPROVED");
    const unknown = await call("POST", `/stores/nowhere-store/customer-reviews`, {
      obo: CUSTOMER,
      body: { order_public_id: orders.place({ customerPublicId: CUSTOMER }), rating: 3 },
    });
    expect(unknown.statusCode).toBe(404);
  });

  it("الحدّ: نجومٌ خارجَ 1..5 ونصٌّ فوق 2000 ومفتاحٌ زائدٌ `400`؛ وبلا `obo` يُرفض قبل المخزن؛ وبلا صلاحيّةٍ `403`", async () => {
    await build();
    await approvedStore();
    for (const body of [{ rating: 0 }, { rating: 6 }, { rating: 4.5 }, { rating: 4, body: "x".repeat(2001) }, { rating: 4, reviewer_public_id: CUSTOMER }]) {
      const res = await submit(CUSTOMER, body);
      expect(res.statusCode, JSON.stringify(body)).toBe(400);
    }
    const anonymous = await call("POST", `/stores/${SLUG}/customer-reviews`, {
      body: { order_public_id: orders.place({ customerPublicId: CUSTOMER }), rating: 4 },
    });
    expect([400, 401, 403]).toContain(anonymous.statusCode);
    const noScope = await call("POST", `/stores/${SLUG}/customer-reviews`, {
      obo: CUSTOMER,
      body: { order_public_id: orders.place({ customerPublicId: CUSTOMER }), rating: 4 },
      scopes: ALL_MARKETPLACE_SCOPES.filter((s) => s !== "marketplace:customer-review:write"),
    });
    expect(noScope.statusCode).toBe(403);
    const { rows } = await pg.pool.query(`SELECT count(*)::int AS n FROM customer_reviews`);
    expect(rows[0].n).toBe(0);
  });

  // --- المدّة والتعديل ----------------------------------------------------------

  it("بلا مدّةٍ مضبوطةٍ التعديلُ والسحبُ الذاتيّان `422 CUSTOMER_REVIEW_REVISION_DISABLED`", async () => {
    await build();
    await approvedStore();
    const review = (await submit()).json();
    const amend = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, {
      obo: CUSTOMER,
      body: { expected_revision: 1, rating: 2 },
    });
    expect(amend.statusCode, amend.body).toBe(422);
    expect(amend.json().error.code).toBe("CUSTOMER_REVIEW_REVISION_DISABLED");
    const retract = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/retract`, {
      obo: CUSTOMER,
      body: { expected_revision: 1 },
    });
    expect(retract.json().error.code).toBe("CUSTOMER_REVIEW_REVISION_DISABLED");
  });

  it("داخلَ المدّةِ يُعدَّل ويُسجَّل النصُّ السابق؛ وبعدها `422 WINDOW_CLOSED` مع `window_closed_at`", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 4, body: "جيّد" })).json();
    clock.set("2026-06-03T23:59:59.000Z");
    const amended = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, {
      obo: CUSTOMER,
      body: { expected_revision: 1, rating: 2, body: "تغيّر رأيي" },
    });
    expect(amended.statusCode, amended.body).toBe(200);
    expect(amended.json()).toMatchObject({ rating: 2, body: "تغيّر رأيي", revision: 2, revised_at: "2026-06-03T23:59:59.000Z" });

    clock.set("2026-06-04T00:00:00.000Z");
    const late = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, {
      obo: CUSTOMER,
      body: { expected_revision: 2, rating: 3 },
    });
    expect(late.statusCode, late.body).toBe(422);
    expect(late.json().error.code).toBe("CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED");
    expect(late.json().error.details).toMatchObject({ window_hours: 72, window_closed_at: "2026-06-04T00:00:00.000Z" });

    const revisions = await call("GET", `/stores/${SLUG}/customer-reviews/${review.review_id}/revisions`);
    expect(revisions.statusCode, revisions.body).toBe(200);
    expect(revisions.json().revisions).toEqual([
      expect.objectContaining({
        revision: 2,
        action: "amended",
        actor_type: "reviewer",
        actor_public_id: CUSTOMER,
        admin_reason_code: null,
        previous_rating: 4,
        new_rating: 2,
        previous_body: "جيّد",
        new_body: "تغيّر رأيي",
      }),
    ]);
  });

  it("تقييمُ غيرِك `404`؛ والمراجعةُ القديمةُ `409 REVISION_STALE` بـ`current_revision`؛ وتعديلٌ بلا تغييرٍ `400`", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 4 })).json();
    const foreign = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, {
      obo: CUSTOMER_2,
      body: { expected_revision: 1, rating: 1 },
    });
    expect(foreign.statusCode).toBe(404);
    expect(foreign.json().error.code).toBe("CUSTOMER_REVIEW_NOT_FOUND");
    const noop = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, {
      obo: CUSTOMER,
      body: { expected_revision: 1, rating: 4 },
    });
    expect(noop.statusCode).toBe(400);
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, { obo: CUSTOMER, body: { expected_revision: 1, rating: 3 } })).statusCode).toBe(200);
    const stale = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, {
      obo: CUSTOMER,
      body: { expected_revision: 1, rating: 5 },
    });
    expect(stale.statusCode).toBe(409);
    expect(stale.json().error).toMatchObject({ code: "CUSTOMER_REVIEW_REVISION_STALE", details: { current_revision: 2 } });
    const badId = await call("POST", `/stores/${SLUG}/customer-reviews/not-a-uuid/amend`, { obo: CUSTOMER, body: { expected_revision: 1, rating: 5 } });
    expect(badId.statusCode).toBe(400);
  });

  it("كاتبان متزامنان على المراجعةِ نفسِها: واحدٌ يمرّ والآخرُ `409` — ولا صفَّين في السجلّ", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 4 })).json();
    const url = `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`;
    const results = await Promise.all([
      call("POST", url, { obo: CUSTOMER, body: { expected_revision: 1, rating: 1 } }),
      call("POST", url, { obo: CUSTOMER, body: { expected_revision: 1, rating: 2 } }),
      call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/retract`, { obo: CUSTOMER, body: { expected_revision: 1 } }),
    ]);
    expect(results.filter((r) => r.statusCode === 200)).toHaveLength(1);
    expect(results.filter((r) => r.statusCode === 409)).toHaveLength(2);
    const { rows } = await pg.pool.query(`SELECT count(*)::int AS n FROM customer_review_revisions`);
    expect(rows[0].n).toBe(1);
  });

  it("السحبُ نهائيّ: كلُّ فعلٍ بعده `409 CUSTOMER_REVIEW_RETRACTED`، والعميلُ يستطيع تقييماً جديداً", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const review = (await submit()).json();
    const retracted = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/retract`, {
      obo: CUSTOMER,
      body: { expected_revision: 1 },
    });
    expect(retracted.statusCode, retracted.body).toBe(200);
    expect(retracted.json()).toMatchObject({ status: "retracted", revision: 2, retracted_at: "2026-06-01T00:00:00.000Z" });
    const again = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, {
      obo: CUSTOMER,
      body: { expected_revision: 2, rating: 1 },
    });
    expect(again.statusCode).toBe(409);
    expect(again.json().error.code).toBe("CUSTOMER_REVIEW_RETRACTED");
    expect((await submit(CUSTOMER, { rating: 2 })).statusCode).toBe(201);
    const active = await call("GET", `/stores/${SLUG}/customer-reviews?status=active`);
    expect(active.json().reviews).toHaveLength(1);
    const all = await call("GET", `/stores/${SLUG}/customer-reviews`);
    expect(all.json().reviews).toHaveLength(2);
  });

  // --- المسار الإداري -----------------------------------------------------------

  it("المسارُ الإداريُّ يمرّ بعد المدّةِ بسببٍ من القائمة، ويُسجَّل `actor_type=admin` وسببُه؛ وبلا صلاحيّةِ الاعتدالِ `403`", async () => {
    await build({ windowHours: 24 });
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 1, body: "كلامٌ مسيء" })).json();
    clock.set("2026-06-10T00:00:00.000Z");
    const url = `/stores/${SLUG}/customer-reviews/${review.review_id}/admin-revisions`;
    const denied = await call("POST", url, {
      obo: ADMIN,
      body: { action: "retracted", expected_revision: 1, reason_code: "abusive_content" },
      scopes: ALL_MARKETPLACE_SCOPES.filter((s) => s !== "marketplace:customer-review:moderate"),
    });
    expect(denied.statusCode).toBe(403);
    const badReason = await call("POST", url, { obo: ADMIN, body: { action: "retracted", expected_revision: 1, reason_code: "because" } });
    expect(badReason.statusCode).toBe(400);
    const withRating = await call("POST", url, { obo: ADMIN, body: { action: "retracted", expected_revision: 1, reason_code: "abusive_content", rating: 3 } });
    expect(withRating.statusCode).toBe(400);
    const ok = await call("POST", url, { obo: ADMIN, body: { action: "retracted", expected_revision: 1, reason_code: "abusive_content" } });
    expect(ok.statusCode, ok.body).toBe(200);
    expect(ok.json().status).toBe("retracted");
    const revisions = (await call("GET", `/stores/${SLUG}/customer-reviews/${review.review_id}/revisions`)).json().revisions;
    expect(revisions).toEqual([
      expect.objectContaining({ action: "retracted", actor_type: "admin", actor_public_id: ADMIN, admin_reason_code: "abusive_content", previous_rating: 1, new_rating: null, previous_body: "كلامٌ مسيء", new_body: null }),
    ]);
    const readNoScope = await call("GET", `/stores/${SLUG}/customer-reviews/${review.review_id}/revisions`, {
      scopes: ALL_MARKETPLACE_SCOPES.filter((s) => s !== "marketplace:customer-review:moderate"),
    });
    expect(readNoScope.statusCode).toBe(403);
  });

  it("تعديلٌ إداريٌّ يتطلّب النجوم ويعمل حتى مع مدّةٍ غيرِ مضبوطة", async () => {
    await build();
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 2, body: "رقم جوالي 05xxxxxxxx" })).json();
    const url = `/stores/${SLUG}/customer-reviews/${review.review_id}/admin-revisions`;
    expect((await call("POST", url, { obo: ADMIN, body: { action: "amended", expected_revision: 1, reason_code: "data_correction" } })).statusCode).toBe(400);
    const ok = await call("POST", url, { obo: ADMIN, body: { action: "amended", expected_revision: 1, reason_code: "data_correction", rating: 2, body: "[حُذفت بياناتٌ شخصيّة]" } });
    expect(ok.statusCode, ok.body).toBe(200);
    expect(ok.json()).toMatchObject({ rating: 2, body: "[حُذفت بياناتٌ شخصيّة]", revision: 2 });
  });

  // --- القراءة ------------------------------------------------------------------

  it("القائمةُ بترقيمٍ ثابت: الأحدثُ أوّلاً، والصفحةُ الثانيةُ لا تكرّر ولا تُسقط، والموضعُ المشوّهُ `400`", async () => {
    await build();
    await approvedStore();
    const reviewers = ["WS-3000000001", "WS-3000000002", "WS-3000000003", "WS-3000000004", "WS-3000000005"];
    for (const [index, reviewer] of reviewers.entries()) {
      clock.set(`2026-06-0${index + 1}T00:00:00.000Z`);
      expect((await submit(reviewer, { rating: (index % 5) + 1 })).statusCode).toBe(201);
    }
    const first = (await call("GET", `/stores/${SLUG}/customer-reviews?limit=2`)).json();
    expect(first.reviews.map((r: { reviewer_public_id: string }) => r.reviewer_public_id)).toEqual(["WS-3000000005", "WS-3000000004"]);
    const seen = [...first.reviews];
    let cursor: string | null = first.next_cursor;
    while (cursor !== null) {
      const page = (await call("GET", `/stores/${SLUG}/customer-reviews?limit=2&cursor=${encodeURIComponent(cursor)}`)).json();
      seen.push(...page.reviews);
      cursor = page.next_cursor;
    }
    expect(seen.map((r) => r.reviewer_public_id)).toEqual([...reviewers].reverse());
    expect((await call("GET", `/stores/${SLUG}/customer-reviews?cursor=%%%`)).statusCode).toBe(400);
    expect((await call("GET", `/stores/${SLUG}/customer-reviews?status=deleted`)).statusCode).toBe(400);
    expect((await call("GET", `/stores/${SLUG}/customer-reviews?sort=rating`)).statusCode).toBe(400);
  });

  // --- إشاراتُ CORE والمُرحِّل --------------------------------------------------

  it("بلا مالكٍ مربوطٍ في CORE أو بلا مستأجرٍ مضبوطٍ لا تُكتب إشارة", async () => {
    await build({ organization: ORG });
    await approvedStore();
    expect((await submit()).statusCode).toBe(201);
    expect(await signals()).toHaveLength(0);

    await build({ windowHours: 72 });
    await approvedStore({ coreOwner: CORE_OWNER });
    expect((await submit()).statusCode).toBe(201);
    expect(await signals()).toHaveLength(0);
  });

  it("الإنشاءُ يكتب `rated`، والتعديلُ يكتب `retracted` للمرجعِ القديمِ ثمّ `rated` للجديد، والسحبُ `retracted` — بحمولاتٍ يقبلها بانيا الغلاف", async () => {
    await build({ windowHours: 72, organization: ORG });
    await approvedStore({ coreOwner: CORE_OWNER });
    const review = (await submit(CUSTOMER, { rating: 4, body: "نصٌّ لا يغادر Market" })).json();
    const id = review.review_id as string;
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${id}/amend`, { obo: CUSTOMER, body: { expected_revision: 1, rating: 2 } })).statusCode).toBe(200);
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${id}/retract`, { obo: CUSTOMER, body: { expected_revision: 2 } })).statusCode).toBe(200);
    const rows = await signals();
    expect(rows.map((r) => [r.event_type, r.review_reference])).toEqual([
      ["market.review.rated", `${id}:1`],
      ["market.review.retracted", `${id}:1`],
      ["market.review.rated", `${id}:2`],
      ["market.review.retracted", `${id}:2`],
    ]);
    expect(rows.every((r) => r.organization_id === ORG && r.status === "pending")).toBe(true);
    expect(rows[0]?.payload).toEqual({
      review_reference: `${id}:1`,
      organization_id: ORG,
      subject_type: "identity",
      subject_id: CORE_OWNER,
      rating: 4,
      rated_at: "2026-06-01T00:00:00.000Z",
    });
    expect(JSON.stringify(rows)).not.toContain("نصٌّ لا يغادر Market");
    expect(rows[1]?.payload["reason"]).toBe("reviewer_superseded_by_amendment");
    expect(rows[3]?.payload["reason"]).toBe("reviewer_retracted");
    // كلُّ صفٍّ يُبنى غلافاً صالحاً بالبانيَين المنشورَين، بمُعرِّفِ حدثِ الصفِّ نفسِه.
    const claimed = await uow.read(async ({ stores }) => await stores.customerReviews.listSignals(id));
    for (const signal of claimed) {
      const envelope = reviewSignalEnvelope(signal);
      expect(envelope.event_id).toBe(signal.eventId);
      expect(envelope.event_type).toBe(signal.eventType);
    }
  });

  it("المُرحِّلُ يحفظ الترتيبَ لكلِّ تقييم: العابرُ يُعاد بتراجعٍ، والدائمُ يُميت ويوقف ما بعده لتقييمِه وحدَه", async () => {
    await build({ windowHours: 72, organization: ORG });
    await approvedStore({ coreOwner: CORE_OWNER });
    const a = (await submit(CUSTOMER, { rating: 4 })).json().review_id as string;
    const b = (await submit(CUSTOMER_2, { rating: 5 })).json().review_id as string;
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${a}/amend`, { obo: CUSTOMER, body: { expected_revision: 1, rating: 1 } })).statusCode).toBe(200);
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${b}/retract`, { obo: CUSTOMER_2, body: { expected_revision: 1 } })).statusCode).toBe(200);

    const sent: string[] = [];
    let mode: "transient-a" | "permanent-a" | "ok" = "transient-a";
    const sender = {
      async send(signal: CoreReviewSignalRecord): Promise<ReviewSignalSendOutcome> {
        if (signal.reviewId === a && mode === "transient-a") return { kind: "transient", error: "core 503" };
        if (signal.reviewId === a && mode === "permanent-a") return { kind: "permanent", error: "core 422 invalid" };
        sent.push(`${signal.eventType}@${signal.reviewReference}`);
        return { kind: "accepted" };
      },
    };
    const relay = new ReviewSignalRelay({ uow, clock, sender, batchSize: 10, baseDelaySeconds: 30 });

    // الدفعة 1: إشارةُ A الأولى عابرةٌ فتُعاد؛ B تُرسَل كاملةً بالترتيب، وما بعد A الأولى لا يُحجز.
    const firstRun = await relay.drain();
    expect(firstRun.retried).toBe(1);
    expect(sent).toEqual([`market.review.rated@${b}:1`, `market.review.retracted@${b}:1`]);
    const { rows: retryRows } = await pg.pool.query(
      `SELECT attempts, next_attempt_at, last_error FROM customer_review_core_signals WHERE review_reference = $1 AND event_type = 'market.review.rated'`,
      [`${a}:1`],
    );
    expect(retryRows[0]).toMatchObject({ attempts: 1, last_error: "core 503" });
    expect(new Date(retryRows[0].next_attempt_at).toISOString()).toBe("2026-06-01T00:00:30.000Z");

    // قبل موعدِ الإعادةِ لا شيء؛ بعده تُرسَل A بالترتيب.
    expect((await relay.drain()).claimed).toBe(0);
    clock.set("2026-06-01T00:01:00.000Z");
    mode = "ok";
    await relay.drain();
    expect(sent.slice(2)).toEqual([`market.review.rated@${a}:1`, `market.review.retracted@${a}:1`, `market.review.rated@${a}:2`]);
    const statuses = (await signals()).map((r) => r.status);
    expect(statuses.every((s) => s === "submitted")).toBe(true);
  });

  it("رفضٌ دائمٌ يُميت الإشارةَ ويوقف ما بعدها لذلك التقييمِ وحدَه حتى يعالجها مُشغِّل", async () => {
    await build({ windowHours: 72, organization: ORG });
    await approvedStore({ coreOwner: CORE_OWNER });
    const a = (await submit(CUSTOMER, { rating: 4 })).json().review_id as string;
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${a}/retract`, { obo: CUSTOMER, body: { expected_revision: 1 } })).statusCode).toBe(200);
    const b = (await submit(CUSTOMER_2, { rating: 5 })).json().review_id as string;
    const sender = {
      async send(signal: CoreReviewSignalRecord): Promise<ReviewSignalSendOutcome> {
        return signal.reviewId === a ? { kind: "permanent", error: "core 422" } : { kind: "accepted" };
      },
    };
    const report = await new ReviewSignalRelay({ uow, clock, sender }).drain();
    expect(report).toMatchObject({ deadLettered: 1, submitted: 1 });
    const rows = await signals();
    expect(rows.map((r) => [r.review_reference, r.event_type, r.status])).toEqual([
      [`${a}:1`, "market.review.rated", "dead_lettered"],
      [`${a}:1`, "market.review.retracted", "pending"],
      [`${b}:1`, "market.review.rated", "submitted"],
    ]);
    clock.set("2026-07-01T00:00:00.000Z");
    expect((await new ReviewSignalRelay({ uow, clock, sender }).drain()).claimed).toBe(0);
  });

  // --- CLM-0765: لا تقييمَ بلا شراءٍ مكتملٍ يتحقّق منه الخادم (التوجيه §5.2) ------------------

  async function reviewCount(): Promise<number> {
    const { rows } = await pg.pool.query(`SELECT count(*)::int AS n FROM customer_reviews`);
    return rows[0].n as number;
  }

  it("CLM-0765: طلبٌ مجهولٌ أو لعميلٍ آخر أو لمتجرٍ آخر = `422 PURCHASE_NOT_FOUND` بجوابٍ واحد، ولا صفّ", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const cases = {
      unknown: "WS-4999999999",
      otherCustomer: orders.place({ customerPublicId: CUSTOMER_2 }),
      otherStore: orders.place({ customerPublicId: CUSTOMER, storeSlug: "riyadh-coffee" }),
    };
    const bodies: string[] = [];
    for (const [label, order] of Object.entries(cases)) {
      const res = await submit(CUSTOMER, { order_public_id: order, rating: 5 });
      expect(res.statusCode, `${label}: ${res.body}`).toBe(422);
      expect(res.json().error.code, label).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_FOUND");
      bodies.push(JSON.stringify({ ...res.json().error, trace_id: undefined }));
    }
    // الجوابُ نفسُه للثلاثة: لا يُعرف منه أنّ طلبَ الغيرِ موجود.
    expect(new Set(bodies).size).toBe(1);
    expect(await reviewCount()).toBe(0);
    // يُسأل التسليمُ باسمِ المُقيِّمِ من `obo` في كلِّ مرّة — فيحكمُ هو أيضاً أنّه صاحبُ الطلب.
    expect(orders.askedFor.length).toBeGreaterThanOrEqual(3);
    expect(new Set(orders.askedFor)).toEqual(new Set([CUSTOMER]));
  });

  it("CLM-0765: غيرُ مُسلَّمٍ أو مُلغى أو غيرُ مُحصَّلٍ = `NOT_COMPLETED`؛ ومُستردٌّ أو قيدَه = `REFUNDED` — ولا صفّ", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const notCompleted = [
      { fulfillmentState: "placed" },
      { fulfillmentState: "dispatched" },
      { fulfillmentState: "cancelled", paymentState: "captured" },
      { fulfillmentState: "rejected" },
      { fulfillmentState: "failed" },
      { paymentState: "authorized" },
      { paymentState: "pending" },
    ];
    for (const state of notCompleted) {
      const order = orders.place({ customerPublicId: CUSTOMER, ...state });
      const res = await submit(CUSTOMER, { order_public_id: order, rating: 5 });
      expect(res.statusCode, JSON.stringify(state)).toBe(422);
      expect(res.json().error.code, JSON.stringify(state)).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_COMPLETED");
    }
    for (const paymentState of ["refunding", "refunded"]) {
      const order = orders.place({ customerPublicId: CUSTOMER, paymentState });
      const res = await submit(CUSTOMER, { order_public_id: order, rating: 5 });
      expect(res.statusCode, paymentState).toBe(422);
      expect(res.json().error.code, paymentState).toBe("CUSTOMER_REVIEW_PURCHASE_REFUNDED");
    }
    expect(await reviewCount()).toBe(0);
  });

  it("CLM-0765: لا يُصدَّق من العميلِ حالٌ ولا متجرٌ ولا مُقيِّم — حقولٌ مدسوسةٌ `400`", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const order = orders.place({ customerPublicId: CUSTOMER, fulfillmentState: "placed" });
    for (const smuggled of [{ fulfillment_state: "delivered" }, { payment_state: "captured" }, { verified_purchase: true }, { store_slug: SLUG }, { reviewer_public_id: CUSTOMER }]) {
      const res = await submit(CUSTOMER, { order_public_id: order, rating: 5, ...smuggled });
      expect(res.statusCode, JSON.stringify(smuggled)).toBe(400);
    }
    // وبلا مرجعِ طلبٍ أصلاً `400`.
    const bare = await call("POST", `/stores/${SLUG}/customer-reviews`, { obo: CUSTOMER, body: { rating: 5 } });
    expect(bare.statusCode).toBe(400);
    expect(await reviewCount()).toBe(0);
  });

  it("CLM-0765: بلا مُتحقِّقٍ أو مع تعطّلِه = `503 MARKETPLACE_UNAVAILABLE` (fail closed) — ولا صفّ", async () => {
    await build({ windowHours: 72, noVerifier: true });
    await approvedStore();
    const missing = await submit();
    expect(missing.statusCode, missing.body).toBe(503);
    expect(missing.json().error.code).toBe("MARKETPLACE_UNAVAILABLE");
    await app.close();
    await build({ windowHours: 72 });
    await approvedStore();
    orders.failing = true;
    const down = await submit();
    expect(down.statusCode, down.body).toBe(503);
    expect(down.json().error.code).toBe("MARKETPLACE_UNAVAILABLE");
    expect(await reviewCount()).toBe(0);
  });

  it("CLM-0765: طلبٌ واحدٌ لا يُبنى عليه تقييمان نشطان (`ux_customer_reviews_active_order`)", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const order = orders.place({ customerPublicId: CUSTOMER });
    expect((await submit(CUSTOMER, { order_public_id: order, rating: 4 })).statusCode).toBe(201);
    const { rows } = await pg.pool.query(`SELECT store_id, order_public_id FROM customer_reviews`);
    // حتى كاتبٌ يتجاوز الخدمةَ إلى القاعدة يصطدم بالقيد.
    await expect(
      pg.pool.query(
        `INSERT INTO customer_reviews (review_id, store_id, reviewer_public_id, rating, submitted_at, order_public_id, revision_window_started_at)
         VALUES (gen_random_uuid(), $1, $2, 3, now(), $3, now())`,
        [rows[0].store_id, CUSTOMER_2, order],
      ),
    ).rejects.toMatchObject({ constraint: "ux_customer_reviews_active_order" });
  });

  it("CLM-0765: السحبُ ثمّ إعادةُ التقديم لا يفتحان المدّة — البدايةُ تُورَث، والتعديلُ بعد 72 ساعةً من الأولى مرفوض", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const first = (await submit(CUSTOMER, { rating: 2 })).json();
    // قبل الانقضاءِ بساعة: سحبٌ ثمّ تقييمٌ جديد — مقبولٌ لكنّه يرث بدايةَ الأولى.
    clock.set("2026-06-03T23:00:00.000Z");
    const retracted = await call("POST", `/stores/${SLUG}/customer-reviews/${first.review_id}/retract`, { obo: CUSTOMER, body: { expected_revision: 1 } });
    expect(retracted.statusCode, retracted.body).toBe(200);
    const second = await submit(CUSTOMER, { rating: 5 });
    expect(second.statusCode, second.body).toBe(201);
    const { rows } = await pg.pool.query(
      `SELECT revision_window_started_at FROM customer_reviews WHERE review_id = $1`,
      [second.json().review_id],
    );
    expect(new Date(rows[0].revision_window_started_at).toISOString()).toBe("2026-06-01T00:00:00.000Z");
    // بعد 72 ساعةً من الأولى (لا من الثانية): التعديلُ والسحبُ الذاتيّان مغلقان.
    clock.set("2026-06-04T00:00:00.000Z");
    const amend = await call("POST", `/stores/${SLUG}/customer-reviews/${second.json().review_id}/amend`, { obo: CUSTOMER, body: { expected_revision: 1, rating: 4 } });
    expect(amend.statusCode, amend.body).toBe(422);
    expect(amend.json().error).toMatchObject({ code: "CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED", details: { window_hours: 72, window_closed_at: "2026-06-04T00:00:00.000Z" } });
  });

  it("CLM-0765: تقييمٌ جديدٌ بعد سحبٍ وقد انقضت المدّةُ الأولى مرفوض — ولا صفَّ جديد", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const first = (await submit(CUSTOMER, { rating: 2 })).json();
    clock.set("2026-06-03T00:00:00.000Z");
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${first.review_id}/retract`, { obo: CUSTOMER, body: { expected_revision: 1 } })).statusCode).toBe(200);
    clock.set("2026-06-05T00:00:00.000Z");
    const late = await submit(CUSTOMER, { rating: 5 });
    expect(late.statusCode, late.body).toBe(422);
    expect(late.json().error.code).toBe("CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED");
    expect(await reviewCount()).toBe(1);
    // والمدّةُ لكلِّ متجرٍ على حدة: عميلٌ آخرُ في المتجرِ نفسِه يبدأ مدّتَه هو.
    expect((await submit(CUSTOMER_2, { rating: 4 })).statusCode).toBe(201);
  });

  // --- CLM-0765: قرارُ الاستردادِ الجزئيِّ المعزول -------------------------------

  it("CLM-0765 قرارُ المالك 2026-12-20: كلُّ استردادٍ جزئيٍّ مرفوض، ولا يفتحُه أيُّ إعداد", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const partial = orders.place({ customerPublicId: CUSTOMER, paymentState: "partially_refunded" });
    const refused = await submit(CUSTOMER, { order_public_id: partial, rating: 3 });
    expect(refused.statusCode, refused.body).toBe(422);
    expect(refused.json().error.code).toBe("CUSTOMER_REVIEW_PURCHASE_REFUNDED");
    expect(await reviewCount()).toBe(0);

    const full = orders.place({ customerPublicId: CUSTOMER, paymentState: "refunded" });
    expect((await submit(CUSTOMER, { order_public_id: full, rating: 3 })).json().error.code).toBe("CUSTOMER_REVIEW_PURCHASE_REFUNDED");
    const undelivered = orders.place({ customerPublicId: CUSTOMER, paymentState: "partially_refunded", fulfillmentState: "dispatched" });
    expect((await submit(CUSTOMER, { order_public_id: undelivered, rating: 3 })).json().error.code).toBe("CUSTOMER_REVIEW_PURCHASE_REFUNDED");
    expect(await reviewCount()).toBe(0);
  });

  // --- CLM-0765: سجلُّ تدقيقٍ يكشفُ العبث ----------------------------------------

  async function auditProblems(): Promise<ReadonlyArray<{ review_id: string; revision: number; problem: string }>> {
    const { rows } = await pg.pool.query(`SELECT review_id::text AS review_id, revision, problem FROM customer_review_audit_problems()`);
    return rows;
  }

  /** عبثٌ مباشرٌ بالقاعدة كما يفعلُه مالكُ الجداول: المُطلِقاتُ تُتجاوَزُ بجلسةٍ «replica». */
  async function tamper(statement: string, params: readonly unknown[]): Promise<void> {
    const client = await pg.pool.connect();
    try {
      await client.query("SET session_replication_role = replica");
      await client.query(statement, params as unknown[]);
    } finally {
      await client.query("RESET session_replication_role").catch(() => undefined);
      client.release();
    }
  }

  async function sqlStateOf(statement: string, params: readonly unknown[]): Promise<string | undefined> {
    try {
      await pg.pool.query(statement, params as unknown[]);
      return undefined;
    } catch (error) {
      return (error as { code?: string }).code;
    }
  }

  it("CLM-0765: كلُّ تقييمٍ ومراجعةٍ يحملانِ بصمةً تحسبُها القاعدة، والسلسلةُ سليمةٌ بعدَ تعديلٍ وتعديلٍ وسحبٍ إداريّ", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 4, body: "أوّل" })).json();
    const amend = (rev: number, rating: number, body: string) =>
      call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, { obo: CUSTOMER, body: { expected_revision: rev, rating, body } });
    expect((await amend(1, 3, "ثانٍ")).statusCode).toBe(200);
    expect((await amend(2, 2, "ثالث")).statusCode).toBe(200);
    clock.set("2026-06-10T00:00:00.000Z");
    const admin = await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/admin-revisions`, {
      obo: ADMIN,
      body: { action: "retracted", expected_revision: 3, reason_code: "policy_violation" },
    });
    expect(admin.statusCode, admin.body).toBe(200);

    const { rows: [head] } = await pg.pool.query(`SELECT genesis_hash FROM customer_reviews WHERE review_id = $1`, [review.review_id]);
    const { rows: chain } = await pg.pool.query(
      `SELECT revision, prev_hash, entry_hash FROM customer_review_revisions WHERE review_id = $1 ORDER BY revision`,
      [review.review_id],
    );
    expect(head.genesis_hash).toMatch(/^[0-9a-f]{64}$/u);
    expect(chain.map((r) => r.revision)).toEqual([2, 3, 4]);
    expect(chain[0].prev_hash).toBe(head.genesis_hash);
    expect(chain[1].prev_hash).toBe(chain[0].entry_hash);
    expect(chain[2].prev_hash).toBe(chain[1].entry_hash);
    expect(new Set([head.genesis_hash, ...chain.map((r) => r.entry_hash)]).size).toBe(4);
    expect(await auditProblems()).toEqual([]);
  });

  it("CLM-0765: السجلُّ إلحاقيٌّ في القاعدةِ لكلِّ دور: لا تحديثَ ولا حذفَ للمراجعات، ولا حذفَ للتقييم، ولا تغييرَ لهويّتِه أو بصمتِه", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 4, body: "نصّ" })).json();
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, { obo: CUSTOMER, body: { expected_revision: 1, rating: 5 } })).statusCode).toBe(200);
    const id = [review.review_id];
    expect(await sqlStateOf(`UPDATE customer_review_revisions SET new_rating = 1 WHERE review_id = $1`, id)).toBe("42501");
    expect(await sqlStateOf(`DELETE FROM customer_review_revisions WHERE review_id = $1`, id)).toBe("42501");
    expect(await sqlStateOf(`DELETE FROM customer_reviews WHERE review_id = $1`, id)).toBe("42501");
    expect(await sqlStateOf(`UPDATE customer_reviews SET reviewer_public_id = 'WS-2000000077' WHERE review_id = $1`, id)).toBe("42501");
    expect(await sqlStateOf(`UPDATE customer_reviews SET genesis_hash = repeat('0', 64) WHERE review_id = $1`, id)).toBe("42501");
    expect(await sqlStateOf(`UPDATE customer_reviews SET submitted_at = submitted_at - interval '1 day' WHERE review_id = $1`, id)).toBe("42501");
    // مراجعةٌ بلا سابقةٍ (فجوة) تُرفض، وبصمةٌ يرسلُها المُنادي تُستبدَل بما تحسبُه القاعدة.
    expect(
      await sqlStateOf(
        `INSERT INTO customer_review_revisions (revision_id, review_id, revision, action, actor_type, actor_public_id, previous_rating, new_rating, revised_at)
         VALUES (gen_random_uuid(), $1, 9, 'amended', 'reviewer', 'WS-2000000001', 5, 4, now())`,
        id,
      ),
    ).toBe("23503");
    expect(await auditProblems()).toEqual([]);
  });

  it("CLM-0765: العبثُ المباشرُ بتجاوزِ المُطلِقاتِ يُكشَف: نجومُ تقييمٍ بلا مراجعة · مراجعةٌ مُعدَّلة · مراجعةٌ محذوفة · حالةٌ حاليّةٌ لا تطابقُ آخرَ مراجعة", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const lone = (await submit(CUSTOMER, { rating: 4 })).json();
    const chained = (await submit(CUSTOMER_2, { rating: 2, body: "أ" })).json();
    for (const [rev, rating] of [[1, 3], [2, 4]] as const) {
      const res = await call("POST", `/stores/${SLUG}/customer-reviews/${chained.review_id}/amend`, { obo: CUSTOMER_2, body: { expected_revision: rev, rating } });
      expect(res.statusCode, res.body).toBe(200);
    }
    expect(await auditProblems()).toEqual([]);

    await tamper(`UPDATE customer_reviews SET rating = 1 WHERE review_id = $1`, [lone.review_id]);
    expect(await auditProblems()).toEqual([{ review_id: lone.review_id, revision: 1, problem: "genesis_hash" }]);
    await tamper(`UPDATE customer_reviews SET rating = 4 WHERE review_id = $1`, [lone.review_id]);
    expect(await auditProblems()).toEqual([]);

    await tamper(`UPDATE customer_review_revisions SET new_rating = 5 WHERE review_id = $1 AND revision = 2`, [chained.review_id]);
    expect((await auditProblems()).map((p) => `${p.revision}:${p.problem}`)).toEqual(["2:entry_hash", "3:discontinuity"]);
    await tamper(`UPDATE customer_review_revisions SET new_rating = 3 WHERE review_id = $1 AND revision = 2`, [chained.review_id]);

    await tamper(`UPDATE customer_reviews SET rating = 5 WHERE review_id = $1`, [chained.review_id]);
    expect((await auditProblems()).map((p) => `${p.revision}:${p.problem}`)).toEqual(["3:current_state"]);
    await tamper(`UPDATE customer_reviews SET rating = 4 WHERE review_id = $1`, [chained.review_id]);

    await tamper(`DELETE FROM customer_review_revisions WHERE review_id = $1 AND revision = 3`, [chained.review_id]);
    const afterDelete = (await auditProblems()).map((p) => p.problem);
    expect(afterDelete).toContain("revision_count");
    expect(afterDelete).toContain("current_state");
  });

  // --- CLM-0765 F1: مسارُ المحوِ مع بقاءِ السلسلةِ قابلةً للتحقّق (ملاحظةُ المراجعةِ F1) -------------

  async function currentSchema(): Promise<string> {
    const { rows } = await pg.pool.query(`SELECT current_schema() AS s`);
    return JSON.stringify(rows[0].s as string);
  }

  /** الجداولُ العامّةُ التي يظهرُ فيها النصُّ في أيِّ عمود (بقراءةِ الصفِّ نصّاً). */
  async function tablesContaining(needle: string): Promise<string[]> {
    const { rows: tables } = await pg.pool.query(
      `SELECT tablename FROM pg_tables WHERE schemaname = current_schema() ORDER BY tablename`,
    );
    const hits: string[] = [];
    for (const { tablename } of tables as Array<{ tablename: string }>) {
      const { rows } = await pg.pool.query(
        `SELECT count(*)::int AS n FROM ${JSON.stringify(tablename)} t WHERE strpos(t::text, $1) > 0`,
        [needle],
      );
      if (rows[0].n > 0) hits.push(tablename);
    }
    return hits;
  }

  it("CLM-0765 F1: المحوُ يُفرغ هويّةَ المُقيِّمِ وطلبَه وكلَّ نصٍّ وملحَه، والسلسلةُ تبقى سليمة، والإعادةُ لا أثرَ لها", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const order = orders.place({ customerPublicId: CUSTOMER });
    const review = (await submit(CUSTOMER, { order_public_id: order, rating: 4, body: "نصٌّ-أوّلُ-للمحو" })).json();
    const other = (await submit(CUSTOMER_2, { rating: 5, body: "نصُّ-عميلٍ-آخر" })).json();
    const amend = (rev: number, rating: number, body: string) =>
      call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, { obo: CUSTOMER, body: { expected_revision: rev, rating, body } });
    expect((await amend(1, 3, "نصٌّ-ثانٍ-للمحو")).statusCode).toBe(200);
    expect((await amend(2, 2, "نصٌّ-ثالثٌ-للمحو")).statusCode).toBe(200);
    expect(await auditProblems()).toEqual([]);

    const chainBefore = await pg.pool.query(
      `SELECT revision, prev_hash, entry_hash FROM customer_review_revisions WHERE review_id = $1 ORDER BY revision`,
      [review.review_id],
    );
    const { rows: [genesisBefore] } = await pg.pool.query(`SELECT genesis_hash FROM customer_reviews WHERE review_id = $1`, [review.review_id]);

    const { rows: [erased] } = await pg.pool.query(`SELECT customer_review_erase_reviewer($1) AS n`, [CUSTOMER]);
    expect(erased.n).toBe(1);

    const { rows: [row] } = await pg.pool.query(
      `SELECT reviewer_public_id, order_public_id, body, commit_salt, erased_at, rating, revision, genesis_hash
         FROM customer_reviews WHERE review_id = $1`,
      [review.review_id],
    );
    expect(row).toMatchObject({ reviewer_public_id: null, order_public_id: null, body: null, commit_salt: null, rating: 2, revision: 3 });
    expect(row.erased_at).not.toBeNull();
    expect(row.genesis_hash).toBe(genesisBefore.genesis_hash);
    const chainAfter = await pg.pool.query(
      `SELECT revision, prev_hash, entry_hash FROM customer_review_revisions WHERE review_id = $1 ORDER BY revision`,
      [review.review_id],
    );
    expect(chainAfter.rows).toEqual(chainBefore.rows);
    const { rows: revisions } = await pg.pool.query(
      `SELECT actor_public_id, previous_body, new_body FROM customer_review_revisions WHERE review_id = $1`,
      [review.review_id],
    );
    expect(revisions.every((r) => r.actor_public_id === null && r.previous_body === null && r.new_body === null)).toBe(true);
    // لا يبقى في أيِّ جدولٍ نصٌّ أصليٌّ ولا مرجعُ الطلب؛ والعميلُ الآخرُ لم يُمسّ.
    for (const needle of ["نصٌّ-أوّلُ-للمحو", "نصٌّ-ثانٍ-للمحو", "نصٌّ-ثالثٌ-للمحو", order]) {
      expect(await tablesContaining(needle), needle).toEqual([]);
    }
    expect(await tablesContaining("نصُّ-عميلٍ-آخر")).toContain("customer_reviews");
    expect(await auditProblems()).toEqual([]);

    // مخفيٌّ عن الواجهة: قراءتُه `404` ولا يظهرُ في القائمة.
    expect((await call("GET", `/stores/${SLUG}/customer-reviews/${review.review_id}/revisions`)).statusCode).toBe(404);
    const listed = (await call("GET", `/stores/${SLUG}/customer-reviews`)).json();
    expect(listed.reviews.map((i: { review_id: string }) => i.review_id)).toEqual([other.review_id]);

    // إعادةُ المحوِ بلا أثر، والتقييمُ الممحوُّ مُجمَّدٌ.
    expect((await pg.pool.query(`SELECT customer_review_erase_reviewer($1) AS n`, [CUSTOMER])).rows[0].n).toBe(0);
    expect(await sqlStateOf(`UPDATE customer_reviews SET erased_at = NULL WHERE review_id = $1`, [review.review_id])).toBe("42501");
    expect(await sqlStateOf(`UPDATE customer_reviews SET rating = 5 WHERE review_id = $1`, [review.review_id])).toBe("42501");
    expect(
      await sqlStateOf(
        `INSERT INTO customer_review_revisions (revision_id, review_id, revision, action, actor_type, actor_public_id, admin_reason_code, previous_rating, revised_at)
         VALUES (gen_random_uuid(), $1, 4, 'retracted', 'admin', 'WS-9000000009', 'policy_violation', 2, now())`,
        [review.review_id],
      ),
    ).toBe("42501");
    expect(await auditProblems()).toEqual([]);
  });

  it("CLM-0765 F1 (قرار المالك، الجولة 8، الخيار ب): الدالّةُ SECURITY INVOKER بلا دورٍ جديد، ومالكُ الجدولِ وحدَه يمحو، وsearch_path مُثبَّت", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    await submit(CUSTOMER, { rating: 4, body: "نصّ" });
    const schemaIdent = await currentSchema();
    const schema = JSON.parse(schemaIdent) as string;

    // لا SECURITY DEFINER، وsearch_path مُثبَّتٌ على المخطّطِ ثمّ pg_temp أخيراً.
    const { rows: fn } = await pg.pool.query(
      `SELECT p.prosecdef, p.proconfig, has_function_privilege('public', p.oid, 'EXECUTE') AS anyone,
              (SELECT coalesce(array_agg(DISTINCT pg_get_userbyid(a.grantee)::text ORDER BY pg_get_userbyid(a.grantee)::text), '{}')
                 FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                WHERE a.grantee <> p.proowner) AS other_grantees
         FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE p.proname = 'customer_review_erase_reviewer' AND n.nspname = $1`,
      [schema],
    );
    expect(fn).toHaveLength(1);
    expect(fn[0]).toEqual({ prosecdef: false, proconfig: [`search_path=${schema}, pg_temp`], anyone: false, other_grantees: [] });
    // لا دالّةَ SECURITY DEFINER في مخطّطِ marketplace (سياسةُ least-privilege.sql، CLM-0779).
    const { rows: definers } = await pg.pool.query(
      `SELECT p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = $1 AND p.prosecdef`,
      [schema],
    );
    expect(definers).toEqual([]);

    // دورٌ غيرُ مالكٍ بـDML وحتّى بمنحِ EXECUTE صريحٍ ⇒ 42501 من الدالّةِ نفسِها.
    await pg.pool.query(`DO $r$ BEGIN
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'wasla_review_erasure_probe') THEN
          CREATE ROLE wasla_review_erasure_probe NOLOGIN;
        END IF;
      END $r$`);
    await pg.pool.query(`GRANT USAGE ON SCHEMA ${schemaIdent} TO wasla_review_erasure_probe`);
    await pg.pool.query(`GRANT SELECT, INSERT, UPDATE, DELETE ON customer_reviews, customer_review_revisions, marketplace_idempotency TO wasla_review_erasure_probe`);
    await pg.pool.query(`GRANT EXECUTE ON FUNCTION customer_review_erase_reviewer(TEXT) TO wasla_review_erasure_probe`);
    const client = await pg.pool.connect();
    const asProbe = async (): Promise<{ code?: string; n?: number }> => {
      await client.query("BEGIN");
      try {
        await client.query("SET LOCAL ROLE wasla_review_erasure_probe");
        const r = await client.query(`SELECT customer_review_erase_reviewer($1) AS n`, [CUSTOMER]);
        await client.query("COMMIT");
        return { n: r.rows[0].n };
      } catch (error) {
        await client.query("ROLLBACK");
        return { code: (error as { code?: string }).code };
      }
    };
    try {
      expect(await asProbe()).toEqual({ code: "42501" });
    } finally {
      client.release();
      await pg.pool.query(`REVOKE ALL ON FUNCTION customer_review_erase_reviewer(TEXT) FROM wasla_review_erasure_probe`);
      await pg.pool.query(`REVOKE ALL ON customer_reviews, customer_review_revisions, marketplace_idempotency FROM wasla_review_erasure_probe`);
      await pg.pool.query(`REVOKE ALL ON SCHEMA ${schemaIdent} FROM wasla_review_erasure_probe`);
    }
    const { rows: kept } = await pg.pool.query(`SELECT reviewer_public_id, erased_at IS NOT NULL AS erased FROM customer_reviews`);
    expect(kept).toEqual([{ reviewer_public_id: CUSTOMER, erased: false }]);

    // المالكُ يمحو مرّةً، والإعادةُ بلا أثر.
    expect((await pg.pool.query(`SELECT customer_review_erase_reviewer($1) AS n`, [CUSTOMER])).rows[0].n).toBe(1);
    expect((await pg.pool.query(`SELECT customer_review_erase_reviewer($1) AS n`, [CUSTOMER])).rows[0].n).toBe(0);
    const { rows: left } = await pg.pool.query(`SELECT reviewer_public_id, commit_salt, erased_at IS NOT NULL AS erased FROM customer_reviews`);
    expect(left).toEqual([{ reviewer_public_id: null, commit_salt: null, erased: true }]);
    expect(await auditProblems()).toEqual([]);
  });

  it("CLM-0765 F1: لا محوَ إلّا عبرَ الدالّة: الدورُ التشغيليُّ لا ينفّذها، ورفعُ الرايةِ يدويّاً لا يكفي، والعبثُ بعدَ المحوِ يُكشَف", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 4, body: "نصّ" })).json();
    expect((await call("POST", `/stores/${SLUG}/customer-reviews/${review.review_id}/amend`, { obo: CUSTOMER, body: { expected_revision: 1, rating: 5, body: "نصٌّ آخر" } })).statusCode).toBe(200);

    // المالكُ بلا الدالّة: الرايةُ غيرُ مرفوعةٍ فالمحوُ اليدويُّ مرفوض.
    expect(
      await sqlStateOf(
        `UPDATE customer_reviews SET reviewer_public_id = NULL, order_public_id = NULL, body = NULL, commit_salt = NULL, erased_at = now() WHERE review_id = $1`,
        [review.review_id],
      ),
    ).toBe("42501");

    // دورٌ تشغيليٌّ بصلاحيّاتِ DML (كدورِ التشغيلِ في CLM-0779) ليس مالكاً للجداول.
    await pg.pool.query(`DO $r$ BEGIN
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'wasla_review_erasure_probe') THEN
          CREATE ROLE wasla_review_erasure_probe NOLOGIN;
        END IF;
      END $r$`);
    await pg.pool.query(`GRANT USAGE ON SCHEMA ${await currentSchema()} TO wasla_review_erasure_probe`);
    await pg.pool.query(
      `GRANT SELECT, INSERT, UPDATE, DELETE ON customer_reviews, customer_review_revisions TO wasla_review_erasure_probe`,
    );
    const client = await pg.pool.connect();
    const asRuntime = async (statement: string, params: unknown[] = []): Promise<string | undefined> => {
      await client.query("BEGIN");
      try {
        await client.query("SET LOCAL ROLE wasla_review_erasure_probe");
        await client.query("SELECT set_config('wasla.customer_review_erasure', 'on', true)");
        await client.query(statement, params);
        return undefined;
      } catch (error) {
        return (error as { code?: string }).code;
      } finally {
        await client.query("ROLLBACK");
      }
    };
    try {
      expect(await asRuntime(`SELECT customer_review_erase_reviewer($1)`, [CUSTOMER])).toBe("42501");
      expect(
        await asRuntime(
          `UPDATE customer_reviews SET reviewer_public_id = NULL, order_public_id = NULL, body = NULL, commit_salt = NULL, erased_at = now() WHERE review_id = $1`,
          [review.review_id],
        ),
      ).toBe("42501");
      expect(await asRuntime(`UPDATE customer_review_revisions SET previous_body = NULL, new_body = NULL WHERE review_id = $1`, [review.review_id])).toBe("42501");
      expect(await asRuntime(`DELETE FROM customer_review_revisions WHERE review_id = $1`, [review.review_id])).toBe("42501");
    } finally {
      client.release();
      await pg.pool.query(`REVOKE ALL ON customer_reviews, customer_review_revisions FROM wasla_review_erasure_probe`);
      await pg.pool.query(`REVOKE ALL ON SCHEMA ${await currentSchema()} FROM wasla_review_erasure_probe`);
    }
    expect(await auditProblems()).toEqual([]);

    // بعدَ المحوِ: تغييرُ نجومِ مراجعةٍ أو التزامٍ يُكشَف، وبقايا نصٍّ تُكشَف.
    expect((await pg.pool.query(`SELECT customer_review_erase_reviewer($1) AS n`, [CUSTOMER])).rows[0].n).toBe(1);
    expect(await auditProblems()).toEqual([]);
    await tamper(`UPDATE customer_review_revisions SET new_rating = 1 WHERE review_id = $1 AND revision = 2`, [review.review_id]);
    expect((await auditProblems()).map((p) => `${p.revision}:${p.problem}`)).toEqual(["2:entry_hash", "2:current_state"]);
    await tamper(`UPDATE customer_review_revisions SET new_rating = 5 WHERE review_id = $1 AND revision = 2`, [review.review_id]);
    await tamper(`UPDATE customer_review_revisions SET new_body = 'بقيّة' WHERE review_id = $1 AND revision = 2`, [review.review_id]);
    expect((await auditProblems()).map((p) => `${p.revision}:${p.problem}`)).toEqual(["1:erasure_residue"]);
    await tamper(`UPDATE customer_review_revisions SET new_body = NULL WHERE review_id = $1 AND revision = 2`, [review.review_id]);
    expect(await auditProblems()).toEqual([]);
  });

  it("CLM-0765 F1: الالتزامُ مربوطٌ بالقيمة: نصٌّ مُبدَّلٌ قبلَ المحوِ يُكشَف ولو بقيت البصماتُ، وملحٌ مفقودٌ يُكشَف", async () => {
    await build({ windowHours: 72 });
    await approvedStore();
    const review = (await submit(CUSTOMER, { rating: 4, body: "أصل" })).json();
    expect(await auditProblems()).toEqual([]);
    await tamper(`UPDATE customer_reviews SET body = 'مُبدَّل' WHERE review_id = $1`, [review.review_id]);
    expect((await auditProblems()).map((p) => p.problem)).toEqual(["genesis_hash"]);
    await tamper(`UPDATE customer_reviews SET body = 'أصل' WHERE review_id = $1`, [review.review_id]);
    await tamper(`UPDATE customer_reviews SET commit_salt = NULL WHERE review_id = $1`, [review.review_id]);
    expect((await auditProblems()).map((p) => p.problem)).toEqual(["salt_missing"]);
  });

});
