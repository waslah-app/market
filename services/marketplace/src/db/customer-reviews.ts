/**
 * مخزنُ تقييماتِ العملاءِ وسجلِّ مراجعاتِها وصندوقِ إشاراتِها إلى CORE (ADR-078 · CLM-0760).
 *
 * ثلاثُ حقائقَ تُحرَس في القاعدةِ لا في الكود:
 *  - تقييمٌ نشطٌ واحدٌ لكلِّ عميلٍ في كلِّ متجر (`ux_customer_reviews_active_reviewer`)؛
 *  - لا كاتبَ يكتب فوق مراجعةٍ لم يرها: التحديثُ مشروطٌ بـ`revision = expected` و`status = 'active'`،
 *    فالكاتبُ الثاني في تسابقٍ يجد صفراً من الصفوفِ لا صفّاً مكتوباً فوقه؛
 *  - السجلُّ إلحاقيٌّ لا تحديثَ فيه، وتسلسلُه فريد (`ux_customer_review_revisions_sequence`).
 *
 * والمُرحِّلُ يحجز الإشاراتِ بـ`FOR UPDATE SKIP LOCKED` ولا يحجز إشارةً لتقييمٍ له إشارةٌ أقدمُ
 * لم تُرسَل: سحبٌ يسبق التقييمَ الذي يسحبه في CORE كان سيُجاب «لم يُستلَم» ثمّ يصل التقييمُ
 * نافذاً بعده، فيبقى في المتوسّطِ ما سحبه صاحبُه.
 */

import { and, asc, desc, eq, isNull, lt, lte, notExists, or, sql, type SQL } from "drizzle-orm";
import { alias } from "drizzle-orm/pg-core";

import type { DbOrTx } from "./client.js";
import { constraintOf } from "./constraints.js";
import { iso } from "./rows.js";
import { customerReviewCoreSignals, customerReviewRevisions, customerReviews } from "./schema.js";
import { boundedPageLimit, type Page } from "./paging.js";
import {
  CUSTOMER_REVIEW_ACTOR_TYPES,
  CUSTOMER_REVIEW_ADMIN_REASON_CODES,
  CUSTOMER_REVIEW_REVISION_ACTIONS,
  CUSTOMER_REVIEW_STATUSES,
} from "../domain/contract-sets.js";
import {
  customerReviewAlreadyExists,
  type CustomerReviewRecord,
  type CustomerReviewRevisionRecord,
} from "../domain/customer-review.js";
import { validationFailed } from "../domain/errors.js";

type ReviewRow = typeof customerReviews.$inferSelect;
type RevisionRow = typeof customerReviewRevisions.$inferSelect;
type SignalRow = typeof customerReviewCoreSignals.$inferSelect;

export type CoreReviewSignalType = "market.review.rated" | "market.review.retracted";

export interface CustomerReviewPageCursor {
  readonly submittedAt: string;
  readonly reviewId: string;
}

export interface CoreReviewSignalRecord {
  readonly signalSequence: number;
  readonly eventId: string;
  readonly reviewId: string;
  readonly eventType: CoreReviewSignalType;
  readonly reviewReference: string;
  readonly organizationId: string;
  readonly payload: Readonly<Record<string, unknown>>;
  readonly occurredAt: string;
  readonly status: "pending" | "submitted" | "dead_lettered";
  readonly attempts: number;
}

function narrow<T extends string>(value: string, allowed: readonly T[], field: string): T {
  if (!(allowed as readonly string[]).includes(value)) throw validationFailed(field, allowed.join("|"));
  return value as T;
}

/** لا يُعاد صفٌّ ممحوٌّ (CLM-0765 F1): كلُّ قراءةٍ تستثني `erased_at`، فبلوغُ هذا خطأٌ في الاستعلام. */
function present(value: string | null, field: string): string {
  if (value === null) throw new Error(`customer review ${field} is erased; erased rows are never returned`);
  return value;
}

