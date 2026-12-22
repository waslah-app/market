/**
 * `F-60-1` — الشراءُ الموثَّقُ لتقييمِ العميلِ عبر **الخدمتَينِ الحقيقيَّتَينِ**.
 *
 * # ما يُثبَتُ هنا ولا يُثبِتُهُ اختبارُ خدمةٍ واحدةٍ
 *
 * اختبارُ تكاملِ السوقِ (`customer-reviews.integration.test.ts`) يستعملُ
 * `FakeStoreOrders` مُتحقِّقاً بديلاً في العمليّة، ويُعلِنُ ذلكَ حدّاً في رأسِهِ. فما
 * يبقى **غيرَ مقيسٍ** فيهِ هوَ السلكُ نفسُهُ: هل يقرأُ السوقُ الطلبَ من خدمةِ
 * التوصيلِ فعلاً بتوقيعِ خدمةٍ صحيحٍ وتأكيدِ مستخدمٍ صادرٍ من قناةِ العميلِ؟ وهل
 * يرفضُ التوصيلُ تأكيدَ عميلٍ آخرَ على طلبِ غيرِهِ؟ وهل يسقطُ التقييمُ `503` إن
 * تعذّرَ الوصولُ إلى التوصيلِ بدلَ أن يُفتَحَ بلا شراء؟
 *
 * فهذا الملفُّ يرفعُ **تطبيقَ التوصيلِ الحقيقيَّ** وتطبيقَ السوقِ الحقيقيَّ على
 * مُستمعَينِ حقيقيَّينِ، ويُركِّبُ `DeliveryStoreOrderVerifier` الحقيقيَّ على السلكِ،
 * ويُشدِّدُ `WASLA_USER_ASSERTION_MODE=enforce` في التوصيلِ (عبرَ `userAssertion`
 * في البوّابةِ — وهوَ ما يقرأُهُ جذرُ الإنتاجِ من ذلكَ المتغيّرِ). ولا `FakeStoreOrders`
 * ولا خادمَ HTTP بديلاً في هذا الملفِّ: البديلُ الوحيدُ هوَ `DeferredStoreOrderVerifier`
 * في الحاضنةِ، وهوَ **مُمرِّرٌ** إلى المتحقّقِ الحقيقيِّ لا مُحاكٍ لهُ.
 *
 * # الحالاتُ الأربعُ
 *
 *  1. صاحبُ الطلبِ المكتملِ → `201` (والتقييمُ يُكتَبُ فعلاً في السوقِ).
 *  2. عميلٌ آخرُ يحاولُ تقييمَ طلبِ غيرِهِ → `422 CUSTOMER_REVIEW_PURCHASE_NOT_FOUND`
 *     (ملكيّةُ الطلبِ محفوظةٌ في التوصيلِ: `customerRef` مقابلَ `endUser.publicId`).
 *  3. تعذُّرُ الوصولِ إلى التوصيلِ → `503 MARKETPLACE_UNAVAILABLE` (fail closed).
 *  4. إزالةُ إعلانِ `marketplace` مُمرِّراً من مسارِ التوصيلِ تُسقِطُ الحالةَ الأولى:
 *     تُقاسُ بطفرَةٍ في `scripts/…` لا هنا؛ وهذه الحالاتُ هيَ ما تُصادِقُ عليها.
 *
 * Related Code: services/delivery/src/http/app.ts · services/marketplace/src/http/delivery-store-order-verifier.ts
 * Related Docs: docs/15-decisions/ADR-078-customer-store-reviews.md
 */
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { mintUserAssertion } from "@wasla/service-auth/user-assertion";

import {
  CATEGORY,
  CUSTOMER,
  MODERATOR,
  OWNER,
  PG_ENABLED,
  STORE_SLUG,
  callMarketplace,
  nextKey,
  resetData,
  seedLeafCategory,
  startGate,
  type GateContext,
} from "../harness.js";

/** عميلٌ ثانٍ حقيقيُّ الهويّةِ — يملكُ تأكيداً صحيحاً ولا يملكُ الطلب. */
const OTHER_CUSTOMER = "WS-2000000008";

/** مرجعُ طلبٍ مكتملٍ يُبذَرُ في مخزنِ التوصيلِ الحقيقيِّ (بذرُ حالةٍ لا محاكاةُ سلوكٍ). */
const COMPLETED_ORDER = "WS-4000000001";

it("البوّابةُ لا تُتخطّى صامتةً حيثُ أُعلِنَ أنّها واجبةٌ", () => {
  if ((process.env.EXIT_GATE_REQUIRE_DB ?? "").trim() !== "1") return;
  expect(PG_ENABLED, "EXIT_GATE_REQUIRE_DB=1 ولا DATABASE_URL").toBe(true);
});

