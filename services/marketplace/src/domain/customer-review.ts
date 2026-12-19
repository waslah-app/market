/**
 * تقييماتُ العملاءِ للمتاجر — قواعدُ المجالِ النقيّة (ADR-078 · CLM-0760 · M5-16).
 *
 * ## ما يملكه السوقُ وما يملكه CORE
 * السوقُ يملك **نصَّ** التقييمِ ونجومَه وسجلَّ مراجعاتِه؛ و CORE يملك السمعةَ المشتقّة
 * (ADR-076). فلا متوسّطَ يُحسب هنا ولا درجةَ تُخزَّن: كلُّ ما يخرج إلى CORE إشارةٌ
 * `market.review.rated` أو `market.review.retracted` تحت مرجعٍ ثابت.
 *
 * ## مدّةُ التعديلِ الذاتيّ قرارُ مالك: 72 ساعة (التوجيه §5.2 · CLM-0765)
 * `MARKETPLACE_REVIEW_REVISION_WINDOW_HOURS` افتراضيُّها `72` حين يغيب، وقيمةٌ حاضرةٌ فاسدةٌ
 * (ومنها الفارغة) تُسقط الإقلاع. وبعد انقضاءِ المدّةِ من بدايتِها يلزم المسارُ الإداريُّ بسببٍ من
 * قائمةٍ مُقفلة. **وبدايةُ المدّةِ لا يفتحها السحب**: `revision_window_started_at` لأوّلِ تقييمٍ
 * للعميلِ في المتجر، ويرثها كلُّ تقييمٍ بعده؛ وتقييمٌ جديدٌ بعد انقضائها مرفوض.
 *
 * ## لا تقييمَ بلا معاملةٍ مكتملةٍ يتحقّق منها الخادم (التوجيه §5.2 · CLM-0765)
 * العميلُ يُرسل **مرجعَ** طلبٍ (`order_public_id`) لا دليلاً عليه؛ والسوقُ يقرأ الطلبَ من خدمةِ
 * التسليمِ (مالكةِ الطلبات) ويحكم هنا: صاحبُه المُقيِّم (من الرمز)، ومتجرُه المتجرُ المحفوظُ هنا
 * لا ما كتبه العميل، ومُسلَّمٌ، ومدفوعُه مُحصَّلٌ بلا استرداد. وتعذُّرُ القراءةِ يُغلق الباب.
 *
 * ## لماذا مرجعٌ لكلِّ مراجعة
 * CORE لا يُعدّل إشارةً سجّلها ويُعامل تكرارَ المرجعِ تكراراً لا تحديثاً. فالتعديلُ يُرسَل
 * سحباً للمرجعِ القديمِ ثمّ تقييماً تحت مرجعٍ جديدٍ `<review_id>:<revision>`، والمتوسّطُ في
 * CORE لا يرى إلّا الأخيرَ النافذ.
 */

import {
  CUSTOMER_REVIEW_ADMIN_REASON_CODES,
  CUSTOMER_REVIEW_BODY_MAX_LENGTH,
  CUSTOMER_REVIEW_RATING_MAX,
  CUSTOMER_REVIEW_RATING_MIN,
  CUSTOMER_REVIEW_REFUND_PAYMENT_STATES,
  CUSTOMER_REVIEW_REVIEWABLE_FULFILLMENT_STATES,
  CUSTOMER_REVIEW_REVIEWABLE_PAYMENT_STATES,
  CUSTOMER_REVIEW_REVISION_WINDOW_HOURS_DEFAULT,
  CUSTOMER_REVIEW_REVISION_WINDOW_HOURS_MAX,
  type CustomerReviewActorType,
  type CustomerReviewAdminReasonCode,
  type CustomerReviewRevisionAction,
  type CustomerReviewStatus,
  type StoreState,
} from "./contract-sets.js";
import { MarketplaceError, storeNotApproved, validationFailed } from "./errors.js";
import { toEpochMillis } from "./time.js";

