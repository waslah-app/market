/**
 * تقييماتُ العملاء — الوحدةُ بلا قاعدة (ADR-078 · CLM-0760 · M5-16).
 *
 * المدّةُ وقراءتُها، والقواعدُ الصرفة، والمُحلِّلاتُ عند الحدّ، وتصنيفُ أخطاءِ CORE، والتراجعُ،
 * وبناءُ الغلافِ بالبانيَين المنشورَين. ما يمسّ القاعدةَ مُثبَتٌ في
 * `customer-reviews.integration.test.ts`.
 */
import { describe, expect, it } from "vitest";

import {
  CoreRequestError,
  CoreUnauthenticatedError,
  EnvelopeValidationError,
} from "@wasla/core-client";

import { reviewRelayBackoffSeconds, ReviewSignalRelay } from "../app/review-signal-relay.js";
import type { CoreReviewSignalRecord } from "../db/customer-reviews.js";
import {
  assertAmendmentChanges,
  assertNotSelfReview,
  assertPurchaseReviewable,
  parseReviewPartialRefundPolicy,
  assertResubmissionWindow,
  assertReviewRating,
  assertSelfServiceWindow,
  assertStoreReviewable,
  coreRetractionReason,
  coreReviewReference,
  parseReviewRevisionWindowHours,
  revisionWindowClosesAt,
  type CustomerReviewRecord,
  type VerifiedStoreOrder,
} from "../domain/customer-review.js";
import { DeliveryStoreOrderVerifier } from "../http/delivery-store-order-verifier.js";
import { isMarketplaceError } from "../domain/errors.js";
import {
  classifyReviewSignalError,
  CoreReviewSignalSender,
  reviewSignalEnvelope,
} from "../http/core-review-signal-sender.js";
import {
  parseAdminReviseCustomerReview,
  parseAmendCustomerReview,
  parseCustomerReviewQuery,
  parseRetractCustomerReview,
  parseSubmitCustomerReview,
  uuidParam,
} from "../http/requests.js";

function codeOf(fn: () => unknown): string | undefined {
  try {
    fn();
  } catch (error) {
    return isMarketplaceError(error) ? error.code : `non-marketplace:${String(error)}`;
  }
  return undefined;
}

const REVIEW: CustomerReviewRecord = {
  reviewId: "0b7c3f7e-3d6b-4a3e-9f1e-1c2d3e4f5a6b",
  storeId: "a1b2c3d4-0000-4000-8000-000000000001",
  reviewerPublicId: "WS-2000000001",
  rating: 4,
  body: "جيّد",
  status: "active",
  revision: 1,
  submittedAt: "2026-06-01T00:00:00.000Z",
  revisedAt: null,
  retractedAt: null,
} as unknown as CustomerReviewRecord;

describe("مدّةُ التعديلِ الذاتيّ — قرارُ المالك 72 ساعة (CLM-0765)", () => {
  it("غيابُ المتغيّر = 72 (التوجيه §5.2)", () => {
    expect(parseReviewRevisionWindowHours(undefined)).toBe(72);
  });
  it("حضورُه فارغاً = خطأُ إعدادٍ يُسقط الإقلاعَ لا افتراضٌ صامت", () => {
    for (const raw of ["", "  "]) expect(() => parseReviewRevisionWindowHours(raw), JSON.stringify(raw)).toThrow(RangeError);
  });
  it("عددٌ صحيحٌ من الساعات بين 1 و8760 يُقبل", () => {
    expect(parseReviewRevisionWindowHours("72")).toBe(72);
    expect(parseReviewRevisionWindowHours("8760")).toBe(8760);
  });
  it("قيمةٌ مشوّهةٌ تُسقط الإقلاعَ ولا تُخمَّن", () => {
    for (const raw of ["0", "-1", "1.5", "72h", "08", "8761", "99999"]) {
      expect(() => parseReviewRevisionWindowHours(raw), raw).toThrow(RangeError);
    }
  });
  it("المدّةُ من أوّلِ تقديم: مفتوحةٌ قبل النهايةِ بلحظة ومغلقةٌ عند النهاية", () => {
    expect(revisionWindowClosesAt("2026-06-01T00:00:00.000Z", 72)).toBe("2026-06-04T00:00:00.000Z");
    expect(codeOf(() => assertSelfServiceWindow({ windowHours: 72, submittedAt: "2026-06-01T00:00:00.000Z", now: "2026-06-03T23:59:59.999Z" }))).toBeUndefined();
    expect(codeOf(() => assertSelfServiceWindow({ windowHours: 72, submittedAt: "2026-06-01T00:00:00.000Z", now: "2026-06-04T00:00:00.000Z" }))).toBe("CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED");
    expect(codeOf(() => assertSelfServiceWindow({ windowHours: undefined, submittedAt: "2026-06-01T00:00:00.000Z", now: "2026-06-01T00:00:00.000Z" }))).toBe("CUSTOMER_REVIEW_REVISION_DISABLED");
  });
});