function toReview(row: ReviewRow): CustomerReviewRecord {
  return {
    reviewId: row.reviewId,
    storeId: row.storeId,
    reviewerPublicId: present(row.reviewerPublicId, "reviewer_public_id"),
    rating: row.rating,
    ...(row.body === null ? {} : { body: row.body }),
    status: narrow(row.status, CUSTOMER_REVIEW_STATUSES, "status"),
    revision: row.revision,
    ...(row.coreSubjectIdentityId === null ? {} : { coreSubjectIdentityId: row.coreSubjectIdentityId }),
    submittedAt: iso(row.submittedAt),
    revisionWindowStartedAt: iso(row.revisionWindowStartedAt),
    ...(row.orderPublicId === null ? {} : { orderPublicId: row.orderPublicId }),
    ...(row.revisedAt === null ? {} : { revisedAt: iso(row.revisedAt) }),
    ...(row.retractedAt === null ? {} : { retractedAt: iso(row.retractedAt) }),
    createdAt: iso(row.createdAt),
  };
}

function toRevision(row: RevisionRow): CustomerReviewRevisionRecord {
  return {
    revisionId: row.revisionId,
    reviewId: row.reviewId,
    revision: row.revision,
    action: narrow(row.action, CUSTOMER_REVIEW_REVISION_ACTIONS, "action"),
    actorType: narrow(row.actorType, CUSTOMER_REVIEW_ACTOR_TYPES, "actor_type"),
    actorPublicId: present(row.actorPublicId, "actor_public_id"),
    ...(row.adminReasonCode === null
      ? {}
      : { adminReasonCode: narrow(row.adminReasonCode, CUSTOMER_REVIEW_ADMIN_REASON_CODES, "admin_reason_code") }),
    previousRating: row.previousRating,
    ...(row.newRating === null ? {} : { newRating: row.newRating }),
    ...(row.previousBody === null ? {} : { previousBody: row.previousBody }),
    ...(row.newBody === null ? {} : { newBody: row.newBody }),
    revisedAt: iso(row.revisedAt),
  };
}

function toSignal(row: SignalRow): CoreReviewSignalRecord {
  return {
    signalSequence: row.signalSequence,
    eventId: row.eventId,
    reviewId: row.reviewId,
    eventType: narrow(row.eventType, ["market.review.rated", "market.review.retracted"] as const, "event_type"),
    reviewReference: row.reviewReference,
    organizationId: row.organizationId,
    payload: row.payload as Readonly<Record<string, unknown>>,
    occurredAt: iso(row.occurredAt),
    status: narrow(row.status, ["pending", "submitted", "dead_lettered"] as const, "status"),
    attempts: row.attempts,
  };
}

function one<T>(rows: ReadonlyArray<T>, what: string): T {
  const row = rows[0];
  if (row === undefined) throw validationFailed(what, "one written row");
  return row;
}

export class PostgresCustomerReviewStore {
  constructor(private readonly db: DbOrTx) {}

  // --- التقييم ----------------------------------------------------------------

  async insertReview(input: {
    readonly storeId: string;
    readonly reviewerPublicId: string;
    readonly rating: number;
    readonly body: string | undefined;
    readonly coreSubjectIdentityId: string | undefined;
    readonly submittedAt: string;
    /** مرجعُ الطلبِ المُتحقَّقِ منه من خدمةِ التسليم (CLM-0765). */
    readonly orderPublicId: string;
    /** بدايةُ المدّة: الموروثةُ بعد سحب، وإلّا `submittedAt`. */
    readonly revisionWindowStartedAt: string;
  }): Promise<CustomerReviewRecord> {
    try {
      const rows = await this.db
        .insert(customerReviews)
        .values({
          reviewId: sql`gen_random_uuid()`,
          storeId: input.storeId,
          reviewerPublicId: input.reviewerPublicId,
          rating: input.rating,
          body: input.body ?? null,
          status: "active",
          revision: 1,
          coreSubjectIdentityId: input.coreSubjectIdentityId ?? null,
          submittedAt: new Date(input.submittedAt),
          orderPublicId: input.orderPublicId,
          revisionWindowStartedAt: new Date(input.revisionWindowStartedAt),
        })
        .returning();
      return toReview(one(rows, "customer_reviews"));
    } catch (error) {
      const constraint = constraintOf(error);
      if (constraint === "ux_customer_reviews_active_reviewer") throw customerReviewAlreadyExists();
      if (constraint === "ux_customer_reviews_active_order") {
        throw customerReviewAlreadyExists("ux_customer_reviews_active_order");
      }
      throw error;
    }
  }