describe.skipIf(!PG_ENABLED)("F-60-1 · تقييمُ العميلِ بشراءٍ موثَّقٍ بين السوقِ والتوصيلِ", () => {
  let gate: GateContext;

  beforeAll(async () => {
    gate = await startGate({ reviewPurchase: true });
  });

  afterAll(async () => {
    await gate?.close();
  });

  beforeEach(async () => {
    await resetData(gate.pool);
    await seedLeafCategory(gate.stores);
    const market = gate.marketplaceBaseUrl;

    const registered = await callMarketplace(market, {
      method: "POST",
      path: "/stores",
      body: { owner_public_id: OWNER, store_slug: STORE_SLUG, title_ar: "إلكترونيّات المدينة", category_slug: CATEGORY },
      idempotencyKey: nextKey("review-register"),
    });
    expect(registered.status, registered.text).toBe(201);
    const requested = await callMarketplace(market, {
      method: "POST",
      path: `/stores/${STORE_SLUG}/review-requests`,
      body: { requested_by_public_id: OWNER },
      idempotencyKey: nextKey("review-request"),
    });
    expect(requested.status, requested.text).toBe(201);
    const approved = await callMarketplace(market, {
      method: "POST",
      path: `/stores/${STORE_SLUG}/decisions`,
      body: { decision: "approved", actor_type: "moderator", actor_public_id: MODERATOR },
      idempotencyKey: nextKey("review-decide"),
    });
    expect(approved.status, approved.text).toBe(201);

    /* طلبٌ مكتملٌ في **مخزنِ التوصيلِ نفسِهِ**: `delivered` و`captured` هما الحالتانِ
     * الوحيدتانِ المُجيزتانِ للتقييمِ (عقدُ السوقِ) — فيُبذَرُ ما يقرأُهُ المسارُ الحقيقيُّ. */
    await gate.pool.query(
      `INSERT INTO store_orders (order_id, public_id, customer_ref, store_id, store_slug,
                                 fulfillment_state, payment_state, currency_code,
                                 items_total_minor_units, delivery_fee_minor_units, total_minor_units)
       VALUES (gen_random_uuid(), $1, $2, gen_random_uuid(), $3, 'delivered', 'captured', 'SAR', 249900, 1500, 251400)`,
      [COMPLETED_ORDER, CUSTOMER, STORE_SLUG],
    );
  });

  /** تأكيدٌ كما يُصدِرُهُ الحدُّ: `via` قناةُ العميلِ، و`aud` تشملُ الخدمتَينِ. */
  function assertionFor(publicId: string): string {
    const keys = gate.reviewPurchaseUserAssertion;
    if (keys === undefined) throw new Error("reviewPurchaseUserAssertion is not wired");
    return mintUserAssertion({
      key: keys.signingKey,
      sub: publicId,
      act: "customer",
      chn: "telegram",
      via: "customer-bot",
      aud: ["marketplace", "delivery"],
      now: new Date(),
    }).assertion;
  }

  async function submitReview(reviewer: string, orderPublicId: string = COMPLETED_ORDER) {
    return await callMarketplace(gate.marketplaceBaseUrl, {
      method: "POST",
      path: `/stores/${STORE_SLUG}/customer-reviews`,
      onBehalfOfPublicId: reviewer,
      userAssertion: assertionFor(reviewer),
      body: { order_public_id: orderPublicId, rating: 5, body: "وصلَ سليماً" },
      idempotencyKey: nextKey("review-submit"),
    });
  }

  it("صاحبُ الطلبِ المكتملِ يُقيِّمُ: 201 — والطلبُ قُرِئَ من التوصيلِ على السلكِ", async () => {
    const response = await submitReview(CUSTOMER);
    expect(response.status, response.text).toBe(201);
    expect(response.body.review_id).toBeTypeOf("string");

    const { rows } = await gate.pool.query<{ count: string }>(
      `SELECT count(*)::text AS count FROM customer_reviews WHERE reviewer_public_id = $1`,
      [CUSTOMER],
    );
    expect(rows[0].count).toBe("1");
  });

  it("عميلٌ آخرُ على طلبِ غيرِهِ: 422 CUSTOMER_REVIEW_PURCHASE_NOT_FOUND ولا صفَّ", async () => {
    const response = await submitReview(OTHER_CUSTOMER);
    expect(response.status, response.text).toBe(422);
    expect((response.body.error as { code?: string }).code).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_FOUND");

    const { rows } = await gate.pool.query<{ count: string }>(
      `SELECT count(*)::text AS count FROM customer_reviews`,
    );
    expect(rows[0].count).toBe("0");
  });

  it("تعذُّرُ الوصولِ إلى التوصيلِ: 503 MARKETPLACE_UNAVAILABLE ولا صفَّ", async () => {
    await gate.stopDelivery?.();
    const response = await submitReview(CUSTOMER);
    expect(response.status, response.text).toBe(503);
    expect((response.body.error as { code?: string }).code).toBe("MARKETPLACE_UNAVAILABLE");

    const { rows } = await gate.pool.query<{ count: string }>(
      `SELECT count(*)::text AS count FROM customer_reviews`,
    );
    expect(rows[0].count).toBe("0");
  });
});