export const REVIEW_REVISION_WINDOW_ENV = "MARKETPLACE_REVIEW_REVISION_WINDOW_HOURS";

/**
 * قرارُ المالك D-04(ج) (2026-12-19، ADR-078 «Owner decisions D-04»): الاستردادُ الجزئيُّ **مسموح**،
 * فطلبٌ مُسلَّمٌ مُستردٌّ جزئيّاً يُقيَّم افتراضيّاً. `0` وحدَه يرفضُه (`CUSTOMER_REVIEW_PURCHASE_REFUNDED`)
 * ردّاً تشغيليّاً صريحاً؛ والغيابُ والفارغُ و`1` سماح؛ وأيُّ قيمةٍ أخرى تُسقِطُ الإقلاعَ ولا تُخمَّن.
 * و`refunding`/`refunded` مرفوضانِ دائماً: لا رايةَ تفتحُهما. هذه الخدمةُ لا تُجري استرداداً ولا
 * تحسبُ المبلغَ المتبقّي؛ ذلك في مسارِ المال.
 */
export const REVIEW_PARTIAL_REFUND_ENV = "MARKETPLACE_REVIEW_ALLOW_PARTIAL_REFUND";

export type PartialRefundPolicy = "refuse" | "allow";

export function parseReviewPartialRefundPolicy(raw: string | undefined): PartialRefundPolicy {
  if (raw === undefined) return "allow";
  const text = raw.trim();
  if (text === "1" || text === "") return "allow";
  if (text === "0") return "refuse";
  throw new RangeError(`${REVIEW_PARTIAL_REFUND_ENV} must be 1 / unset (allow, the default; owner decision D-04) or 0 (refuse)`);
}

export interface CustomerReviewRecord {
  readonly reviewId: string;
  readonly storeId: string;
  readonly reviewerPublicId: string;
  readonly rating: number;
  readonly body?: string;
  readonly status: CustomerReviewStatus;
  readonly revision: number;
  /** هويّةُ مالكِ المتجرِ في CORE لحظةَ التقييم — موضوعُ الإشارة؛ غيابُها يعني «لا إشارة». */
  readonly coreSubjectIdentityId?: string;
  readonly submittedAt: string;
  /**
   * بدايةُ مدّةِ التعديلِ الذاتيّ (CLM-0765): `submitted_at` لأوّلِ تقييمٍ للعميلِ في هذا المتجر،
   * ويرثها كلُّ تقييمٍ يُقدَّم بعد سحب — فلا يفتح السحبُ ثمّ التقديمُ المدّةَ من جديد.
   */
  readonly revisionWindowStartedAt: string;
  /** مرجعُ طلبِ المتجرِ الذي بُني عليه التقييم — داخليٌّ لا يُعرض؛ غائبٌ في صفوفِ ما قبل CLM-0765. */
  readonly orderPublicId?: string;
  readonly revisedAt?: string;
  readonly retractedAt?: string;
  readonly createdAt: string;
}

export interface CustomerReviewRevisionRecord {
  readonly revisionId: string;
  readonly reviewId: string;
  readonly revision: number;
  readonly action: CustomerReviewRevisionAction;
  readonly actorType: CustomerReviewActorType;
  readonly actorPublicId: string;
  readonly adminReasonCode?: CustomerReviewAdminReasonCode;
  readonly previousRating: number;
  readonly newRating?: number;
  readonly previousBody?: string;
  readonly newBody?: string;
  readonly revisedAt: string;
}

// --- الإعداد ------------------------------------------------------------------

/**
 * يقرأ مدّةَ التعديلِ الذاتيِّ بالساعات (CLM-0765). **الغيابُ** (`undefined`) = القيمةُ الافتراضيّةُ
 * التي قرّرها المالك (72، التوجيه §5.2). وقيمةٌ **حاضرةٌ** غيرُ صالحةٍ — ومنها النصُّ الفارغ، فهو
 * غالباً سرٌّ أو متغيّرٌ لم يُملأ في منصّةِ النشر — تُلقي `RangeError` فيسقط الإقلاعُ ولا يُخمّن.
 */