describe("القواعدُ الصرفة", () => {
  it("النجومُ صحيحةٌ بين 1 و5", () => {
    expect(assertReviewRating(1)).toBe(1);
    expect(assertReviewRating(5)).toBe(5);
    for (const bad of [0, 6, 2.5, "4", null, undefined]) expect(codeOf(() => assertReviewRating(bad))).toBe("MARKETPLACE_VALIDATION_FAILED");
  });
  it("متجرٌ غيرُ معتمَدٍ لا يُقيَّم", () => {
    expect(codeOf(() => assertStoreReviewable("approved"))).toBeUndefined();
    for (const state of ["draft", "pending_review", "suspended", "rejected"] as const) {
      expect(codeOf(() => assertStoreReviewable(state))).toBe("STORE_NOT_APPROVED");
    }
  });
  it("المالكُ والطاقمُ النشطُ لا يقيّمون متجرَهم", () => {
    const base = { storeOwnerPublicId: "WS-1000000001", activeStaffPublicIds: ["WS-1000000003"] };
    expect(codeOf(() => assertNotSelfReview({ ...base, reviewerPublicId: "WS-1000000001" }))).toBe("CUSTOMER_REVIEW_SELF_REVIEW");
    expect(codeOf(() => assertNotSelfReview({ ...base, reviewerPublicId: "WS-1000000003" }))).toBe("CUSTOMER_REVIEW_SELF_REVIEW");
    expect(codeOf(() => assertNotSelfReview({ ...base, reviewerPublicId: "WS-2000000001" }))).toBeUndefined();
  });
  it("تعديلٌ لا يُغيّر شيئاً مرفوض", () => {
    expect(codeOf(() => assertAmendmentChanges(REVIEW, { rating: 4, body: "جيّد" }))).toBe("MARKETPLACE_VALIDATION_FAILED");
    expect(codeOf(() => assertAmendmentChanges(REVIEW, { rating: 4, body: undefined }))).toBeUndefined();
    expect(codeOf(() => assertAmendmentChanges(REVIEW, { rating: 3, body: "جيّد" }))).toBeUndefined();
  });
  it("مرجعُ CORE لكلِّ مراجعة، وسببُ السحبِ نصٌّ ثابت", () => {
    expect(coreReviewReference(REVIEW.reviewId, 3)).toBe(`${REVIEW.reviewId}:3`);
    expect(coreRetractionReason({ action: "amended", actorType: "reviewer" })).toBe("reviewer_superseded_by_amendment");
    expect(coreRetractionReason({ action: "retracted", actorType: "reviewer" })).toBe("reviewer_retracted");
    expect(coreRetractionReason({ action: "retracted", actorType: "admin", adminReasonCode: "abusive_content" })).toBe("admin_retracted:abusive_content");
  });
});