  async findReview(storeId: string, reviewId: string): Promise<CustomerReviewRecord | undefined> {
    const rows = await this.db
      .select()
      .from(customerReviews)
      .where(and(eq(customerReviews.storeId, storeId), eq(customerReviews.reviewId, reviewId), isNull(customerReviews.erasedAt)))
      .limit(1);
    const row = rows[0];
    return row === undefined ? undefined : toReview(row);
  }

  /**
   * موقفُ العميلِ في هذا المتجرِ **بجملةٍ واحدةٍ، أي بلقطةٍ واحدة** (R-124-1، CLM-0847):
   * - `activeExists`: هل له تقييمٌ نشط.
   * - `earliestWindowStart`: أقدمُ بدايةِ مدّةٍ عبرَ تقييماتِه كلِّها، النشطةِ والمسحوبة (CLM-0765).
   *   `undefined` = لا تقييمَ سابقاً فالمدّةُ تبدأ الآن، والتقييمُ الجديدُ بعدَ سحبٍ يرثها.
   *
   * كانت قراءتين منفصلتين تحتَ READ COMMITTED، فكان كاتبٌ منافسٌ يلتزمُ بينهما يُرى في الثانيةِ
   * دونَ الأولى، فيُرفَضُ الطلبُ بخطأِ المدّةِ (422) بدلَ «موجود» (409). والجملةُ الواحدةُ تقرأُ
   * الحقلين من لقطةٍ واحدة: إمّا ترى المنافسَ فتجيبُ 409، وإمّا لا تراه فيحرسُ القيدُ الفريد.
   */
  async reviewerStanding(
    storeId: string,
    reviewerPublicId: string,
  ): Promise<{ readonly activeExists: boolean; readonly earliestWindowStart: string | undefined }> {
    const rows = await this.db
      .select({
        activeExists: sql<boolean | null>`bool_or(${customerReviews.status} = 'active')`,
        startedAt: sql<Date | string | null>`min(${customerReviews.revisionWindowStartedAt})`,
      })
      .from(customerReviews)
      .where(and(eq(customerReviews.storeId, storeId), eq(customerReviews.reviewerPublicId, reviewerPublicId)));
    const startedAt = rows[0]?.startedAt;
    return {
      activeExists: rows[0]?.activeExists === true,
      earliestWindowStart: startedAt === null || startedAt === undefined ? undefined : iso(new Date(startedAt)),
    };
  }

  /** صفحةُ تقييماتِ متجرٍ — الأحدثُ تقديماً أوّلاً، وبمُرشِّحِ حالةٍ اختياريّ. */
  async listReviewsPage(filter: {
    readonly storeId: string;
    readonly status?: "active" | "retracted";
    readonly limit?: number;
    readonly after?: CustomerReviewPageCursor;
  }): Promise<Page<CustomerReviewRecord, CustomerReviewPageCursor>> {
    const limit = boundedPageLimit(filter.limit);
    const conditions: SQL[] = [eq(customerReviews.storeId, filter.storeId), isNull(customerReviews.erasedAt)];
    if (filter.status !== undefined) conditions.push(eq(customerReviews.status, filter.status));
    if (filter.after !== undefined) {
      const boundary = new Date(filter.after.submittedAt);
      const window = or(
        lt(customerReviews.submittedAt, boundary),
        and(eq(customerReviews.submittedAt, boundary), lt(customerReviews.reviewId, filter.after.reviewId)),
      );
      if (window === undefined) throw validationFailed("cursor", "a decodable keyset position");
      conditions.push(window);
    }
    const rows = await this.db
      .select()
      .from(customerReviews)
      .where(and(...conditions))
      .orderBy(desc(customerReviews.submittedAt), desc(customerReviews.reviewId))
      .limit(limit + 1);
    const page = rows.slice(0, limit).map(toReview);
    const last = rows.length > limit ? page[page.length - 1] : undefined;
    return last === undefined
      ? { items: page }
      : { items: page, nextCursor: { submittedAt: last.submittedAt, reviewId: last.reviewId } };
  }