export function parseReviewRevisionWindowHours(raw: string | undefined): number {
  if (raw === undefined) return CUSTOMER_REVIEW_REVISION_WINDOW_HOURS_DEFAULT;
  const text = raw.trim();
  if (!/^[1-9][0-9]{0,3}$/u.test(text)) {
    throw new RangeError(
      `${REVIEW_REVISION_WINDOW_ENV} must be a whole number of hours between 1 and ${CUSTOMER_REVIEW_REVISION_WINDOW_HOURS_MAX}`,
    );
  }
  const hours = Number(text);
  if (hours > CUSTOMER_REVIEW_REVISION_WINDOW_HOURS_MAX) {
    throw new RangeError(
      `${REVIEW_REVISION_WINDOW_ENV} must not exceed ${CUSTOMER_REVIEW_REVISION_WINDOW_HOURS_MAX} hours`,
    );
  }
  return hours;
}

// --- بانياتُ الأخطاء ----------------------------------------------------------

export function customerReviewNotFound(reviewId: string): MarketplaceError {
  return new MarketplaceError("CUSTOMER_REVIEW_NOT_FOUND", "لا تقييمَ بهذا المُعرّف في هذا المتجر.", {
    review_id: reviewId,
  });
}

export function customerReviewAlreadyExists(
  constraint: "ux_customer_reviews_active_reviewer" | "ux_customer_reviews_active_order" = "ux_customer_reviews_active_reviewer",
): MarketplaceError {
  return new MarketplaceError(
    "CUSTOMER_REVIEW_ALREADY_EXISTS",
    "للعميلِ تقييمٌ نشطٌ لهذا المتجر؛ التغييرُ مسارُه التعديل.",
    { constraint },
  );
}

export function customerReviewRetracted(reviewId: string): MarketplaceError {
  return new MarketplaceError("CUSTOMER_REVIEW_RETRACTED", "التقييمُ مسحوبٌ والسحبُ نهائيّ.", {
    review_id: reviewId,
    from_state: "retracted",
  });
}

export function customerReviewRevisionStale(reviewId: string, currentRevision: number): MarketplaceError {
  return new MarketplaceError(
    "CUSTOMER_REVIEW_REVISION_STALE",
    "المراجعةُ المتوقَّعةُ لا تطابق الحاضرة؛ أعِد القراءة.",
    { review_id: reviewId, field: "expected_revision", current_revision: currentRevision },
  );
}

export function customerReviewRevisionDisabled(): MarketplaceError {
  return new MarketplaceError(
    "CUSTOMER_REVIEW_REVISION_DISABLED",
    "التعديلُ والسحبُ الذاتيّان غيرُ مُفعَّلَين: مدّتُهما لم تُضبط بعد.",
    { expected: `${REVIEW_REVISION_WINDOW_ENV} configured by the owner` },
  );
}

export function customerReviewRevisionWindowClosed(
  windowHours: number,
  windowClosedAt: string,
): MarketplaceError {
  return new MarketplaceError(
    "CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED",
    "انقضت مدّةُ التعديلِ الذاتيّ؛ يلزم مسارُ المراجعةِ الإداريّة.",
    { window_hours: windowHours, window_closed_at: windowClosedAt },
  );
}

export function customerReviewSelfReview(): MarketplaceError {
  return new MarketplaceError(
    "CUSTOMER_REVIEW_SELF_REVIEW",
    "لا يقيّم المتجرَ مالكُه ولا عضوٌ نشطٌ في طاقمِه.",
    { expected: "a reviewer outside the store's owner and active staff" },
  );
}