describe("المُحلِّلاتُ عند الحدّ", () => {
  it("الإنشاء: نجومٌ ونصٌّ اختياريّ، ولا مفتاحَ زائد (المُقيِّمُ من الرمز لا من الجسم)", () => {
    const order = { order_public_id: "WS-3000000001" };
    expect(parseSubmitCustomerReview({ ...order, rating: 5 })).toEqual({ orderPublicId: "WS-3000000001", rating: 5 });
    expect(parseSubmitCustomerReview({ ...order, rating: 5, body: "رائع" })).toEqual({ orderPublicId: "WS-3000000001", rating: 5, body: "رائع" });
    expect(codeOf(() => parseSubmitCustomerReview({ ...order, rating: 5, reviewer_public_id: "WS-2000000001" }))).toBe("MARKETPLACE_VALIDATION_FAILED");
    expect(codeOf(() => parseSubmitCustomerReview({ ...order, rating: 5, body: "x".repeat(2001) }))).toBe("MARKETPLACE_VALIDATION_FAILED");
  });
  it("الإنشاء: مرجعُ الطلبِ لازم، ولا حقلَ من العميلِ عن حالِ الطلبِ أو متجرِه يُقبل (CLM-0765)", () => {
    expect(codeOf(() => parseSubmitCustomerReview({ rating: 5 }))).toBe("MARKETPLACE_VALIDATION_FAILED");
    for (const bad of ["", "3000000001", "WS-30000001", 3000000001, null]) {
      expect(codeOf(() => parseSubmitCustomerReview({ order_public_id: bad, rating: 5 })), String(bad)).toBe("MARKETPLACE_VALIDATION_FAILED");
    }
    for (const smuggled of [
      { fulfillment_state: "delivered" },
      { payment_state: "captured" },
      { verified: true },
      { store_slug: "other-store" },
      { customer_ref: "WS-2000000001" },
    ]) {
      expect(
        codeOf(() => parseSubmitCustomerReview({ order_public_id: "WS-3000000001", rating: 5, ...smuggled })),
        JSON.stringify(smuggled),
      ).toBe("MARKETPLACE_VALIDATION_FAILED");
    }
  });
  it("التعديلُ والسحبُ يتطلّبان `expected_revision` صحيحاً موجباً", () => {
    expect(parseAmendCustomerReview({ expected_revision: 2, rating: 3 })).toEqual({ expectedRevision: 2, rating: 3 });
    expect(parseRetractCustomerReview({ expected_revision: 1 })).toEqual({ expectedRevision: 1 });
    for (const bad of [{}, { expected_revision: 0 }, { expected_revision: "1" }, { expected_revision: 1.5 }]) {
      expect(codeOf(() => parseRetractCustomerReview(bad))).toBe("MARKETPLACE_VALIDATION_FAILED");
    }
  });
  it("الإداريّ: سببٌ من القائمة؛ التعديلُ يتطلّب النجوم، والسحبُ يمنع النجومَ والنصّ", () => {
    expect(parseAdminReviseCustomerReview({ action: "retracted", expected_revision: 1, reason_code: "policy_violation" })).toEqual({ action: "retracted", expectedRevision: 1, reasonCode: "policy_violation" });
    expect(parseAdminReviseCustomerReview({ action: "amended", expected_revision: 1, reason_code: "data_correction", rating: 2 })).toMatchObject({ action: "amended", rating: 2 });
    for (const bad of [
      { action: "retracted", expected_revision: 1, reason_code: "because" },
      { action: "retracted", expected_revision: 1, reason_code: "policy_violation", rating: 2 },
      { action: "retracted", expected_revision: 1, reason_code: "policy_violation", body: "x" },
      { action: "amended", expected_revision: 1, reason_code: "data_correction" },
      { action: "deleted", expected_revision: 1, reason_code: "data_correction" },
    ]) {
      expect(codeOf(() => parseAdminReviseCustomerReview(bad)), JSON.stringify(bad)).toBe("MARKETPLACE_VALIDATION_FAILED");
    }
  });
  it("الاستعلامُ: الحالةُ من القائمة ولا مُرشِّحَ مجهول؛ والمعرِّفُ UUID", () => {
    expect(parseCustomerReviewQuery({ status: "active" })).toMatchObject({ status: "active" });
    expect(codeOf(() => parseCustomerReviewQuery({ status: "deleted" }))).toBe("MARKETPLACE_VALIDATION_FAILED");
    expect(codeOf(() => parseCustomerReviewQuery({ sort: "rating" }))).toBe("MARKETPLACE_VALIDATION_FAILED");
    expect(uuidParam({ reviewId: REVIEW.reviewId.toUpperCase() }, "reviewId")).toBe(REVIEW.reviewId);
    expect(codeOf(() => uuidParam({ reviewId: "abc" }, "reviewId"))).toBe("MARKETPLACE_VALIDATION_FAILED");
  });
});