  /**
   * تحديثٌ مشروطٌ بالمراجعةِ المتوقَّعةِ وبأنّ التقييمَ نشط؛ `undefined` = لم يُطابق صفّ
   * (سبقه كاتبٌ آخر أو سُحب) — والمُنادي يُعيد القراءةَ ليعرف أيَّهما.
   */
  async applyRevision(input: {
    readonly reviewId: string;
    readonly expectedRevision: number;
    readonly action: "amended" | "retracted";
    readonly rating: number;
    readonly body: string | undefined;
    readonly at: string;
  }): Promise<CustomerReviewRecord | undefined> {
    const at = new Date(input.at);
    const rows = await this.db
      .update(customerReviews)
      .set(
        input.action === "amended"
          ? { rating: input.rating, body: input.body ?? null, revision: input.expectedRevision + 1, revisedAt: at }
          : { status: "retracted", revision: input.expectedRevision + 1, revisedAt: at, retractedAt: at },
      )
      .where(
        and(
          eq(customerReviews.reviewId, input.reviewId),
          isNull(customerReviews.erasedAt),
          eq(customerReviews.revision, input.expectedRevision),
          eq(customerReviews.status, "active"),
        ),
      )
      .returning();
    const row = rows[0];
    return row === undefined ? undefined : toReview(row);
  }

  // --- سجلُّ التدقيق ----------------------------------------------------------

  async appendRevision(entry: Omit<CustomerReviewRevisionRecord, "revisionId">): Promise<CustomerReviewRevisionRecord> {
    const rows = await this.db
      .insert(customerReviewRevisions)
      .values({
        revisionId: sql`gen_random_uuid()`,
        reviewId: entry.reviewId,
        revision: entry.revision,
        action: entry.action,
        actorType: entry.actorType,
        actorPublicId: entry.actorPublicId,
        adminReasonCode: entry.adminReasonCode ?? null,
        previousRating: entry.previousRating,
        newRating: entry.newRating ?? null,
        previousBody: entry.previousBody ?? null,
        newBody: entry.newBody ?? null,
        revisedAt: new Date(entry.revisedAt),
      })
      .returning();
    return toRevision(one(rows, "customer_review_revisions"));
  }

  async listRevisions(reviewId: string): Promise<ReadonlyArray<CustomerReviewRevisionRecord>> {
    const rows = await this.db
      .select()
      .from(customerReviewRevisions)
      .where(eq(customerReviewRevisions.reviewId, reviewId))
      .orderBy(asc(customerReviewRevisions.revision));
    return rows.map(toRevision);
  }

  // --- صندوقُ الإشارات --------------------------------------------------------

  async appendSignal(input: {
    readonly reviewId: string;
    readonly eventType: CoreReviewSignalType;
    readonly reviewReference: string;
    readonly organizationId: string;
    readonly payload: Readonly<Record<string, unknown>>;
    readonly occurredAt: string;
  }): Promise<CoreReviewSignalRecord> {
    const at = new Date(input.occurredAt);
    const rows = await this.db
      .insert(customerReviewCoreSignals)
      .values({
        eventId: sql`gen_random_uuid()`,
        reviewId: input.reviewId,
        eventType: input.eventType,
        reviewReference: input.reviewReference,
        organizationId: input.organizationId,
        payload: input.payload,
        occurredAt: at,
        nextAttemptAt: at,
      })
      .returning();
    return toSignal(one(rows, "customer_review_core_signals"));
  }