export function customerReviewPurchaseNotFound(): MarketplaceError {
  return new MarketplaceError(
    "CUSTOMER_REVIEW_PURCHASE_NOT_FOUND",
    "لا طلبَ مكتملاً بهذا المرجعِ للعميلِ في هذا المتجر.",
    { field: "order_public_id", expected: "a store order owned by the reviewer for this store" },
  );
}

export function customerReviewPurchaseNotCompleted(state: string): MarketplaceError {
  return new MarketplaceError(
    "CUSTOMER_REVIEW_PURCHASE_NOT_COMPLETED",
    "الطلبُ لم يكتمل بعد: لا تقييمَ قبل التسليمِ وتحصيلِ الدفع.",
    { field: "order_public_id", from_state: state, expected: "fulfillment_state=delivered and payment_state=captured" },
  );
}

export function customerReviewPurchaseRefunded(paymentState: string): MarketplaceError {
  return new MarketplaceError(
    "CUSTOMER_REVIEW_PURCHASE_REFUNDED",
    "الطلبُ مُستردٌّ أو قيدَ الاسترداد؛ لا يُقيَّم.",
    { field: "order_public_id", from_state: paymentState },
  );
}

// --- التحقّقُ من المدخل -------------------------------------------------------

const PUBLIC_ID_PATTERN = /^WS-[0-9]{10}$/u;

/** مرجعُ الطلبِ لازمٌ وبشكلِ المعرّفِ العامّ — وهو مرجعٌ يُقرأ لا دليلٌ يُصدَّق. */
export function assertOrderPublicId(value: unknown, field = "order_public_id"): string {
  if (typeof value !== "string" || !PUBLIC_ID_PATTERN.test(value)) {
    throw validationFailed(field, "WS-########## (a store order public id)");
  }
  return value;
}

export function assertReviewRating(value: unknown, field = "rating"): number {
  if (
    typeof value !== "number" ||
    !Number.isInteger(value) ||
    value < CUSTOMER_REVIEW_RATING_MIN ||
    value > CUSTOMER_REVIEW_RATING_MAX
  ) {
    throw validationFailed(field, `integer ${CUSTOMER_REVIEW_RATING_MIN}..${CUSTOMER_REVIEW_RATING_MAX}`);
  }
  return value;
}

/** نصٌّ اختياريّ: غيابُه مقبولٌ، ونصٌّ فارغٌ أو أطولُ من الحدِّ مرفوض. */
export function assertReviewBody(value: unknown, field = "body"): string | undefined {
  if (value === undefined || value === null) return undefined;
  if (
    typeof value !== "string" ||
    value.trim().length === 0 ||
    [...value].length > CUSTOMER_REVIEW_BODY_MAX_LENGTH
  ) {
    throw validationFailed(field, `non-blank text of at most ${CUSTOMER_REVIEW_BODY_MAX_LENGTH} characters`);
  }
  return value;
}

export function assertExpectedRevisionInput(value: unknown): number {
  if (typeof value !== "number" || !Number.isInteger(value) || value < 1) {
    throw validationFailed("expected_revision", "integer >= 1");
  }
  return value;
}

export function assertAdminReasonCode(value: unknown): CustomerReviewAdminReasonCode {
  if (
    typeof value !== "string" ||
    !(CUSTOMER_REVIEW_ADMIN_REASON_CODES as readonly string[]).includes(value)
  ) {
    throw validationFailed("reason_code", "one of the declared CUSTOMER_REVIEW_ADMIN_REASON_CODES");
  }
  return value as CustomerReviewAdminReasonCode;
}

// --- قواعدُ الأعمال -----------------------------------------------------------

/** لا تقييمَ إلّا لمتجرٍ معتمَد: متجرٌ لم يُعتمَد لا يبيع، فلا عميلَ له يقيّمه. */
export function assertStoreReviewable(state: StoreState): void {
  if (state !== "approved") throw storeNotApproved(state);
}