describe("المُرحِّل والإرسالُ إلى CORE", () => {
  it("التراجعُ يبدأ بالأساسِ ويتضاعف حتى السقف", () => {
    expect([0, 1, 2, 3].map((n) => reviewRelayBackoffSeconds(n, 30, 3600))).toEqual([30, 60, 120, 240]);
    expect(reviewRelayBackoffSeconds(7, 30, 3600)).toBe(3600);
    expect(reviewRelayBackoffSeconds(1000, 30, 3600)).toBe(3600);
  });
  it("حجمُ دفعةٍ أو سقفُ دفعاتٍ غيرُ صالحٍ يُرفض عند البناء", () => {
    const base = { uow: {} as never, clock: { now: () => "2026-06-01T00:00:00.000Z" }, sender: { send: async () => ({ kind: "accepted" as const }) } };
    expect(() => new ReviewSignalRelay({ ...base, batchSize: 0 })).toThrow(RangeError);
    expect(() => new ReviewSignalRelay({ ...base, maxBatches: 0 })).toThrow(RangeError);
  });
  it("التصنيف: الغلافُ المرفوضُ و4xx الدائمُ ميّتان؛ 408/429/5xx والجلسةُ والانقطاعُ عابرة", () => {
    expect(classifyReviewSignalError(new EnvelopeValidationError("bad")).kind).toBe("permanent");
    expect(classifyReviewSignalError(new CoreRequestError(422, "invalid", "x", "c")).kind).toBe("permanent");
    expect(classifyReviewSignalError(new CoreRequestError(409, "conflict", "x", "c")).kind).toBe("permanent");
    for (const status of [408, 429, 500, 503]) {
      expect(classifyReviewSignalError(new CoreRequestError(status, "e", "x", "c")).kind, String(status)).toBe("transient");
    }
    expect(classifyReviewSignalError(new CoreUnauthenticatedError("c")).kind).toBe("transient");
    expect(classifyReviewSignalError(new TypeError("fetch failed")).kind).toBe("transient");
  });

  const rated: CoreReviewSignalRecord = {
    signalSequence: 1,
    eventId: "5f0e8f43-6a43-4f8e-9e2a-0b0d1c2e3f40",
    reviewId: REVIEW.reviewId,
    eventType: "market.review.rated",
    reviewReference: `${REVIEW.reviewId}:1`,
    organizationId: "e83f50cc-5808-4873-b58a-722cc3f58070",
    payload: {
      review_reference: `${REVIEW.reviewId}:1`,
      organization_id: "e83f50cc-5808-4873-b58a-722cc3f58070",
      subject_type: "identity",
      subject_id: "11111111-1111-4111-8111-111111111111",
      rating: 4,
      rated_at: "2026-06-01T00:00:00.000Z",
    },
    occurredAt: "2026-06-01T00:00:00.000Z",
    status: "pending",
    attempts: 0,
  };

  it("الغلافُ يحمل مُعرِّفَ حدثِ الصفّ — فالإعادةُ هي الحدثُ نفسُه ويُزيلُ CORE تكرارَه", () => {
    const envelope = reviewSignalEnvelope(rated);
    expect(envelope).toMatchObject({ event_id: rated.eventId, event_type: "market.review.rated", occurred_at: rated.occurredAt });
    expect(reviewSignalEnvelope(rated)).toEqual(envelope);
  });
  it("حمولةٌ يرفضها البانيان تصير «دائماً» عبر المُرسِل بلا طلبٍ إلى CORE", async () => {
    let calls = 0;
    const sender = new CoreReviewSignalSender({ submitEvent: async () => { calls += 1; return { accepted: true } as never; } });
    const broken = { ...rated, payload: { ...rated.payload, rating: 9 } };
    expect((await sender.send(broken)).kind).toBe("permanent");
    expect(calls).toBe(0);
    expect((await sender.send(rated)).kind).toBe("accepted");
    expect(calls).toBe(1);
  });
  it("قبولٌ غيرُ صريحٍ من CORE لا يُعدّ إرسالاً", async () => {
    const sender = new CoreReviewSignalSender({ submitEvent: async () => ({ accepted: false }) as never });
    expect((await sender.send(rated)).kind).toBe("transient");
  });
});