  /** إشارةُ التقييمِ المُسجَّلةُ تحت مرجعٍ — كي يُسحب في المستأجرِ نفسِه الذي سُجّل فيه. */
  async findRatedSignal(reviewReference: string): Promise<CoreReviewSignalRecord | undefined> {
    const rows = await this.db
      .select()
      .from(customerReviewCoreSignals)
      .where(
        and(
          eq(customerReviewCoreSignals.eventType, "market.review.rated"),
          eq(customerReviewCoreSignals.reviewReference, reviewReference),
        ),
      )
      .limit(1);
    const row = rows[0];
    return row === undefined ? undefined : toSignal(row);
  }

  async listSignals(reviewId: string): Promise<ReadonlyArray<CoreReviewSignalRecord>> {
    const rows = await this.db
      .select()
      .from(customerReviewCoreSignals)
      .where(eq(customerReviewCoreSignals.reviewId, reviewId))
      .orderBy(asc(customerReviewCoreSignals.signalSequence));
    return rows.map(toSignal);
  }

  /**
   * يحجز إشاراتٍ مستحقّةً بالترتيب — داخلَ معاملةِ المُرحِّل. ولا يحجز إشارةً لتقييمٍ له إشارةٌ
   * أقدمُ غيرُ مُرسَلة (معلّقةٌ أو ميّتة): ترتيبُ كلِّ تقييمٍ يُحفظ ولو تأخّر.
   */
  async claimDueSignals(now: string, limit: number): Promise<ReadonlyArray<CoreReviewSignalRecord>> {
    const older = alias(customerReviewCoreSignals, "older_signal");
    const rows = await this.db
      .select()
      .from(customerReviewCoreSignals)
      .where(
        and(
          eq(customerReviewCoreSignals.status, "pending"),
          lte(customerReviewCoreSignals.nextAttemptAt, new Date(now)),
          notExists(
            this.db
              .select({ one: sql`1` })
              .from(older)
              .where(
                and(
                  eq(older.reviewId, customerReviewCoreSignals.reviewId),
                  lt(older.signalSequence, customerReviewCoreSignals.signalSequence),
                  or(eq(older.status, "pending"), eq(older.status, "dead_lettered")),
                ),
              ),
          ),
        ),
      )
      .orderBy(asc(customerReviewCoreSignals.nextAttemptAt), asc(customerReviewCoreSignals.signalSequence))
      .limit(limit)
      .for("update", { of: customerReviewCoreSignals, skipLocked: true });
    return rows.map(toSignal);
  }

  async markSignalSubmitted(signalSequence: number, at: string): Promise<void> {
    await this.db
      .update(customerReviewCoreSignals)
      .set({
        status: "submitted",
        submittedAt: new Date(at),
        attempts: sql`${customerReviewCoreSignals.attempts} + 1`,
        lastError: null,
        updatedAt: new Date(at),
      })
      .where(eq(customerReviewCoreSignals.signalSequence, signalSequence));
  }

  async markSignalRetry(signalSequence: number, input: { readonly at: string; readonly nextAttemptAt: string; readonly error: string }): Promise<void> {
    await this.db
      .update(customerReviewCoreSignals)
      .set({
        attempts: sql`${customerReviewCoreSignals.attempts} + 1`,
        nextAttemptAt: new Date(input.nextAttemptAt),
        lastError: input.error.slice(0, 2000),
        updatedAt: new Date(input.at),
      })
      .where(eq(customerReviewCoreSignals.signalSequence, signalSequence));
  }

  async markSignalDeadLettered(signalSequence: number, input: { readonly at: string; readonly error: string }): Promise<void> {
    await this.db
      .update(customerReviewCoreSignals)
      .set({
        status: "dead_lettered",
        attempts: sql`${customerReviewCoreSignals.attempts} + 1`,
        lastError: input.error.slice(0, 2000),
        updatedAt: new Date(input.at),
      })
      .where(eq(customerReviewCoreSignals.signalSequence, signalSequence));
  }
}