export function assertNotSelfReview(input: {
  readonly reviewerPublicId: string;
  readonly storeOwnerPublicId: string;
  readonly activeStaffPublicIds: ReadonlyArray<string>;
}): void {
  if (
    input.reviewerPublicId === input.storeOwnerPublicId ||
    input.activeStaffPublicIds.includes(input.reviewerPublicId)
  ) {
    throw customerReviewSelfReview();
  }
}

/** المُراجِعُ يرى تقييمَه وحدَه: تقييمُ غيرِه «غيرُ موجودٍ» له، لا «ممنوع» يكشف وجودَه. */
export function assertReviewAuthor(review: CustomerReviewRecord, actorPublicId: string): void {
  if (review.reviewerPublicId !== actorPublicId) throw customerReviewNotFound(review.reviewId);
}

export function assertReviewActive(review: CustomerReviewRecord): void {
  if (review.status !== "active") throw customerReviewRetracted(review.reviewId);
}

export function assertExpectedRevision(review: CustomerReviewRecord, expectedRevision: number): void {
  if (review.revision !== expectedRevision) {
    throw customerReviewRevisionStale(review.reviewId, review.revision);
  }
}

/**
 * طلبُ المتجرِ كما تُعيده خدمةُ التسليم (مالكتُه) — **مقروءٌ من الخادم**، لا حقلَ فيه من العميل.
 *
 * `storeSlug` هو المحفوظُ في صفِّ الطلبِ عند التسليم، ويُقارَن بالـslug **المحفوظِ في صفِّ المتجرِ
 * هنا** (لا بما كتبه العميلُ في المسار؛ البحثُ بالمسارِ لا يُميّز الحالةَ فيُعيد القانونيّ). والمقارنةُ
 * تعني هويّةَ المتجر لأنّ الـslug هنا **فريدٌ** (`ux_stores_slug_lower`) و**لا يتغيّر** (لا مسارَ
 * تحديثٍ يمسّه) و**لا يُحذف متجر**، والتسليمُ حلّ `store_id` من الـslug نفسِه لحظةَ الطلب. ولم يُكشف
 * `store_id` في عقدِ التسليمِ لأنّ إخفاءَه قرارُ خصوصيّةٍ مكتوبٌ هناك (mappers.ts).
 */
export interface VerifiedStoreOrder {
  readonly orderPublicId: string;
  readonly customerPublicId: string;
  readonly storeSlug: string;
  readonly fulfillmentState: string;
  readonly paymentState: string;
}

/**
 * أهليّةُ الشراءِ للتقييم (التوجيه §5.2 · CLM-0765). الترتيبُ مقصود: الملكيّةُ والمتجرُ أوّلاً
 * وجوابُهما واحدٌ مع «غيرِ موجود» كي لا يكشفَ التقييمُ حالةَ طلبِ غيرِه؛ ثمّ الاسترداد (ينقض
 * المعاملةَ وإن سُلّمت)؛ ثمّ الاكتمال. والحالاتُ المقبولةُ مغلقةٌ في العقد (fail closed).
 */
export function assertPurchaseReviewable(
  order: VerifiedStoreOrder | undefined,
  expected: { readonly orderPublicId: string; readonly reviewerPublicId: string; readonly storeSlug: string },
  policy: { readonly partialRefund: PartialRefundPolicy } = { partialRefund: "refuse" },
): void {
  if (
    order === undefined ||
    order.orderPublicId !== expected.orderPublicId ||
    order.customerPublicId !== expected.reviewerPublicId ||
    order.storeSlug !== expected.storeSlug
  ) {
    throw customerReviewPurchaseNotFound();
  }
  // الاستردادُ الجزئيُّ يُجازُ برايةِ المالكِ وحدَها؛ وحتّى حينئذٍ يلزمُ التسليمُ أدناه.
  const partialAllowed = policy.partialRefund === "allow" && order.paymentState === "partially_refunded";
  if (!partialAllowed && (CUSTOMER_REVIEW_REFUND_PAYMENT_STATES as readonly string[]).includes(order.paymentState)) {
    throw customerReviewPurchaseRefunded(order.paymentState);
  }
  if (!(CUSTOMER_REVIEW_REVIEWABLE_FULFILLMENT_STATES as readonly string[]).includes(order.fulfillmentState)) {
    throw customerReviewPurchaseNotCompleted(order.fulfillmentState);
  }
  if (!partialAllowed && !(CUSTOMER_REVIEW_REVIEWABLE_PAYMENT_STATES as readonly string[]).includes(order.paymentState)) {
    throw customerReviewPurchaseNotCompleted(order.paymentState);
  }
}