describe("أهليّةُ الشراءِ للتقييم — يحكم بها الخادمُ لا العميل (التوجيه §5.2 · CLM-0765)", () => {
  const expected = { orderPublicId: "WS-3000000001", reviewerPublicId: "WS-2000000001", storeSlug: "good-store" };
  const order: VerifiedStoreOrder = {
    orderPublicId: "WS-3000000001",
    customerPublicId: "WS-2000000001",
    storeSlug: "good-store",
    fulfillmentState: "delivered",
    paymentState: "captured",
  };
  it("مُسلَّمٌ ومُحصَّلٌ لصاحبِه في هذا المتجر = مقبول", () => {
    expect(codeOf(() => assertPurchaseReviewable(order, expected))).toBeUndefined();
  });
  it("غيرُ موجود · لعميلٍ آخر · لمتجرٍ آخر · مرجعٌ مختلف = جوابٌ واحدٌ لا يكشف طلبَ الغير", () => {
    expect(codeOf(() => assertPurchaseReviewable(undefined, expected))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_FOUND");
    expect(codeOf(() => assertPurchaseReviewable({ ...order, customerPublicId: "WS-2000000099" }, expected))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_FOUND");
    expect(codeOf(() => assertPurchaseReviewable({ ...order, storeSlug: "other-store" }, expected))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_FOUND");
    expect(codeOf(() => assertPurchaseReviewable({ ...order, orderPublicId: "WS-3000000002" }, expected))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_FOUND");
    // ولا تُكشف حالةُ طلبِ الغير ولو كان مُستردّاً أو غيرَ مكتمل.
    expect(codeOf(() => assertPurchaseReviewable({ ...order, customerPublicId: "WS-2000000099", paymentState: "refunded" }, expected))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_FOUND");
  });
  it("كلُّ حالةِ تنفيذٍ غيرِ `delivered` = غيرُ مكتمل (ومنها الإلغاءُ والرفضُ والفشل)", () => {
    for (const state of ["placed", "accepted", "preparing", "ready", "dispatched", "cancelled", "rejected", "failed"]) {
      expect(codeOf(() => assertPurchaseReviewable({ ...order, fulfillmentState: state }, expected)), state).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_COMPLETED");
    }
  });
  it("دفعٌ غيرُ مُحصَّل = غيرُ مكتمل؛ واستردادٌ كلّيٌّ أو جزئيٌّ أو قيدَه = مُسترَدّ ولو سُلِّم", () => {
    for (const state of ["pending", "authorized", "failed"]) {
      expect(codeOf(() => assertPurchaseReviewable({ ...order, paymentState: state }, expected)), state).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_COMPLETED");
    }
    for (const state of ["refunding", "partially_refunded", "refunded"]) {
      expect(codeOf(() => assertPurchaseReviewable({ ...order, paymentState: state }, expected)), state).toBe("CUSTOMER_REVIEW_PURCHASE_REFUNDED");
    }
  });
  it("قرارُ المالكِ المؤجَّل: الاستردادُ الجزئيُّ مرفوضٌ افتراضيّاً، ورايةُ `1` وحدَها تُجيزُه لمُسلَّمٍ فقط", () => {
    const partial = { ...order, paymentState: "partially_refunded" };
    // بلا سياسة = الرفض (الافتراضيُّ الآمن)، وبسياسةِ الرفضِ صراحةً كذلك.
    expect(codeOf(() => assertPurchaseReviewable(partial, expected))).toBe("CUSTOMER_REVIEW_PURCHASE_REFUNDED");
    expect(codeOf(() => assertPurchaseReviewable(partial, expected, { partialRefund: "refuse" }))).toBe("CUSTOMER_REVIEW_PURCHASE_REFUNDED");
    expect(codeOf(() => assertPurchaseReviewable(partial, expected, { partialRefund: "allow" }))).toBeUndefined();
    // الرايةُ لا تفتحُ غيرَ المُسلَّم، ولا الاستردادَ الكلّيَّ أو الجاري، ولا طلبَ الغير.
    expect(codeOf(() => assertPurchaseReviewable({ ...partial, fulfillmentState: "dispatched" }, expected, { partialRefund: "allow" }))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_COMPLETED");
    for (const state of ["refunding", "refunded"]) {
      expect(codeOf(() => assertPurchaseReviewable({ ...order, paymentState: state }, expected, { partialRefund: "allow" })), state).toBe("CUSTOMER_REVIEW_PURCHASE_REFUNDED");
    }
    expect(codeOf(() => assertPurchaseReviewable({ ...partial, customerPublicId: "WS-2000000099" }, expected, { partialRefund: "allow" }))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_FOUND");
  });
  it("قراءةُ الراية (D-04ج): الغيابُ والفارغُ و`1` إجازة · `0` رفض · غيرُ ذلك يُسقِطُ الإقلاع", () => {
    expect(parseReviewPartialRefundPolicy(undefined)).toBe("allow");
    expect(parseReviewPartialRefundPolicy("")).toBe("allow");
    expect(parseReviewPartialRefundPolicy("0")).toBe("refuse");
    expect(parseReviewPartialRefundPolicy(" 1 ")).toBe("allow");
    for (const raw of ["true", "yes", "2", "allow"]) {
      expect(() => parseReviewPartialRefundPolicy(raw), raw).toThrow(RangeError);
    }
  });
  it("حالةٌ مجهولةٌ تُرفض (fail closed) لا تُقبل", () => {
    expect(codeOf(() => assertPurchaseReviewable({ ...order, fulfillmentState: "delivered_maybe" }, expected))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_COMPLETED");
    expect(codeOf(() => assertPurchaseReviewable({ ...order, paymentState: "captured_later" }, expected))).toBe("CUSTOMER_REVIEW_PURCHASE_NOT_COMPLETED");
  });
});

describe("السحبُ ثمّ إعادةُ التقديم لا يفتحان المدّة (CLM-0765)", () => {
  it("لا تقييمَ سابقاً = لا قيد", () => {
    expect(codeOf(() => assertResubmissionWindow({ windowHours: 72, inheritedWindowStartedAt: undefined, now: "2026-06-10T00:00:00.000Z" }))).toBeUndefined();
  });
  it("داخلَ المدّةِ الموروثةِ مقبول، وعند انقضائها مرفوض", () => {
    const start = "2026-06-01T00:00:00.000Z";
    expect(codeOf(() => assertResubmissionWindow({ windowHours: 72, inheritedWindowStartedAt: start, now: "2026-06-03T23:59:59.999Z" }))).toBeUndefined();
    expect(codeOf(() => assertResubmissionWindow({ windowHours: 72, inheritedWindowStartedAt: start, now: "2026-06-04T00:00:00.000Z" }))).toBe("CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED");
  });
});

describe("مُتحقِّقُ الشراءِ عبرَ التسليم — التعذّرُ يُغلق الباب (CLM-0765)", () => {
  const sign = (method: string, path: string, obo?: string): Record<string, string> => ({ authorization: `Bearer test:${method}:${path}:${obo ?? "-"}` });
  const AS_REVIEWER = { publicId: "WS-2000000001" } as const;
  function verifierWith(response: () => Promise<Response>): { verifier: DeliveryStoreOrderVerifier; calls: Array<{ url: string; init: RequestInit | undefined }> } {
    const calls: Array<{ url: string; init: RequestInit | undefined }> = [];
    const fetchImpl = (async (url: string | URL | Request, init?: RequestInit) => {
      calls.push({ url: String(url), init });
      return await response();
    }) as typeof fetch;
    return { verifier: new DeliveryStoreOrderVerifier({ baseUrl: "http://delivery.test/", signRequest: sign, fetchImpl }), calls };
  }
  const body = {
    order_id: "0b7c3f7e-3d6b-4a3e-9f1e-1c2d3e4f5a6b",
    public_id: "WS-3000000001",
    customer_ref: "WS-2000000001",
    store_slug: "good-store",
    fulfillment_state: "delivered",
    payment_state: "captured",
  };
  it("يقرأ `GET /store-orders/{id}` موقَّعاً ويُعيد الحقولَ الخمسةَ وحدَها", async () => {
    const { verifier, calls } = verifierWith(async () => new Response(JSON.stringify(body), { status: 200 }));
    await expect(verifier.findStoreOrder("WS-3000000001", AS_REVIEWER)).resolves.toEqual({
      orderPublicId: "WS-3000000001",
      customerPublicId: "WS-2000000001",
      storeSlug: "good-store",
      fulfillmentState: "delivered",
      paymentState: "captured",
    });
    expect(calls[0]?.url).toBe("http://delivery.test/store-orders/WS-3000000001");
    expect((calls[0]?.init?.headers as Record<string, string>).authorization).toBe("Bearer test:GET:/store-orders/WS-3000000001:WS-2000000001");
    expect(calls[0]?.init?.headers as Record<string, string>).not.toHaveProperty("x-wasla-user-assertion");
  });
  it("يقرأ باسمِ المُقيِّمِ (`obo`) ويُمرِّر تأكيدَه الواردَ كما هو — ولا يصنعُ تأكيداً", async () => {
    const { verifier, calls } = verifierWith(async () => new Response(JSON.stringify(body), { status: 200 }));
    await verifier.findStoreOrder("WS-3000000001", { publicId: "WS-2000000001", assertion: "ua.forwarded.as-is" });
    const headers = calls[0]?.init?.headers as Record<string, string>;
    expect(headers.authorization).toBe("Bearer test:GET:/store-orders/WS-3000000001:WS-2000000001");
    expect(headers["x-wasla-user-assertion"]).toBe("ua.forwarded.as-is");
  });
  it("`404` وحدَه = غيرُ موجود", async () => {
    const { verifier } = verifierWith(async () => new Response("{}", { status: 404 }));
    await expect(verifier.findStoreOrder("WS-3000000001", AS_REVIEWER)).resolves.toBeUndefined();
  });
  it("`401/403/500/503`، جسمٌ فاسد، حقلٌ ناقص، شبكةٌ ساقطة = يُلقى (لا يُقرأ «غيرَ موجود» ولا «موجوداً»)", async () => {
    for (const status of [401, 403, 500, 503]) {
      const { verifier } = verifierWith(async () => new Response("{}", { status }));
      await expect(verifier.findStoreOrder("WS-3000000001", AS_REVIEWER), String(status)).rejects.toThrow(/verification failed/u);
    }
    for (const bad of ["not json", JSON.stringify({ ...body, store_slug: undefined }), JSON.stringify({ ...body, customer_ref: "x" }), "[]"]) {
      const { verifier } = verifierWith(async () => new Response(bad, { status: 200 }));
      await expect(verifier.findStoreOrder("WS-3000000001", AS_REVIEWER), bad).rejects.toThrow(/verification failed/u);
    }
    const { verifier } = verifierWith(async () => {
      throw new TypeError("fetch failed");
    });
    await expect(verifier.findStoreOrder("WS-3000000001", AS_REVIEWER)).rejects.toThrow(/unreachable/u);
  });
});