/**
 * تقييمٌ جديدٌ بعد سحب: يرث بدايةَ المدّةِ الأولى، ويُرفض إن انقضت (CLM-0765). بلا هذا يصير
 * «اسحبْ ثمّ قيّمْ من جديد» تمديداً لا ينتهي لمدّةٍ قرّر المالكُ أنّها 72 ساعة.
 */
export function assertResubmissionWindow(input: {
  readonly windowHours: number | undefined;
  readonly inheritedWindowStartedAt: string | undefined;
  readonly now: string;
}): void {
  if (input.inheritedWindowStartedAt === undefined) return;
  assertSelfServiceWindow({
    windowHours: input.windowHours,
    submittedAt: input.inheritedWindowStartedAt,
    now: input.now,
  });
}

/** نهايةُ المدّة = بدايتُها (`revision_window_started_at`) + الساعات، بنصِّ ISO. */
export function revisionWindowClosesAt(submittedAt: string, windowHours: number): string {
  return new Date(toEpochMillis(submittedAt, "submitted_at") + windowHours * 3_600_000).toISOString();
}

/**
 * التعديلُ والسحبُ الذاتيّان داخلَ المدّةِ وحدَها. المدّةُ تُقاس من **أوّلِ** تقديمٍ لا من
 * آخرِ تعديل: لو قيست من آخرِ تعديلٍ لصار كلُّ تعديلٍ تمديداً، فلا تنقضي المدّةُ أبداً.
 */
export function assertSelfServiceWindow(input: {
  readonly windowHours: number | undefined;
  readonly submittedAt: string;
  readonly now: string;
}): void {
  if (input.windowHours === undefined) throw customerReviewRevisionDisabled();
  const closesAt = revisionWindowClosesAt(input.submittedAt, input.windowHours);
  if (toEpochMillis(input.now, "now") >= toEpochMillis(closesAt, "window_closed_at")) {
    throw customerReviewRevisionWindowClosed(input.windowHours, closesAt);
  }
}

/** تعديلٌ لا يُغيّر شيئاً مرفوض: كان سيُنتج سحباً وتقييماً في CORE بلا معنى. */
export function assertAmendmentChanges(
  review: CustomerReviewRecord,
  next: { readonly rating: number; readonly body: string | undefined },
): void {
  if (review.rating === next.rating && (review.body ?? undefined) === next.body) {
    throw validationFailed("rating", "a change to rating or body");
  }
}

// --- إشاراتُ CORE -------------------------------------------------------------

export function coreReviewReference(reviewId: string, revision: number): string {
  return `${reviewId}:${revision}`;
}

/** سببُ السحبِ المُرسَلُ إلى CORE — نصٌّ ثابتٌ يُعدّ، لا نثرٌ حرّ. */
export function coreRetractionReason(input: {
  readonly action: CustomerReviewRevisionAction;
  readonly actorType: CustomerReviewActorType;
  readonly adminReasonCode?: CustomerReviewAdminReasonCode;
}): string {
  const verb = input.action === "amended" ? "superseded_by_amendment" : "retracted";
  return input.actorType === "admin"
    ? `admin_${verb}:${input.adminReasonCode ?? "unspecified"}`
    : `reviewer_${verb}`;
}
