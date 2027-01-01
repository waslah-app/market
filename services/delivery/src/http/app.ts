/**
 * Delivery HTTP boundary — Fastify app (ADR-026 §4.2, lifted for the network
 * edge in review 6/N · contracts/api.openapi.yml).
 *
 * Exactly the nine routes the contract publishes, no more: a route that is not
 * in the contract is a private API nobody documented, and the first client that
 * finds it makes it permanent.
 *
 *   POST /store-orders                                 → 201 (Idempotency-Key)
 *   GET  /store-orders/{orderPublicId}                 → 200
 *   POST /store-orders/{orderPublicId}/cancellation    → 200 (Idempotency-Key)
 *   PUT  /store-orders/{orderPublicId}/payment-mirror  → 200 (Idempotency-Key)
 *   POST /store-orders/{orderPublicId}/confirmation    → 200 (Idempotency-Key)
 *   POST /store-orders/{orderPublicId}/fulfillment-transition → 200 (Idempotency-Key)
 *   GET  /store-orders/{orderPublicId}/delivery-task   → 200
 *   GET  /delivery/health                              → 200 (liveness)
 *   GET  /delivery/ready                               → 200/503 (readiness)
 *
 * ومعَها مساراتُ **تشغيلٍ** لا ينشرُها العقدُ لأنَّها ليستْ وعداً لعميلٍ،
 * وموضعُ توصيفِها `docs/04-api/DELIVERY_HTTP.md`:
 *
 *   POST /delivery/idempotency-keys/sweep              → 200 (المراجعةُ 13/N · §4.15)
 *   GET  /delivery/inventory-conflicts                 → 200 (المراجعةُ 16/N · §4.18)
 *   POST /delivery/inventory-conflicts/{adjustmentId}/acknowledgement
 *                                                      → 200 (المراجعةُ 18/N · §4.20)
 *
 * ## هويّةُ الخدمةِ مفروضةٌ على الاثنَي عشرَ جميعاً (`M1-04` · المراجعةُ 17/N)
 *
 * عشرةٌ مُغلَقةٌ بصلاحيّةٍ، ومسارَا الرصدِ (`/delivery/health` ·
 * `/delivery/ready`) مفتوحانِ **بتصنيفٍ صريحٍ** لا بإغفالٍ. والحُجّةُ لكلِّ قرارٍ
 * عندَ التصنيفِ أدناهُ وفي [`service-identity.ts`](./service-identity.ts).
 * ومسارٌ يُسجَّلُ بلا تصنيفٍ **يُسقِطُ الإقلاعَ**.
 *
 * ## Injected ports — this app never opens a database
 *
 * Every dependency arrives through `DeliveryHttpDeps`. Unit tests build the
 * app with fakes and assert real HTTP status codes and bodies; production
 * wiring lives in `server.ts`. An app that constructed its own `pg.Pool`
 * could not be tested without a database, and the tests that matter most
 * (does a refused cancellation really answer 409?) would silently not run.
 *
 * ## One error handler, no try/catch in handlers
 *
 * Handlers throw `DeliveryError` (or let a port throw) and a single
 * `setErrorHandler` translates through `sendDeliveryError`. Per-handler
 * try/catch would mean the same error translated in five places, and the
 * first route that forgot the body shape would answer something no client
 * can parse.
 *
 * ## The catalog port is OPTIONAL, and its absence is a 503 — not a fake
 *
 * `POST /store-orders` needs marketplace prices (§2.3). Review 8/N built the
 * real HTTP catalog adapter — placement now carries `store_slug`, which is the
 * reference marketplace actually publishes (§4.11) — so the port CAN be wired,
 * and in production it is. It stays optional here for one reason: an operator
 * may deliberately run this service without a catalog, and then the route must
 * answer `503 DELIVERY_MARKETPLACE_UNAVAILABLE` rather than invent prices,
 * while reads, cancellation, the payment mirror and confirmation — none of
 * which need a catalog — keep working fully.
 *
 * ## Liveness AND readiness — two routes because they answer two questions
 *
 * `GET /delivery/health` stays dependency-free: it answers "is this process
 * alive?", and coupling it to the database would let a database blink trigger
 * restarts. `GET /delivery/ready` (added to the contract in review 7/N,
 * §4.9-4 lifted) answers "should traffic come here?" by actually probing the
 * database. RISK-0030 is the precedent being avoided: `health: ok` while every
 * read answered 503.
 *
 * Readiness answers `ReadinessResponse` on 503 as well as 200 — the single
 * declared exception to "every failure is an `ErrorResponse`" (errors.md rule
 * 6), because an unready dependency is a state to report, not a defect to
 * translate. And what is not probed is not claimed: with no catalog port the
 * response lists `marketplace_catalog_not_wired` in `not_claimed` while still
 * reporting 200 if the database answers, because reads, cancellation and the
 * payment routes ARE servable then. Letting an unwireable dependency pin readiness at 503 forever
 * would make the route useless and it would be turned off — which is how a
 * service ends up with no readiness check at all.
 *
 * ## The idempotency key is required, and parsed here — not in the use case
 *
 * All four writes demand `Idempotency-Key` (§4.10). The header and the request
 * fingerprint are wire concerns, so the HTTP layer builds the intent and hands
 * it inward; the use cases and the store never read a header. A replay is
 * answered with the STORED status and body plus `Idempotent-Replay: true`, so
 * a client can tell "created" from "already created" without diffing bodies.
 */

import Fastify, { type FastifyInstance, type FastifyReply } from "fastify";

import { DeliveryError } from "../domain/errors.js";
import type {
  IdempotencyIntent,
  InventoryConflictAcknowledgementPort,
  RelayDeadLetterReadPort,
  RelayRequeuePort,
  RelayDeadLetterAcknowledgementPort,
  InventoryConflictReadPort,
  InventoryReservationPort,
  InventoryReservationStore,
  ReadinessProbePort,
  StoreOrderCatalogPort,
  IdempotencyKeySweepPort,
  StoreOrderReadPort,
  StoreOrderWritePort,
} from "../ports.js";
import { assertIdempotencyKey, deriveRequestFingerprint } from "../domain/idempotency.js";
import {
  composeConflictAcknowledger,
  type InventoryConflictRow,
} from "../domain/inventory-conflict.js";
import { sendDeliveryError } from "./errors.js";
import { endUserOwnershipDenied } from "@wasla/service-auth/fastify";
import type { UserAssertionMode, UserAssertionPublicKeys } from "@wasla/service-auth";
import {
  DELIVERY_SCOPES,
  registerServiceIdentity,
  type DeliveryRouteConfig,
  type DeliveryServiceIdentityOptions,
} from "./service-identity.js";
import { toDeliveryTaskResponse, toStoreOrderResponse } from "./mappers.js";
import {
  parseCancelBody,
  parseFulfillmentTransitionBody,
  parseOrderPublicIdParam,
  parsePaymentMirrorBody,
  parsePlaceStoreOrderBody,
} from "./requests.js";
import type {
  DependencyObservation,
  DependencyObservationPort,
} from "../domain/dependency-probe.js";
import { buildReadinessResponse } from "./readiness.js";
import {
  RELAY_DEAD_LETTER_THRESHOLDS,
  classifyRelayDeadLetterSeverity,
  RELAY_DEAD_LETTER_LEDGERS,
  type RelayDeadLetterLedger,
} from "../domain/relay-dead-letters.js";
import { RELAY_REQUEUE_TARGET_STATUS } from "../domain/relay-reprocess.js";
import {
  RELAY_ACKNOWLEDGEMENT_REASON_MAX_LENGTH,
  RELAY_ACKNOWLEDGEMENT_REASON_MIN_LENGTH,
  normalizeRelayAcknowledgementReason,
} from "../domain/relay-acknowledgement.js";
import { placeStoreOrder } from "../use-cases/place-store-order.js";
import { cancelStoreOrder } from "../use-cases/cancel-store-order.js";
import { mirrorPayment } from "../use-cases/mirror-payment.js";
import { confirmStoreOrder } from "../use-cases/confirm-store-order.js";
import { fulfillmentTransition } from "../use-cases/fulfillment-transition.js";
import { sweepExpiredIdempotencyKeys } from "../use-cases/sweep-expired-idempotency-keys.js";
import { canonicalJson } from "./canonical-json.js";

export interface DeliveryHttpDeps {
  readonly readPort: StoreOrderReadPort;
  readonly writePort: StoreOrderWritePort;
  /** Absent → `POST /store-orders` answers 503 (see the file header). */
  readonly catalogPort?: StoreOrderCatalogPort;
  /** Absent → `POST /store-orders` answers 503 (review 10/N). */
  readonly reservationPort?: InventoryReservationPort;
  /** Required by placement and cancellation when `reservationPort` is wired. */
  readonly reservationStore?: InventoryReservationStore;
  /** Absent → `GET /delivery/ready` answers 503 `probe_not_wired`: an
   *  un-probed dependency is never reported as healthy. */
  readonly readinessPort?: ReadinessProbePort;
  /**
   * Absent → `POST /delivery/idempotency-keys/sweep` answers 500
   * `DELIVERY_INTERNAL_ERROR` (خلافاً لـ503 التي تعني تبعيّةً خارجيّةً عاجزةً:
   * مُكنسةٌ غيرُ مُركَّبةٍ خطأُ تركيبٍ عندَنا لا عجزُ جارٍ): مُكنسةٌ غيرُ مُركَّبةٍ لا تُجيبُ «مسحتُ صفراً»،
   * فالصفرُ الكاذبُ يُقرأُ نظافةً (المراجعةُ 13/N · ADR-026 §4.15).
   */
  readonly idempotencySweepPort?: IdempotencyKeySweepPort;
  /**
   * رصدُ حدِّ السوقِ للجاهزيّةِ (المراجعةُ 15/N · ADR-026 §4.17).
   *
   * غائبٌ ⇒ `GET /delivery/ready` يبقى على `marketplace_catalog_not_probed`
   * كما كانَ: تركيبٌ بلا مسبارٍ لا يدّعي سبراً. وموجودٌ ⇒ يُنشَرُ الرصدُ في
   * `dependencies` **ولا يُغيّرُ `status`** — العطلُ في خدمةٍ أخرى لا يُخرِجُ
   * هذه الخدمةَ من الدورةِ (`http/readiness.ts` يُفصِّلُ الحُجّةَ).
   */
  readonly marketplaceObservationPort?: DependencyObservationPort;
  /**
   * قراءةُ راياتِ تضاربِ المخزونِ (المراجعةُ 16/N · ADR-026 §4.18).
   *
   * غائبٌ ⇒ `GET /delivery/inventory-conflicts` يُجيبُ 500
   * `DELIVERY_INTERNAL_ERROR` لا 200 بقائمةٍ فارغةٍ: قائمةٌ فارغةٌ تُقرأُ
   * «لا تضاربَ» والحقيقةُ «لا أدري» — وهي أخطرُ من خطأٍ مُعلَنٍ
   * (نفسُ حُجّةِ `idempotencySweepPort`: الصفرُ الكاذبُ يُقرأُ نظافةً).
   */
  readonly inventoryConflictReadPort?: InventoryConflictReadPort;
  /**
   * كتابةُ إقرارِ رايةٍ (المراجعةُ 18/N · ADR-026 §4.20).
   *
   * غائبٌ ⇒ `POST …/acknowledgement` يُجيبُ 500 `DELIVERY_INTERNAL_ERROR` —
   * **ولا 200 «أُقِرَّت»**، وهذا أشدُّ من نظيرِهِ في مسارِ القراءةِ: قائمةٌ فارغةٌ
   * كاذبةٌ تُقرأُ نظافةً، أمّا إقرارٌ كاذبٌ فيُغلِقُ حادثةً **حقيقيّةً** في ذهنِ
   * مُشغِّلٍ ولا يُبقي لها أثراً في القاعدةِ يُراجَعُ.
   */
  readonly inventoryConflictAcknowledgementPort?: InventoryConflictAcknowledgementPort;
  /**
   * قياسُ الرسائلِ المسمومةِ في دفترَي الاستهلاكِ (المراجعةُ 21/N · ADR-026 §4.23).
   *
   * غائبٌ ⇒ `GET /delivery/relay/dead-letters` يُجيبُ 500 `DELIVERY_INTERNAL_ERROR`
   * **ولا 200 بمقياسٍ صفريٍّ**: صفرٌ غيرُ مقيسٍ يُقرأُ «لا فقدَ» فيُغلِقُ لوحةَ
   * مُشغِّلٍ على خبرٍ لم يُسأَلْ عنهُ أحدٌ — وهذا أخطرُ من صفرٍ في قائمةٍ
   * (§4.18)، لأنَّ هذا المسارَ نفسُهُ هوَ العينُ التي تُراقِبُ الفقدَ.
   */
  readonly relayDeadLetterReadPort?: RelayDeadLetterReadPort;
  /**
   * إعادةُ صفٍّ مسمومٍ إلى الطابورِ (المراجعةُ 22/N · `M5-13R` · ADR-026 §4.24).
   *
   * **منفذٌ ثانٍ اختياريٌّ مستقلٌّ عن منفذِ القراءةِ** — لا حقلٌ واحدٌ يخدمُ
   * الاثنَينِ: تركيبةٌ تريدُ لوحةَ رصدٍ **تقرأُ ولا تُحرِّكُ** تُركِّبُ القراءةَ
   * وحدَها، وذلكَ لا يُمكِنُ لو كانَ المنفذُ واحداً. وغيابُهُ ⇒ المسارُ يُجيبُ
   * 500 `DELIVERY_INTERNAL_ERROR` **ولا 202 «أُعيدَ»**: ادّعاءُ إعادةٍ لم تقعْ
   * يجعلُ مُشغِّلاً يُغلِقُ حادثةً على فقدٍ ما زالَ قائماً.
   */
  readonly relayRequeuePort?: RelayRequeuePort;
  /**
   * إقرارُ صفٍّ مسمومٍ (المراجعةُ 24/N · M5-13 · ADR-026 §4.27).
   *
   * **منفذٌ ثالثٌ اختياريٌّ مستقلٌّ** — تركيبةٌ تملِكُ عيناً ويداً ولا تريدُ
   * أن يُسكَتَ تنبيهٌ في بيئتِها أصلاً تترُكُ هذا فارغاً. وغيابُهُ ⇒ المسارُ
   * يُجيبُ 500 `DELIVERY_INTERNAL_ERROR` **ولا 200 «أُقِرَّ»**: إقرارٌ مُدّعى لمّا
   * يُكتَبْ يُغلِقُ حادثةً في ذهنِ مُشغِّلٍ ويُبقي التنبيهَ يرنُّ بلا أثرٍ في
   * القاعدةِ يُراجَعُ — وهوَ أسوأُ من رفضٍ صريحٍ.
   */
  readonly relayDeadLetterAcknowledgementPort?: RelayDeadLetterAcknowledgementPort;
  /**
   * فرضُ هويّةِ الخدمةِ على هذا الحدِّ (`M1-04`، الموجةُ السادسةُ · المراجعةُ
   * 17/N). **إلزاميٌّ بلا قيمةٍ افتراضيّةٍ بقصدٍ**: قيمةٌ افتراضيّةٌ «بلا فرضٍ»
   * تجعلُ نسيانَ التركيبِ في جذرٍ واحدٍ يمرُّ صامتاً في كلِّ اختبارٍ ويُكشَفُ في
   * الإنتاجِ وحدَهُ. والتفصيلُ في `http/service-identity.ts`.
   */
  readonly serviceIdentity: DeliveryServiceIdentityOptions;
  /** ADR-060 P2 (CLM-0474): user assertion config for asserted routes (D1, D3). */
  readonly userAssertion?: {
    readonly mode: UserAssertionMode;
    readonly publicKeys: UserAssertionPublicKeys;
    readonly skewSeconds?: number;
  };
  /**
   * CLM-0704 (ADR-077): the WASLA CORE tenant + service for field-execution
   * requests. Set → every confirmation enqueues `market.order.created` v1.
   */
  readonly coreFulfillment?: { readonly organizationId: string; readonly requestedService: string };
  /** Injected for determinism in tests; defaults to the real clock/uuid. */
  readonly newUuid?: () => string;
  readonly now?: () => string;
}

export interface DeliveryHttpApp {
  readonly fastify: FastifyInstance;
  readonly close: () => Promise<void>;
}

/**
 * Replay a stored first response: its status, its body, plus an explicit
 * header. Without the header a client cannot distinguish "created now" from
 * "created earlier", and a retry that silently looks like a fresh 201 hides
 * the very duplicate the key prevented.
 */
function sendReplay(reply: FastifyReply, status: number, body: unknown): FastifyReply {
  return reply.status(status).header("Idempotent-Replay", "true").send(body);
}

/**
 * حدودُ جَولةِ المسحِ من الجسمِ — اختياريّةٌ كلُّها.
 *
 * والتحقُّقُ صريحٌ لا `Number(x) || default`: صفرٌ وسالبٌ وكسرٌ ونصٌّ كلُّها
 * أخطاءُ منادٍ تُقالُ لهُ بـ400، لا قيمٌ تُصحَّحُ لهُ صامتةً إلى الافتراضِ
 * (`errors.md` القاعدةُ 3).
 */
function parseSweepOptions(
  body: unknown,
  traceId: string,
): { batchSize?: number; maxBatches?: number } {
  if (body === undefined || body === null) return {};
  if (typeof body !== "object" || Array.isArray(body)) {
    throw new DeliveryError("DELIVERY_VALIDATION_FAILED", "جسمُ المسحِ كائنٌ أو لا شيءَ", {
      traceId,
      details: { field: "body", actual: Array.isArray(body) ? "array" : typeof body },
    });
  }
  const raw = body as Record<string, unknown>;
  const read = (field: "batch_size" | "max_batches"): number | undefined => {
    const value = raw[field];
    if (value === undefined || value === null) return undefined;
    if (typeof value !== "number" || !Number.isInteger(value) || value < 1) {
      throw new DeliveryError("DELIVERY_VALIDATION_FAILED", "حدُّ المسحِ عددٌ صحيحٌ ≥ 1", {
        traceId,
        details: { field, actual: String(value) },
      });
    }
    return value;
  };
  const batchSize = read("batch_size");
  const maxBatches = read("max_batches");
  return {
    ...(batchSize === undefined ? {} : { batchSize }),
    ...(maxBatches === undefined ? {} : { maxBatches }),
  };
}

/**
 * مُعامِلاتُ استعلامِ راياتِ التضاربِ — تُرفَضُ ولا تُصحَّحُ صامتةً.
 *
 * وأرقامُ `limit` **عشريةٌ فقط**: `Number("0x10")` يُعطي 16 و`Number.isInteger` يرضى
 * بهِ، ومُشغِّلٌ كتبَ `0x10` لم يطلبْ 16 — بل أخطأَ، والتصحيحُ الصامتُ يخفي
 * خطأَهُ. (نفسُ قاعدةِ حاسماتِ البيئةِ في هذا المستودعِ.)
 *
 * وتحقُّقُ `event_type_limit` في مسارِ المسمومِ يتبعُ نفسَ القاعدةِ حرفاً.
 */

/**
 * سقفُ تفصيلِ أنواعِ الأحداثِ لكلِّ دفترٍ (المراجعةُ 21/N).
 *
 * والافتراضُ عشرةٌ لا خمسونَ: هذا مسارُ **رصدٍ** يُنادى دوريًّا، وتفصيلٌ
 * طويلٌ في كلِّ دقيقةٍ حملٌ لا يقرأُهُ أحدٌ. والمجموعُ لا يُسقَفُ أبداً — السقفُ
 * على التفصيلِ وحدَهُ، فمجموعٌ مسقوفٌ كانَ سيُقرأُ عدداً أقلَّ ممّا وقعَ.
 */
const RELAY_DEAD_LETTER_EVENT_TYPE_DEFAULT_LIMIT = 10;
const RELAY_DEAD_LETTER_EVENT_TYPE_MAX_LIMIT = 100;

function parseRelayDeadLettersQuery(
  query: unknown,
  traceId: string,
): { eventTypeLimit: number } {
  const raw = (query ?? {}) as Record<string, unknown>;
  const rawLimit = raw["event_type_limit"];
  if (rawLimit === undefined || rawLimit === null || rawLimit === "") {
    return { eventTypeLimit: RELAY_DEAD_LETTER_EVENT_TYPE_DEFAULT_LIMIT };
  }

  const text = String(rawLimit);
  const decimalOnly = /^[0-9]+$/u.test(text);
  const parsed = Number(text);
  if (
    !decimalOnly ||
    !Number.isInteger(parsed) ||
    parsed < 1 ||
    parsed > RELAY_DEAD_LETTER_EVENT_TYPE_MAX_LIMIT
  ) {
    throw new DeliveryError(
      "DELIVERY_VALIDATION_FAILED",
      `\`event_type_limit\` عددٌ عشريٌّ صحيحٌ بينَ 1 و${RELAY_DEAD_LETTER_EVENT_TYPE_MAX_LIMIT}`,
      { traceId, details: { field: "event_type_limit", actual: text } },
    );
  }

  return { eventTypeLimit: parsed };
}

const INVENTORY_CONFLICTS_DEFAULT_LIMIT = 50;
const INVENTORY_CONFLICTS_MAX_LIMIT = 500;

function parseInventoryConflictsQuery(
  query: unknown,
  traceId: string,
): { unacknowledgedOnly: boolean; limit: number } {
  const raw = (query ?? {}) as Record<string, unknown>;

  const rawUnack = raw["unacknowledged_only"];
  let unacknowledgedOnly = true; // الافتراضُ ما يحتاجُهُ مُشغِّلٌ في حادثةٍ.
  if (rawUnack !== undefined && rawUnack !== null && rawUnack !== "") {
    if (rawUnack !== "true" && rawUnack !== "false") {
      throw new DeliveryError(
        "DELIVERY_VALIDATION_FAILED",
        "`unacknowledged_only` تقبلُ `true` أو `false` حرفاً",
        { traceId, details: { field: "unacknowledged_only", actual: String(rawUnack) } },
      );
    }
    unacknowledgedOnly = rawUnack === "true";
  }

  const rawLimit = raw["limit"];
  let limit = INVENTORY_CONFLICTS_DEFAULT_LIMIT;
  if (rawLimit !== undefined && rawLimit !== null && rawLimit !== "") {
    const text = String(rawLimit);
    const decimalOnly = /^[0-9]+$/u.test(text);
    const parsed = Number(text);
    if (!decimalOnly || !Number.isInteger(parsed) || parsed < 1 || parsed > INVENTORY_CONFLICTS_MAX_LIMIT) {
      throw new DeliveryError(
        "DELIVERY_VALIDATION_FAILED",
        `\`limit\` عددٌ عشريٌّ صحيحٌ بينَ 1 و${INVENTORY_CONFLICTS_MAX_LIMIT}`,
        { traceId, details: { field: "limit", actual: text } },
      );
    }
    limit = parsed;
  }

  return { unacknowledgedOnly, limit };
}

/**
 * صورةُ الرايةِ على السلكِ — **دالّةٌ واحدةٌ لمسارَينِ** (المراجعةُ 18/N).
 *
 * القراءةُ والإقرارُ يُظهِرانِ نفسَ الكائنِ، ونسخُ حروفِ الحقولِ في مُعالِجَينِ
 * يعني أنَّ أوّلَ حقلٍ يُضافُ لاحقاً يظهرُ في مسارٍ ويغيبُ عن الآخرِ — فيرى
 * المُشغِّلُ صفّاً في القائمةِ لا يُطابِقُ الصفَّ الذي أقرَّهُ للحظتِهِ.
 * ولا `trace_id` هنا في الجسمِ العامِّ: هوَ في الصفِّ للتحقيقِ، ومغلَّفُ الجوابِ
 * يحملُ `trace_id` الطلبِ الحاليِّ لا تتبُّعَ الحدثِ الأصليِّ — والاثنانِ في حقلٍ
 * واحدٍ خلطٌ يُضيِّعُ التحقيقَ.
 */
function toInventoryConflictWire(row: InventoryConflictRow): Record<string, unknown> {
  return {
    adjustment_id: row.adjustmentId,
    marketplace_event_id: row.marketplaceEventId,
    store_id: row.storeId,
    product_id: row.productId,
    conflict_kind: row.kind,
    reason_code: row.reasonCode,
    quantity_delta: row.quantityDelta,
    observed_quantity_after: row.observedQuantityAfter,
    adjustment_sequence: row.adjustmentSequence,
    affected_order_count: row.affectedOrderCount,
    affected_units_total: row.affectedUnitsTotal,
    affected_order_public_ids: row.affectedOrderPublicIds,
    changes_order_state: row.changesOrderState,
    occurred_for: row.occurredFor,
    detected_at: row.detectedAt,
    acknowledged_at: row.acknowledgedAt,
    acknowledged_by: row.acknowledgedBy,
  };
}

/**
 * `adjustmentId` من المسارِ — **UUID أو 400، لا 404**.
 *
 * ولمَ لا 404؟ لأنَّ `not-a-uuid` ليسَ «رايةً غيرَ موجودةٍ» بل نداءٌ معطوبٌ:
 * مُشغِّلٌ لصقَ سطراً كاملاً من سجلٍّ يجبُ أن يُقالَ لهُ «شكلُ المُعرِّفِ خطأٌ» لا
 * «لا رايةَ» — والثاني يُرسِلُهُ يبحثُ في القاعدةِ عن صفٍّ موجودٍ. ولولا هذا
 * الحاجزُ لبلغَ النصُّ `::uuid` في العبارةِ فارتدَّ خطأَ قاعدةٍ خاماً (22P02)
 * مُترجَماً 500 — أي عيبٌ عندَنا على خطأِ منادٍ.
 */
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/u;

function parseAdjustmentIdParam(params: unknown, traceId: string): string {
  const raw = (params ?? {}) as Record<string, unknown>;
  const value = raw["adjustmentId"];
  if (typeof value !== "string" || !UUID_PATTERN.test(value.toLowerCase())) {
    throw new DeliveryError("DELIVERY_VALIDATION_FAILED", "`adjustmentId` مُعرِّفُ UUID", {
      traceId,
      details: { field: "adjustmentId" },
    });
  }
  return value.toLowerCase();
}

/**
 * مُعامِلا مسارِ الإعادةِ: اسمُ الدفترِ ومُعرِّفُ الحدثِ (المراجعةُ 22/N · §4.24).
 *
 * واسمُ الدفترِ يُطابَقُ بالقائمةِ **المُصرَّحةِ** لا بنمطٍ: القائمةُ هيَ نفسُها
 * التي يشتقُّ منها المُحوِّلُ أسماءَ جداولِهِ، فاسمٌ لا يُطابِقُها يُرَدُّ 400
 * **قبلَ** أن يقتربَ من نصِّ استعلامٍ — وهذا هوَ سببُ انعدامِ سطحِ الحقنِ هناك،
 * لا التهذيبُ.
 */
function parseRequeueParams(
  params: unknown,
  traceId: string,
): { ledger: RelayDeadLetterLedger; eventId: string } {
  const raw = (params ?? {}) as Record<string, unknown>;

  const rawLedger = raw["ledger"];
  const ledger = RELAY_DEAD_LETTER_LEDGERS.find((candidate) => candidate === rawLedger);
  if (ledger === undefined) {
    throw new DeliveryError(
      "DELIVERY_VALIDATION_FAILED",
      `\`ledger\` أحدُ: ${RELAY_DEAD_LETTER_LEDGERS.join(" · ")}`,
      {
        traceId,
        details: {
          field: "ledger",
          expected: RELAY_DEAD_LETTER_LEDGERS.join(","),
          actual: typeof rawLedger === "string" ? rawLedger : String(rawLedger),
        },
      },
    );
  }

  const rawEventId = raw["eventId"];
  if (typeof rawEventId !== "string" || !UUID_PATTERN.test(rawEventId.toLowerCase())) {
    throw new DeliveryError("DELIVERY_VALIDATION_FAILED", "`eventId` مُعرِّفُ UUID", {
      traceId,
      details: { field: "eventId" },
    });
  }

  return { ledger, eventId: rawEventId.toLowerCase() };
}

/**
 * جسمُ الإقرارِ: **لا جسمَ**. وأيُّ جسمٍ يُرَدُّ 400 ولا يُتَجاهَلُ صامتاً.
 *
 * وهذا أهمُّ قرارٍ في هذا المسارِ. المنادي الذي يبعثُ
 * `{"acknowledged_by":"فريقُ العملياتِ"}` **يظنُّ أنَّهُ سمّى المُقِرَّ**؛ وتجاهُلُ
 * الحقلِ صامتاً يعني أنَّ الصفَّ سيحملُ اسماً آخرَ غيرَ الذي أرسلَهُ وهوَ لا
 * يدري — أي دفترُ مسؤوليّةٍ يُخالِفُ ما يعتقدُهُ مَن كتبَ فيهِ. فالرفضُ الصريحُ
 * هوَ الذي يُعلِّمُهُ أنَّ المُقِرَّ من الرمزِ لا من الجسمِ.
 *
 * ومُحلِّلُ هذا التطبيقِ يجعلُ الجسمَ الفارغَ `undefined` (انظرْ
 * `addContentTypeParser` أدناهُ)، فالنداءُ الشريفُ `curl -X POST` يمرُّ بلا
 * تحايُلٍ.
 */
function assertNoAcknowledgementBody(body: unknown, traceId: string): void {
  if (body === undefined || body === null) return;
  if (typeof body === "object" && !Array.isArray(body) && Object.keys(body).length === 0) return;
  throw new DeliveryError(
    "DELIVERY_VALIDATION_FAILED",
    "لا جسمَ لهذا المسارِ — المُقِرُّ يُؤخَذُ من الهويّةِ المُثبَتةِ لا من الجسمِ (ADR-026 §4.20)",
    { traceId, details: { field: "body" } },
  );
}

/**
 * جسمُ الإقرارِ: **مفتاحٌ واحدٌ وهوَ `reason`** (المراجعةُ 24/N · §4.27).
 *
 * ## ولمَ جسمٌ هنا ولا جسمَ هناكَ (§4.20 · §4.25)؟
 *
 * الفرقُ ليسَ تفضيلاً: هناكَ كانَ الجسمُ يُحاوِلُ أن يقولَ **مَن** — وهذا
 * مملوكٌ للرمزِ المُثبَتِ وحدَهُ، فرُدَّ الجسمُ كلُّهُ. وهنا يقولُ **لماذا**
 * — وهذا مما لا يعرِفُهُ رمزٌ ولا قاعدةٌ: قرارُ إنسانٍ بأنَّ هذا الفقدَ
 * بعينِهِ متروكٌ بقصدٍ. فـ«مَن» يُثبَتُ من الرمزِ، و«لماذا» تُسأَلُ من المُقِرِّ.
 *
 * ## ومفتاحٌ زائدٌ يُرَدُّ ولا يُتجاهَلُ
 *
 * منادٍ يبعثُ `{"reason":"…","acknowledged_by":"فريقُ العملياتِ"}` **يظنُّ أنَّهُ
 * سمّى المُقِرَّ**؛ وقبولُ الطلبِ معَ تجاهُلِ الحقلِ يجعلُ الصفَّ يحمِلُ اسماً
 * آخرَ غيرَ الذي أرسلَهُ وهوَ لا يدري — سابقةُ `assertNoAcknowledgementBody` حرفاً.
 *
 * ## والحدّانِ في الرسالةِ لا في `details` وحدَها
 *
 * `http/errors.ts` **لا يَنشُرُ `details`**؛ فرقمٌ يُوضَعُ هناكَ وحدَهُ دعوى
 * خضراءُ على حقلٍ لا يَصِلُ السلكَ. ومُشغِّلٌ رُدَّ سببُهُ يحتاجُ أن يعلمَ
 * الحدَّ لا أن يُخمِّنَهُ.
 */
function parseAcknowledgementReasonBody(body: unknown, traceId: string): string {
  if (typeof body !== "object" || body === null || Array.isArray(body)) {
    throw new DeliveryError(
      "DELIVERY_VALIDATION_FAILED",
      "جسمٌ كائنٌ فيهِ `reason` وحدَهُ — ولا إقرارَ بلا سببٍ (ADR-026 §4.27)",
      { traceId, details: { field: "body" } },
    );
  }

  const keys = Object.keys(body as Record<string, unknown>);
  const extra = keys.filter((key) => key !== "reason");
  if (extra.length > 0) {
    throw new DeliveryError(
      "DELIVERY_VALIDATION_FAILED",
      `مفاتيحُ لا تُقبَلُ في جسمِ الإقرارِ (${extra.join(" · ")}) — المُقِرُّ من الهويّةِ المُثبَتةِ لا من الجسمِ`,
      { traceId, details: { field: "body", actual: extra.join(",") } },
    );
  }

  const normalized = normalizeRelayAcknowledgementReason((body as Record<string, unknown>)["reason"]);
  if (normalized.reason === "rejected") {
    throw new DeliveryError(
      "DELIVERY_VALIDATION_FAILED",
      `\`reason\` نصٌّ بينَ ${RELAY_ACKNOWLEDGEMENT_REASON_MIN_LENGTH} و${RELAY_ACKNOWLEDGEMENT_REASON_MAX_LENGTH} حرفاً بعدَ التقليمِ (${normalized.because})`,
      { traceId, details: { field: "reason", actual: normalized.because } },
    );
  }
  return normalized.value;
}

export function buildDeliveryHttpApp(deps: DeliveryHttpDeps): DeliveryHttpApp {
  const app = Fastify({
    // request.id becomes `trace_id` in every error body and every event.
    genReqId: () => crypto.randomUUID(),
  });

  // RISK-0013 (CLM-0417): one canonical serializer for every reply, so an idempotent
  // replay (read back from JSONB) is byte-identical to the first answer.
  app.setReplySerializer((payload) => canonicalJson(payload));

  const newUuid = deps.newUuid ?? (() => crypto.randomUUID());
  const now = deps.now ?? (() => new Date().toISOString());

  app.setErrorHandler((error, request, reply) => {
    return sendDeliveryError(reply, error, String(request.id));
  });

  /*
   * ── تصنيفُ المساراتِ لهويّةِ الخدمةِ (`M1-04` الموجةُ السادسةُ) ──────────
   *
   * مسارَا الرصدِ وحدَهما مفتوحانِ، **وكلاهما بقرارٍ مكتوبٍ لا بإغفالٍ**:
   *
   *   - `GET /delivery/health` — لا يقرأُ ولا يكتبُ بياناتٍ مجاليّةً، و«الإنفاذُ
   *     لا يُعمي المراقبةَ»: حياةٌ مربوطةٌ برمزٍ تعني أنَّ انتهاءَ سرٍّ يُقرأُ
   *     موتَ عمليّةٍ فتُعادُ تشغيلاً وهيَ سليمةٌ.
   *   - `GET /delivery/ready` — **وهذا قرارٌ يُعلَنُ لأنَّهُ ليسَ نسخاً عن
   *     الموجاتِ السابقةِ**: حدُّ التوزيعِ لم يكنْ لهُ مسارُ جاهزيّةٍ أصلاً،
   *     فلا سابقةَ تُنسَخُ. ومُنادي الجاهزيّةِ ليسَ خدمةً بل **مُنسِّقُ النشرِ**
   *     (kubelet وموازِنُ حِملٍ)، وهوَ لا يملكُ رمزَ خدمةٍ ولا يجوزُ أن يملكَهُ:
   *     إعطاءُ المُنسِّقِ سرَّ توقيعٍ ليقرأَ جاهزيّةً مُقايضةٌ أسوأُ من الانفتاحِ.
   *     وإغلاقُهُ **يوقِفُ النشرَ** لا المهاجمَ: نسخةٌ جاهزيّتُها 401 لا تدخلُ
   *     الدورةَ أبداً. وما يُسرَّبُ محصورٌ مقيساً: أسماءُ تبعيّاتٍ وحالاتُها
   *     و`not_claimed` — **لا مُعرِّفَ طلبٍ ولا متجرٍ ولا مبلغَ** (`http/readiness.ts`).
   *
   * وكلُّ ما بعدَهُما مُغلَقٌ بصلاحيّةٍ. **ومسارٌ يُسجَّلُ بلا تصنيفٍ يُسقِطُ
   * الإقلاعَ** — وقد جُرِّبَ هذا فعلاً: المسارُ الثاني عشرَ (إقرارُ الرايةِ ·
   * المراجعةُ 18/N) لم يمرَّ بلا صلاحيّةٍ مُصنَّفةٍ، فالحاجزُ ليسَ وعداً.
   */
  const OPEN: DeliveryRouteConfig = { serviceIdentity: "open" };
  const scoped = (...scopes: readonly string[]): DeliveryRouteConfig => ({
    serviceIdentity: { scopes },
  });

  /** ADR-060 P2 (CLM-0474): route with `beneficiary: "asserted"` — the end-user identity is verified by the middleware, and the handler compares resource ownership. */
  const asserted = (...scopes: readonly string[]): DeliveryRouteConfig => ({
    serviceIdentity: { scopes, beneficiary: "asserted", actors: ["customer"] },
  });

  /** ADR-060 P2 (CLM-0475): asserted route with custom actors (e.g. `store_staff`, `driver`). */
  const assertedActors = (actors: readonly ("customer" | "driver" | "store_staff")[], ...scopes: readonly string[]): DeliveryRouteConfig => ({
    serviceIdentity: { scopes, beneficiary: "asserted", actors },
  });

  /*
   * مسارٌ `asserted` يقبلُ **مُمرِّراً معلَناً** واحداً بالاسمِ، لا أكثر.
   *
   * لماذا لزمَ؟ لأنّ `via` في التأكيدِ هي الخدمةُ التي صكَّتْهُ من `identity` — وهي
   * حدٌّ من `customer-bot` أو `driver-bot` أو `partner-bot` حصراً
   * (`ASSERTION_ACTOR_BY_CALLER`). فحينَ يقرأُ `marketplace` طلبَ متجرٍ **باسمِ
   * المُقيِّم** للتحقّقِ من شراءٍ مكتمل، يصلُ التأكيدُ كما صكَّهُ الحدُّ و`via` فيه
   * `customer-bot`، بينما المُنادي هوَ `marketplace`؛ فمقارنةُ `callerService` بـ`via`
   * وحدَها ترفضُ بـ`via_not_allowed` (403). والمُمرِّرُ المعلَنُ هوَ الفرقُ بين
   * «خدمةٌ تُقدِّمُ تأكيدَ غيرِها» و«خدمةٌ تُنشئُ هويةً»: التأكيدُ يبقى مُوقَّعاً
   * ومُتحقَّقاً منه هنا، والمُمرِّرُ لا يصنعُهُ ولا يُعدِّلُهُ.
   *
   * ولماذا بالاسمِ لا قائمةً عامّةً؟ لأنّ كلَّ مُمرِّرٍ يوسّعُ من يستطيعُ تقديمَ
   * تأكيدِ الحدِّ على هذا المسار؛ فالتوسيعُ يُكتَبُ صراحةً في موضعِ المسارِ ويُقرأُ
   * في المراجعة، ولا يُورَّثُ لمسارٍ آخر. (السابقةُ: `matching` يعلنُ `drivers`
   * لمُمرِّرِ السائقِ.)
   */
  const assertedForwardedBy = (
    forwarders: readonly string[],
    ...scopes: readonly string[]
  ): DeliveryRouteConfig => ({
    serviceIdentity: { scopes, beneficiary: "asserted", actors: ["customer"], forwarders },
  });

  // قبلَ أوّلِ مسارٍ: حاجزُ التصنيفِ يرى ما يُسجَّلُ بعدَهُ لا ما قبلَهُ.
  registerServiceIdentity(app, {
    ...deps.serviceIdentity,
    ...(deps.userAssertion === undefined
      ? {}
      : { userAssertion: deps.userAssertion }),
  });

  /*
   * جسمٌ فارغٌ مع `content-type: application/json` = **«لا جسمَ»**، لا خطأٌ.
   *
   * ومن أينَ جاءتِ الحاجةُ؟ `POST …/confirmation` (المراجعةُ 9/N) لا جسمَ لهُ
   * في العقدِ: القرارُ كلُّهُ في المسارِ والحالةِ المحفوظةِ. وكلُّ عميلٍ عامٍّ
   * (`curl -X POST -H 'content-type: application/json'`، ومعهُ أكثرُ مكتباتِ
   * HTTP إذا لم يُحذَفِ الرأسُ صراحةً) يبعثُ الرأسَ ولا يبعثُ بايتاً؛
   * ومُحلِّلُ Fastify الافتراضيُّ يُسقِطُ ذلكَ بـ`FST_ERR_CTP_EMPTY_JSON_BODY`. وأوّلُ
   * من كشفَ أنَّ المسارَ غيرُ قابلٍ للنِّداءِ على السلكِ بوّابةُ الخروجِ: اختباراتُ
   * الوحدةِ تستعملُ `app.inject` بلا رأسٍ، فلم ترَ ما يراهُ المُتكامِلُ.
   *
   * ولمَ لا يُتركُ للمُتكامِلِ أن يبعثَ `{}`؟ لأنَّ العقدَ لا يطلبُ جسماً، وشرطٌ غيرُ
   * مكتوبٍ في الورقةِ يُكتَشَفُ في الإنتاجِ وحدهُ. ومساراتُ الكتابةِ التي **تطلبُ**
   * جسماً لا تتسامحُ بهذا: مُحلِّلاتُها ترفضُ الغائبَ بـ400
   * `DELIVERY_VALIDATION_FAILED` من عقدِنا لا من رسالةِ إطارٍ.
   */
  app.addContentTypeParser(
    "application/json",
    { parseAs: "string" },
    (request, payload, done) => {
      const raw = typeof payload === "string" ? payload.trim() : "";
      if (raw === "") {
        done(null, undefined);
        return;
      }
      try {
        done(null, JSON.parse(raw) as unknown);
      } catch {
        // وJSON معطوبٌ خطأُ مُنادٍ أيضاً — ورسالةُ المُحلِّلِ لا تُسَرَّبُ: قد تحملُ
        // مقطعاً من الجسمِ، والجسمُ قد يحملُ مرجعَ دفعٍ (§2.6).
        done(
          new DeliveryError("DELIVERY_VALIDATION_FAILED", "جسمُ الطلبِ ليسَ JSON صالحاً", {
            traceId: String(request.id),
            details: { field: "body" },
          }),
        );
      }
    },
  );

  app.post("/store-orders", { config: asserted(DELIVERY_SCOPES.storeOrderWrite) }, async (request, reply) => {
    const traceId = String(request.id);
    // ADR-060 P2 (CLM-0474): D1 — `customer_ref` in body must match `endUser.publicId`.
    const endUser = request.endUser;
    if (endUser !== undefined) {
      const input = parsePlaceStoreOrderBody(request.body);
      if (endUserOwnershipDenied(request, input.customer_ref === endUser.publicId, "customer_ref")) {
        throw new DeliveryError("DELIVERY_ORDER_NOT_FOUND", "لا طلبَ بهذا المرجعِ", {
          traceId,
          details: { field: "customer_ref" },
        });
      }
    }
    if (deps.catalogPort === undefined) {
      throw new DeliveryError(
        "DELIVERY_MARKETPLACE_UNAVAILABLE",
        "لا منفذَ كتالوجٍ مُركَّبٌ — لقطةُ السعرِ لا تُخترعُ (ADR-026 §2.3 · §4.9-2)",
        { traceId },
      );
    }
    if (deps.reservationPort === undefined || deps.reservationStore === undefined) {
      throw new DeliveryError(
        "DELIVERY_MARKETPLACE_UNAVAILABLE",
        "لا منفذَ حجزِ مخزونٍ مُركَّبٌ — الحجزُ لا يُتخطّى (ADR-026 §2.3 · المراجعةُ 10/N)",
        { traceId },
      );
    }
    const input = parsePlaceStoreOrderBody(request.body);
    // The fingerprint hashes the PARSED input, not the raw body: two byte-wise
    // different bodies that mean the same request (key order, whitespace) are
    // the same request, and an honest retry must not be refused as a reuse.
    const idempotency: IdempotencyIntent = {
      key: assertIdempotencyKey(request.headers["idempotency-key"]),
      route: "POST /store-orders",
      fingerprint: deriveRequestFingerprint("POST /store-orders", null, input),
      responseStatus: 201,
      buildResponseBody: (written) => toStoreOrderResponse(written),
    };
    const result = await placeStoreOrder(
      { catalogPort: deps.catalogPort, readPort: deps.readPort, writePort: deps.writePort, reservationPort: deps.reservationPort, reservationStore: deps.reservationStore, newUuid, now },
      input,
      traceId,
      idempotency,
    );
    if (result.kind === "replayed") return sendReplay(reply, result.status, result.body);
    return reply.status(201).send(toStoreOrderResponse(result.order));
  });

  /*
   * القراءةُ باسمِ المُقيِّم: `marketplace` مُمرِّرٌ معلَنٌ على هذا المسارِ وحدَهُ
   * (CLM-0823) — يقرأُ الطلبَ للتحقّقِ من شراءٍ مكتملٍ قبلَ قبولِ تقييمٍ، والتأكيدُ
   * الذي يُقدِّمُهُ صكَّهُ الحدُّ (`via = customer-bot`) فلا يوافقُ اسمَ الخدمةِ
   * المُنادية. وملكيّةُ الطلبِ تبقى مفروضةً أدناه: `customerRef` يُقارَنُ
   * بـ`endUser.publicId`، فالمُمرِّرُ لا يقرأُ طلبَ غيرِ صاحبِ التأكيد.
   */
  app.get("/store-orders/:orderPublicId", { config: assertedForwardedBy(["marketplace"], DELIVERY_SCOPES.storeOrderRead) }, async (request, reply) => {
    const publicId = parseOrderPublicIdParam(request.params);
    const order = await deps.readPort.getOrderByPublicId(publicId);
    if (order === null) {
      throw new DeliveryError("DELIVERY_ORDER_NOT_FOUND", "لا طلبَ بهذا المرجعِ", {
        traceId: String(request.id),
        details: { field: "orderPublicId", actual: publicId },
      });
    }
    // ADR-060 P2 (CLM-0475): D2 — only the order's customer may read.
    const endUser = request.endUser;
    if (endUser !== undefined) {
      if (endUserOwnershipDenied(request, order.customerRef === endUser.publicId, "customerRef")) {
        throw new DeliveryError("DELIVERY_ORDER_NOT_FOUND", "لا طلبَ بهذا المرجعِ", {
          traceId: String(request.id),
          details: { field: "orderPublicId", actual: publicId },
        });
      }
    }
    return reply.status(200).send(toStoreOrderResponse(order));
  });

  app.post("/store-orders/:orderPublicId/cancellation", { config: asserted(DELIVERY_SCOPES.storeOrderCancel) }, async (request, reply) => {
    const traceId = String(request.id);
    const publicId = parseOrderPublicIdParam(request.params);
    // ADR-060 P2 (CLM-0474): D3 — only the order's customer may cancel.
    const endUser = request.endUser;
    if (endUser !== undefined) {
      const order = await deps.readPort.getOrderByPublicId(publicId);
      if (order === null) {
        throw new DeliveryError("DELIVERY_ORDER_NOT_FOUND", "لا طلبَ بهذا المرجعِ", {
          traceId,
          details: { field: "orderPublicId", actual: publicId },
        });
      }
      if (endUserOwnershipDenied(request, order.customerRef === endUser.publicId, "customerRef")) {
        throw new DeliveryError("DELIVERY_ORDER_NOT_FOUND", "لا طلبَ بهذا المرجعِ", {
          traceId,
          details: { field: "orderPublicId", actual: publicId },
        });
      }
    }
    const reasonCode = parseCancelBody(request.body);
    const route = "POST /store-orders/{orderPublicId}/cancellation" as const;
    const idempotency: IdempotencyIntent = {
      key: assertIdempotencyKey(request.headers["idempotency-key"]),
      route,
      // The order's public id is part of the fingerprint: the same key on a
      // DIFFERENT order with the same body must be a reuse, not a replay.
      fingerprint: deriveRequestFingerprint(route, publicId, { reason_code: reasonCode }),
      responseStatus: 200,
      buildResponseBody: (written) => toStoreOrderResponse(written),
    };
    const result = await cancelStoreOrder(
      { readPort: deps.readPort, writePort: deps.writePort, reservationPort: deps.reservationPort, reservationStore: deps.reservationStore, newUuid, now },
      publicId,
      reasonCode,
      traceId,
      idempotency,
    );
    if (result.kind === "replayed") return sendReplay(reply, result.status, result.body);
    return reply.status(200).send(toStoreOrderResponse(result.order));
  });

  /**
   * مرآةُ الدفعِ: `PUT` لا `POST` — الطلبُ يُعلنُ حالةَ الدفعِ كما هيَ عندَ المُزوِّدِ،
   * وإعلانُ نفسِ الحالةِ مرّتَينِ لا يُنشئُ شيئاً ثانياً. و`POST` كانَ سيوحي بأنَّ كلَّ
   * نداءٍ يُنشئُ حركةَ دفعٍ جديدةً — ولا حركةَ دفعٍ تُنشَأُ هنا أصلاً (§2.2).
   */
  app.put("/store-orders/:orderPublicId/payment-mirror", { config: scoped(DELIVERY_SCOPES.paymentMirrorWrite) }, async (request, reply) => {
    const traceId = String(request.id);
    const publicId = parseOrderPublicIdParam(request.params);
    const body = parsePaymentMirrorBody(request.body);
    const route = "PUT /store-orders/{orderPublicId}/payment-mirror" as const;
    const idempotency: IdempotencyIntent = {
      key: assertIdempotencyKey(request.headers["idempotency-key"]),
      route,
      // البصمةُ تشملُ `payment_ref` أيضاً: نفسُ المفتاحِ بمرجعٍ آخرَ إعادةُ استعمالٍ
      // (409) لا إعادةُ محاولةٍ — ومُزوِّدانِ مختلفانِ لطلبٍ واحدٍ خطأُ تركيبٍ.
      //
      // والحقلُ الغائبُ **يُحذَفُ** من المُبصَّمِ ولا يُمرَّرُ `undefined`: البصمةُ
      // ترفضُ `undefined` صراحةً (§4.10 · `canonicalJson`)، ولأنَّ «غائبٌ» و`null`
      // معنيانِ مختلفانِ هنا فحذفُهُ هو ما يجعلُ البصمتَينِ مختلفتَينِ فعلاً.
      fingerprint: deriveRequestFingerprint(route, publicId, {
        payment_state: body.paymentState,
        reason_code: body.reasonCode,
        ...("paymentRef" in body ? { payment_ref: body.paymentRef } : {}),
      }),
      responseStatus: 200,
      buildResponseBody: (written) => toStoreOrderResponse(written),
    };
    const result = await mirrorPayment(
      { readPort: deps.readPort, writePort: deps.writePort, newUuid, now },
      publicId,
      {
        paymentState: body.paymentState,
        reasonCode: body.reasonCode,
        ...("paymentRef" in body ? { paymentRef: body.paymentRef } : {}),
      },
      traceId,
      idempotency,
    );
    if (result.kind === "replayed") return sendReplay(reply, result.status, result.body);
    // `applied` و`unchanged` يُجابانِ سواءً: الحدُّ الشبكيُّ لا يملكُ ما يقولُهُ
    // للمُزوِّدِ عن الفرقِ، والطلبُ في الحالتَينِ حيثُ أعلنَ المُزوِّدُ أنَّهُ يكونُ.
    return reply.status(200).send(toStoreOrderResponse(result.order));
  });

  /**
   * التأكيدُ: البوّابةُ المركَّبةُ (`placed` + مرآةُ دفعٍ `authorized`) — و409 هوَ
   * جوابُ «الطريقُ غيرُ مسموحٍ» و«الدفعُ غيرُ مُخوَّلٍ» معاً، بشفرتَي خطأٍ متمايزتَينِ
   * كي يعرفَ العميلُ أيَّ الشرطَينِ اختلَّ.
   */
  app.post("/store-orders/:orderPublicId/confirmation", { config: scoped(DELIVERY_SCOPES.storeOrderConfirm) }, async (request, reply) => {
    const traceId = String(request.id);
    const publicId = parseOrderPublicIdParam(request.params);
    const route = "POST /store-orders/{orderPublicId}/confirmation" as const;
    const idempotency: IdempotencyIntent = {
      key: assertIdempotencyKey(request.headers["idempotency-key"]),
      route,
      // لا جسمَ للتأكيدِ، فالبصمةُ هيَ المسارُ والطلبُ وحدَهما — وكائنٌ فارغٌ صريحٌ
      // أصدقُ من إسقاطِ الوسيطِ: البصمةُ تبقى محسوبةً على نفسِ الشكلِ.
      fingerprint: deriveRequestFingerprint(route, publicId, {}),
      responseStatus: 200,
      buildResponseBody: (written) => toStoreOrderResponse(written),
    };
    const result = await confirmStoreOrder(
      {
        readPort: deps.readPort,
        writePort: deps.writePort,
        newUuid,
        now,
        ...(deps.coreFulfillment === undefined ? {} : { coreFulfillment: deps.coreFulfillment }),
      },
      publicId,
      traceId,
      idempotency,
    );
    if (result.kind === "replayed") return sendReplay(reply, result.status, result.body);
    return reply.status(200).send(toStoreOrderResponse(result.order));
  });

  // ── Fulfillment transition (review 11/N, ADR-026 §4.13) ────────────
  // One route for the remaining fulfillment edges:
  // confirmed → picking → picked → ready_for_delivery → handed_to_courier → delivered
  // `delivered` requires proof of delivery (§2.4) and triggers inventory
  // `reserved → consumed` in the same transaction (no marketplace call).
  app.post("/store-orders/:orderPublicId/fulfillment-transition", { config: scoped(DELIVERY_SCOPES.fulfillmentTransition) }, async (request, reply) => {
    const traceId = String(request.id);
    const publicId = parseOrderPublicIdParam(request.params);
    const parsed = parseFulfillmentTransitionBody(request.body);
    const route = "POST /store-orders/{orderPublicId}/fulfillment-transition" as const;

    // Build proof if both fields are present
    let proof: { proofType: "otp" | "photo" | "signature" | "pin_code"; proofRef: string } | null = null;
    if (parsed.proofType !== undefined && parsed.proofRef !== undefined) {
      const validProofTypes = ["otp", "photo", "signature", "pin_code"];
      if (!validProofTypes.includes(parsed.proofType)) {
        throw new DeliveryError(
          "DELIVERY_VALIDATION_FAILED",
          "نوعُ الإثباتِ ليس من الكتالوجِ المغلقِ",
          { details: { field: "proof_type", actual: parsed.proofType } },
        );
      }
      proof = {
        proofType: parsed.proofType as "otp" | "photo" | "signature" | "pin_code",
        proofRef: parsed.proofRef,
      };
    }

    const idempotency: IdempotencyIntent = {
      key: assertIdempotencyKey(request.headers["idempotency-key"]),
      route,
      fingerprint: deriveRequestFingerprint(route, publicId, parsed),
      responseStatus: 200,
      buildResponseBody: (written) => toStoreOrderResponse(written),
    };

    const result = await fulfillmentTransition(
      {
        readPort: deps.readPort,
        writePort: deps.writePort,
        reservationStore: deps.reservationStore,
        newUuid,
        now,
      },
      publicId,
      parsed.toState,
      proof,
      traceId,
      idempotency,
    );
    if (result.kind === "replayed") return sendReplay(reply, result.status, result.body);
    return reply.status(200).send(toStoreOrderResponse(result.order));
  });

  app.get("/store-orders/:orderPublicId/delivery-task", { config: assertedActors(["customer", "driver"], DELIVERY_SCOPES.deliveryTaskRead) }, async (request, reply) => {
    const publicId = parseOrderPublicIdParam(request.params);
    const task = await deps.readPort.getTaskByOrderPublicId(publicId);
    if (task === null) {
      // One code for "no order" and "no task" would hide which is missing;
      // the catalog publishes both, so the route distinguishes them.
      const order = await deps.readPort.getOrderByPublicId(publicId);
      throw new DeliveryError(
        order === null ? "DELIVERY_ORDER_NOT_FOUND" : "DELIVERY_TASK_NOT_FOUND",
        order === null ? "لا طلبَ بهذا المرجعِ" : "لا مهمّةَ توصيلٍ لهذا الطلبِ",
        { traceId: String(request.id), details: { field: "orderPublicId", actual: publicId } },
      );
    }
    // ADR-060 P2 (CLM-0475): D6 — actor-aware ownership: customer → order.customerRef, driver → task.courierRef.
    const endUser = request.endUser;
    if (endUser !== undefined) {
      const order = await deps.readPort.getOrderByPublicId(publicId);
      const owned = endUser.actorType === "driver"
        ? task.courierRef === endUser.publicId
        : order !== null && order.customerRef === endUser.publicId;
      if (endUserOwnershipDenied(request, owned, endUser.actorType === "driver" ? "courierRef" : "customerRef")) {
        throw new DeliveryError("DELIVERY_TASK_NOT_FOUND", "لا مهمّةَ توصيلٍ لهذا الطلبِ", {
          traceId: String(request.id), details: { field: "orderPublicId", actual: publicId },
        });
      }
    }
    return reply.status(200).send(toDeliveryTaskResponse(task));
  });

  // Liveness: no dependency, no DB. Never fails while the process runs.
  app.get("/delivery/health", { config: OPEN }, async () => {
    return { status: "ok" as const };
  });

  // Platform liveness alias (CLM-0401 · M6-18B): every other deployed unit
  // answers the orchestrator's probe on bare `/health`; delivery alone did
  // not, so the unmatched path fell into the identity hook and answered 401
  // on the former hosting platform. Same dependency-free body as `/delivery/health` — no data,
  // no store, no order — so opening it widens nothing that was closed.
  app.get("/health", { config: OPEN }, async () => {
    return { status: "ok" as const };
  });

  // Readiness: a real probe. 503 carries the readiness body, not an error body
  // (contracts/api.openapi.yml · errors.md rule 6).
  app.get("/delivery/ready", { config: OPEN }, async (_request, reply) => {
    const checks =
      deps.readinessPort === undefined
        ? // No probe wired → nothing was measured → nothing is claimed. A
          // "ready" answer here would be the RISK-0030 lie in a new place.
          ([{ name: "database", ok: false, detail: "probe_not_wired" }] as const)
        : await deps.readinessPort.probe();
    /*
     * الرصدُ لا يُسقِطُ المسارَ: منفذُ الرصدِ يتعهّدُ ألّا يرمي، ولو خُرِقَ
     * التعهُّدُ لَأجابَ مُعالجُ الأخطاءِ `ErrorResponse` على مسارٍ عقدُهُ
     * `ReadinessResponse` في 200 و503 معاً (errors.md قاعدةُ 6). فالحرسُ هنا
     * ليسَ تزيّداً بل حفظُ عقدِ المسارِ من عيبٍ في محوّلٍ.
     */
    let observation: DependencyObservation | undefined;
    if (deps.marketplaceObservationPort !== undefined) {
      try {
        observation = await deps.marketplaceObservationPort.observe();
      } catch {
        observation = undefined;
      }
    }
    const body = buildReadinessResponse(
      checks,
      deps.catalogPort !== undefined,
      observation,
    );
    return reply.status(body.status === "ready" ? 200 : 503).send(body);
  });

  /*
   * صيانةُ حياةِ مفاتيحِ التماثُلِ (المراجعةُ 13/N · ADR-026 §4.15).
   *
   * ولمَ مسارٌ لا `setInterval` في الخدمةِ؟ لأنَّ المنظومةَ قرَّرَت ذلكَ قبلَ هذهِ
   * المراجعةِ ولها فيهِ حُجّةٌ: خدماتُ السمعةِ والاشتراكاتِ تحرسُ بـ`purity.test.ts`
   * أن لا مُجدوِلَ داخلَ خدمةٍ، وتعرضُ العملَ الدوريَّ مساراً يُنادى
   * (`POST /reputation/tick`). ومُجدوِلٌ في العمليّةِ يعني: عملاً يتضاعفُ بعددِ
   * النُّسَخِ، ولا سبيلَ لإيقافِهِ في حادثةٍ إلّا بإعادةِ نشرٍ، ولا قياسَ لهُ إلّا
   * في السجلِّ. والمسارُ يُنادى من جدولٍ خارجيٍّ فيبقى القرارُ «متى» عندَ التشغيلِ.
   *
   * والردُّ يحملُ الأرقامَ المقيسةَ لا «تمَّ»: عددُ الدفعاتِ والمحذوفُ والباقي
   * وسببُ التوقُّفِ — فمراقبٌ يقرأُ `remaining` المتزايدَ يعرفُ أنَّ الجَولةَ أصغرُ
   * من التراكُمِ قبلَ أن يمتلئَ قرصٌ.
   */
  app.post("/delivery/idempotency-keys/sweep", { config: scoped(DELIVERY_SCOPES.idempotencySweep) }, async (request, reply) => {
    const traceId = String(request.id);
    if (deps.idempotencySweepPort === undefined) {
      throw new DeliveryError(
        "DELIVERY_INTERNAL_ERROR",
        "لا مُكنسةَ مفاتيحَ مُركَّبةٌ — لا يُدَّعى مسحٌ لم يقعْ (ADR-026 §4.15)",
        { traceId },
      );
    }
    const options = parseSweepOptions(request.body, traceId);
    const result = await sweepExpiredIdempotencyKeys({
      sweepPort: deps.idempotencySweepPort,
      ...options,
    });
    return reply.status(200).send({
      batches: result.batches,
      deleted: result.deleted,
      remaining: result.remaining,
      stopped_because: result.stoppedBecause,
    });
  });

  /*
   * قراءةُ راياتِ تضاربِ المخزونِ (المراجعةُ 16/N · ADR-026 §4.18 · رفعُ دَينِ §4.8).
   *
   * مسارُ **قراءةٍ تشغيليَّةٍ** لا مسارُ عميلٍ — ولذلكَ ليسَ في
   * `contracts/api.openapi.yml` بل في `docs/04-api/DELIVERY_HTTP.md` وحدهِ، على سابقةِ
   * `POST /delivery/idempotency-keys/sweep` (المراجعةُ 13/N): العقدُ المنشورُ وعدٌ
   * لعميلٍ خارجيٍّ، ومسارُ صيانةٍ يُناديهِ مُشغِّلٌ ليسَ وعداً لأحدٍ.
   *
   * **ولا هويّةَ خدمةٍ عليهِ** — وهذا نقصٌ مُعلَنٌ لا اختيارٌ مُريحٌ: هذهِ الخدمةُ
   * تُوقِّعُ طلباتِها الصادرةَ (`createServiceRequestSigner` في `server.ts`) ولا
   * تتحقّقُ من واردٍ أبداً — فلا موضعَ أُعلِّقُ عليهِ تحقّقاً، وإضافةُ طبقةِ
   * تحقّقٍ واردٍ للمرّةِ الأولى في مراجعةٍ موضوعُها كشفُ تضاربٍ توسيعُ نطاقٍ
   * يمسُّ المساراتِ التسعةَ كلَّها. والدَّينُ مكتوبٌ في §4.18 لا مسكوتٌ عنهُ.
   *
   * والردُّ يحملُ `changes_order_state: false` على كلِّ صفٍّ: من يقرأُ رايةً في
   * حادثةٍ لا يقرأُ ADR — سابقةُ `gates_readiness: false` (§4.17-2).
   */
  app.get("/delivery/inventory-conflicts", { config: scoped(DELIVERY_SCOPES.inventoryConflictsRead) }, async (request, reply) => {
    const traceId = String(request.id);
    if (deps.inventoryConflictReadPort === undefined) {
      throw new DeliveryError(
        "DELIVERY_INTERNAL_ERROR",
        "لا منفذَ قراءةِ راياتٍ مُركَّبٌ — لا يُدَّعى خلوٌّ لم يُقسَ (ADR-026 §4.18)",
        { traceId },
      );
    }
    const { unacknowledgedOnly, limit } = parseInventoryConflictsQuery(request.query, traceId);
    const rows = await deps.inventoryConflictReadPort.listInventoryConflicts({
      unacknowledgedOnly,
      limit,
    });
    return reply.status(200).send({
      // المُعامِلاتُ المطبّقةُ تُردَّدُ: قارئٌ يرى عشرةً ولا يدري أَسقفٌ أم كلٌّ
      // يقرأُ خطأً. ولا «total»: عدٌّ كاملٌ طلبٌ ثانٍ لا يطلبُهُ أحدٌ بعدُ.
      applied_filter: { unacknowledged_only: unacknowledgedOnly, limit },
      count: rows.length,
      conflicts: rows.map(toInventoryConflictWire),
    });
  });

  /*
   * ── إقرارُ رايةٍ (المراجعةُ 18/N · ADR-026 §4.20) ─────────────────────────
   *
   * `POST /delivery/inventory-conflicts/{adjustmentId}/acknowledgement`
   *
   * ## المسارُ الثانيَ عشرَ، ومسارُ تشغيلٍ ثالثٌ خارجَ العقدِ المنشورِ
   *
   * على سابقةِ مسارِ المُكنسةِ ومسارِ القراءةِ حرفاً (§4.16 · §4.18-9): ليسَ في
   * `api.openapi.yml` لأنَّهُ سطحُ مُشغِّلٍ لا سطحُ مستهلكٍ، وموضعُ توصيفِهِ
   * `docs/04-api/DELIVERY_HTTP.md`.
   *
   * ## ولا `Idempotency-Key` — والسببُ ليسَ تخفيفاً
   *
   * مساراتُ الكتابةِ الأربعةُ تطلبُهُ (§4.10) لأنَّ إعادةَ نداءٍ فيها **تُنشئُ
   * أثراً ثانياً**: طلبٌ ثانٍ، إلغاءٌ ثانٍ، انتقالٌ ثانٍ. وهذا المسارُ **مُتماثِلٌ
   * في طبيعتِهِ** لا بآلةٍ: العمليّةُ «اضبطْ `acknowledged_at` إن كانَ فارغاً»
   * والإعادةُ لا تُنتِجُ شيئاً ثانياً بل تُعيدُ نفسَ الصفِّ. ومفتاحٌ مطلوبٌ هنا
   * كانَ سيُضيفُ مخزنَ مفاتيحَ وصفوفاً تُمسَحُ لاحقاً بلا حمايةٍ جديدةٍ — وأسوأُ
   * من ذلكَ: كانَ سيُوهِمُ القارئَ أنَّ الحمايةَ **من المفتاحِ** لا من `WHERE
   * acknowledged_at IS NULL`، فأوّلُ من يُبسِّطُ المفتاحَ يفقدُ الحمايةَ كلَّها.
   *
   * ## والجوابُ 200 في الحالتَينِ، **مع تمييزٍ صريحٍ في الجسمِ**
   *
   * `outcome: "acknowledged" | "already_acknowledged"`. ولمَ لا 409 على الثانيةِ؟
   * لأنَّ الحالةَ المطلوبةَ **مُتحقِّقةٌ**: الرايةُ مُقَرَّةٌ، ورفضٌ يدفعُ المُنادي
   * إلى إعادةٍ لا تُفيدُ أو إلى ظنِّ عيبٍ. ولمَ لا 200 صامتاً؟ لأنَّ المُقِرَّ
   * **قد يكونُ غيري** — والجوابُ يحملُ `acknowledged_by` الفعليَّ، فيرى المُشغِّلُ
   * الثاني اسمَ الأوّلِ ولا يظنُّ الواقعةَ لهُ. التمييزُ في الجسمِ لا في الرمزِ
   * لأنَّهُ **معلومةٌ** لا فشلٌ.
   */
  app.post(
    "/delivery/inventory-conflicts/:adjustmentId/acknowledgement",
    { config: scoped(DELIVERY_SCOPES.inventoryConflictAcknowledge) },
    async (request, reply) => {
      const traceId = String(request.id);
      if (deps.inventoryConflictAcknowledgementPort === undefined) {
        throw new DeliveryError(
          "DELIVERY_INTERNAL_ERROR",
          "لا منفذَ إقرارٍ مُركَّبٌ — لا يُدَّعى إقرارٌ لم يُكتَبْ (ADR-026 §4.20)",
          { traceId },
        );
      }

      const adjustmentId = parseAdjustmentIdParam(request.params, traceId);
      assertNoAcknowledgementBody(request.body, traceId);

      /*
       * الهويّةُ المُثبَتةُ هيَ المصدرُ الوحيدُ للمُقِرِّ.
       *
       * وغيابُها على مسارٍ **مُغلَقٍ** مستحيلٌ بالبناءِ: الوسيطُ يملأُ
       * `serviceCaller` قبلَ كلِّ مُعالِجٍ مفروضٍ أو يردُّ 401/403 ولا يبلغُ
       * المُعالِجَ. فهذا الفرعُ حرسُ عيبٍ عندَنا — تصنيفُ المسارِ غُيِّرَ إلى
       * `open` سهواً — و500 هوَ جوابُهُ الصادقُ. **ولا يُكتَبُ إقرارٌ بلا اسمٍ
       * أبداً**: القاعدةُ ترفضُهُ بـ`ck_..._ack` والشيفرةُ ترفضُهُ قبلَها،
       * فالمنعُ في موضعَينِ لأنَّ «إقرارٌ بلا مُقِرٍّ» هوَ عينُ ما مَنعَ هذا
       * المسارَ سنةً كاملةً (§4.18).
       */
      const caller = request.serviceCaller;
      if (caller === undefined) {
        throw new DeliveryError(
          "DELIVERY_INTERNAL_ERROR",
          "لا هويّةَ مُثبَتةً على مسارٍ مُغلَقٍ — لا يُكتَبُ إقرارٌ بلا مُقِرٍّ",
          { traceId },
        );
      }

      const composed = composeConflictAcknowledger({
        serviceName: caller.serviceName,
        onBehalfOfPublicId: caller.onBehalfOfPublicId,
      });
      if (composed.acknowledger === "rejected") {
        // اسمٌ لا يُكتَبُ في العمودِ عيبُ تركيبٍ (اسمُ خدمةٍ فارغٌ أو أطولُ من
        // 128 حرفاً)، لا خطأُ منادٍ: هوَ لا يملكُ تغييرَ اسمِ رمزِهِ من الجسمِ.
        throw new DeliveryError(
          "DELIVERY_INTERNAL_ERROR",
          `تعذَّرَ تركيبُ اسمِ المُقِرِّ من الهويّةِ المُثبَتةِ (${composed.because})`,
          { traceId },
        );
      }

      const outcome = await deps.inventoryConflictAcknowledgementPort.acknowledgeInventoryConflict({
        adjustmentId,
        acknowledgedBy: composed.value,
        acknowledgedAt: now(),
      });

      if (outcome.acknowledgement === "unknown_conflict") {
        throw new DeliveryError(
          "DELIVERY_INVENTORY_CONFLICT_NOT_FOUND",
          "لا رايةَ تضاربٍ بهذا المُعرِّفِ",
          { traceId },
        );
      }

      return reply.status(200).send({
        outcome:
          outcome.acknowledgement === "recorded" ? "acknowledged" : "already_acknowledged",
        conflict: toInventoryConflictWire(outcome.row),
      });
    },
  );

  /*
   * ── مقياسُ الرسائلِ المسمومةِ (المراجعةُ 21/N · ADR-026 §4.23) ──────────
   *
   * `GET /delivery/relay/dead-letters`
   *
   * ## المسارُ الثالثَ عشرَ، ومسارُ تشغيلٍ رابعٌ خارجَ العقدِ المنشورِ
   *
   * على سابقةِ §4.15 · §4.18 · §4.20 حرفاً: ليسَ في `contracts/api.openapi.yml` بل في
   * `docs/04-api/DELIVERY_HTTP.md` وحدهِ — العقدُ المنشورُ وعدٌ لعميلٍ خارجيٍّ،
   * وعينُ مُشغِّلٍ على فقدٍ داخليٍّ ليسَت وعداً لأحدٍ.
   *
   * ## والحكمُ يُحسَبُ **هنا** ويُنشَرُ معَ العتبةِ التي أنتجَتْهُ
   *
   * الجوابُ يحمِلُ `alert.severity` و`alert.because` و`alert.thresholds` معاً.
   * ونشرُ العتبةِ ليسَ حشواً: مراقِبٌ يقرأُ `warning` ولا يعرِفُ عندَ أيِّ
   * عددٍ أُطلِقَ لا يستطيعُ أن يكتبَ حادِثةً مفهومةً؛ وكتابةُ العتبةِ في المراقِبِ
   * كانتْ ستجعلُها **مصدرَ حقيقةٍ مُكرَّراً** ينحرِفُ عن الثابِتِ بلا أن يُسقِطَ
   * اختباراً. فالمراقِبُ يُنبِّهُ على `severity` ولا يُعيدُ حسابَهُ.
   *
   * ## و200 دائماً وإن كانَ الحكمُ `critical`
   *
   * والسببُ حدٌّ معنويٌّ: القياسُ **نجحَ** — ورمزُ خطأٍ على قياسٍ ناجحٍ لأنَّ
   * مقيسَهُ سيّئٌ يجعلُ مُراقِباً يرى `HTTP 5xx` فيُعيدُ المحاولةَ ثمَّ يُنبِّهُ
   * «مسارُ الرصدِ معطوبٌ» والحقيقةُ «الفقدُ واقعٌ». والخطأُ يُحفَظُ لما لم
   * يُقَسْ وحدَهُ.
   *
   * ## ولا يمسُّ الجاهزيّةَ
   *
   * `gates_readiness: false` منشورٌ في الجوابِ لا مدفونٌ في ADR — سابقةُ §4.17-2
   * و§4.18: مَن يقرأُ تنبيهاً في حادثةٍ لا يقرأُ قراراً معماريًّا.
   */
  app.get(
    "/delivery/relay/dead-letters",
    { config: scoped(DELIVERY_SCOPES.relayDeadLettersRead) },
    async (request, reply) => {
      const traceId = String(request.id);
      if (deps.relayDeadLetterReadPort === undefined) {
        throw new DeliveryError(
          "DELIVERY_INTERNAL_ERROR",
          "لا منفذَ قياسِ مسمومٍ مُركَّبٌ — لا يُدَّعى خلوٌّ لم يُقَسْ (ADR-026 §4.23)",
          { traceId },
        );
      }

      const { eventTypeLimit } = parseRelayDeadLettersQuery(request.query, traceId);
      const metric = await deps.relayDeadLetterReadPort.readRelayDeadLetters({ eventTypeLimit });
      const verdict = classifyRelayDeadLetterSeverity(metric, new Date(now()));

      return reply.status(200).send({
        applied_filter: { event_type_limit: eventTypeLimit },
        measured_at: metric.measuredAt,
        total_poisoned: metric.totalPoisoned,
        /*
         * **والمقسومُ منشورٌ لا مطويٌ** (المراجعةُ 24/N · §4.27): `total_poisoned`
         * هوَ الواقعُ، و`total_unacknowledged_poisoned` هوَ ما يُحاكَمُ عليهِ.
         * ونشرُ الاثنينِ شرطٌ لا تزيُّدٌ: مُشغِّلٌ يرى `severity: ok`
         * و`total_poisoned: 40` ولا يرى المقسومَ يقرأُ المقياسَ معطوباً — أو
         * أسوأَ: يصدِّقُهُ وينسى أربعينَ صفًّا.
         */
        total_acknowledged_poisoned: metric.totalAcknowledgedPoisoned,
        total_unacknowledged_poisoned: metric.totalUnacknowledgedPoisoned,
        ledgers: metric.ledgers.map((ledger) => ({
          ledger: ledger.ledger,
          poisoned: ledger.poisoned,
          acknowledged_poisoned: ledger.acknowledgedPoisoned,
          unacknowledged_poisoned: ledger.unacknowledgedPoisoned,
          oldest_poisoned_at: ledger.oldestPoisonedAt,
          oldest_unacknowledged_poisoned_at: ledger.oldestUnacknowledgedPoisonedAt,
          newest_poisoned_at: ledger.newestPoisonedAt,
          by_event_type: ledger.byEventType.map((entry) => ({
            event_type: entry.eventType,
            poisoned: entry.poisoned,
          })),
        })),
        alert: {
          severity: verdict.severity,
          because: verdict.because,
          oldest_poisoned_age_seconds: verdict.oldestPoisonedAgeSeconds,
          /*
           * وعمرانِ لا واحدٌ: الأوّلُ يقولُ منذُ متى فُقِدَ حدثٌ في هذا
           * النظامِ، والثاني هوَ **مناطُ الحكمِ**. وإخفاءُ الأوّلِ بعدَ
           * الإقرارِ كانَ سيجعلُ الإقرارَ يُصغِّرُ رقماً منشوراً — وهوَ عينُ
           * محوِ الدليلِ الذي يمنعُهُ العقدُ.
           */
          oldest_unacknowledged_poisoned_age_seconds:
            verdict.oldestUnacknowledgedPoisonedAgeSeconds,
          thresholds: {
            warning_poisoned: RELAY_DEAD_LETTER_THRESHOLDS.warningPoisoned,
            critical_poisoned: RELAY_DEAD_LETTER_THRESHOLDS.criticalPoisoned,
            critical_age_seconds: RELAY_DEAD_LETTER_THRESHOLDS.criticalAgeSeconds,
          },
          gates_readiness: false,
        },
      });
    },
  );

  /*
   * ── إعادةُ صفٍّ مسمومٍ إلى الطابورِ (المراجعةُ 22/N · `M5-13R` · §4.24) ──
   *
   * `POST /delivery/relay/dead-letters/{ledger}/{eventId}/requeue`
   *
   * ## اليدُ التي كانت ناقصةً بعدَ العينِ
   *
   * §4.23 أعطى المُشغِّلَ مقياساً يقرأُ بهِ الفقدَ، ولم يُعطِهِ ما يُعيدُهُ بهِ.
   * وعينٌ بلا يدٍ تُنتِجُ تنبيهاً يرِنُّ على ما لا يُفعَلُ فيهِ شيءٌ — فيُصمَّتُ.
   *
   * ## ومسارُ تشغيلٍ خامسٌ خارجَ العقدِ المنشورِ
   *
   * على سابقةِ §4.15 · §4.18 · §4.20 · §4.23 حرفاً: موثَّقٌ في
   * `docs/04-api/DELIVERY_HTTP.md` لا في `contracts/api.openapi.yml` — إعادةُ
   * صفٍّ في دفترٍ داخليٍّ ليست وعداً لعميلٍ خارجيٍّ.
   *
   * ## و**202** لا 200
   *
   * لأنَّ النداءَ لا يُنجِزُ إعادةَ المعالجةِ بل **يقبلُها**: الصفُّ يُرفَعُ إلى
   * `pending`، وتُرجَعُ نقطةُ التقدُّمِ، ثمَّ يقرأُهُ المُرحِّلُ في دورةٍ
   * لاحقةٍ. و200 كانَ سيُقرأُ «عولِجَ» — ومُشغِّلٌ يقرأُ «عولِجَ» يُغلِقُ
   * الحادثةَ، وقد يكونُ الصفُّ سُمَّ ثانيةً بعدَ ثوانٍ لأنَّ سببَهُ ثابتٌ.
   * **والجوابُ يقولُ `requeued` لا `reprocessed`** — والفرقُ ليسَ لفظاً.
   *
   * ## ولا يمسُّ الجاهزيّةَ ولا يُنشَرُ لهُ تماثُليّةٌ بمفتاحٍ
   *
   * الإعادةُ **تماثُليّةٌ بطبيعتِها**: نداءٌ ثانٍ على الصفِّ نفسِهِ يجدُهُ
   * `pending` فيُرَدُّ 409 `NOT_POISONED` — لا يُضاعِفُ أثراً. فمفتاحُ تماثُليّةٍ
   * هنا كانَ سيكونُ آلةً بلا عملٍ.
   */
  app.post(
    "/delivery/relay/dead-letters/:ledger/:eventId/requeue",
    { config: scoped(DELIVERY_SCOPES.relayDeadLettersRequeue) },
    async (request, reply) => {
      const traceId = String(request.id);
      if (deps.relayRequeuePort === undefined) {
        throw new DeliveryError(
          "DELIVERY_INTERNAL_ERROR",
          "لا منفذَ إعادةٍ مُركَّبٌ — لا يُدَّعى أنَّ صفّاً أُعيدَ ولم يُعَدْ (ADR-026 §4.24)",
          { traceId },
        );
      }

      const { ledger, eventId } = parseRequeueParams(request.params, traceId);
      assertNoAcknowledgementBody(request.body, traceId);

      const decision = await deps.relayRequeuePort.requeuePoisonedEvent({ ledger, eventId });

      if (decision.outcome === "rejected") {
        if (decision.reason === "not_found") {
          throw new DeliveryError(
            "DELIVERY_RELAY_DEAD_LETTER_NOT_FOUND",
            "لا صفَّ بهذا المُعرِّفِ في هذا الدفترِ",
            { traceId, details: { field: "eventId", actual: eventId } },
          );
        }
        /*
         * 409 **والحالةُ المقروءةُ في نصِّ الرسالةِ لا في `details`.**
         *
         * وهذا ليسَ ذوقاً: عقدُ خطأِ التوصيلِ المنشورُ ثلاثةُ حقولٍ
         * (`error_code` · `message` · `trace_id`)، و`http/errors.ts` **لا
         * يَنشُرُ `details` أصلاً**. فوضعُها هناكَ كانَ يجعلُ الاختبارَ يمرُّ على
         * كائنٍ في الذاكرةِ **لا يصلُ السلكَ** — أي دعوى خضراءَ على حقلٍ لا
         * يراهُ أحدٌ. والمُشغِّلُ يحتاجُ الحالةَ فعلاً (`applied` ⇒ لا شيءَ
         * ليُعادَ · `pending` ⇒ زميلُهُ سبقَهُ)، فتُقالُ لهُ حيثُ يقرأُ.
         */
        throw new DeliveryError(
          "DELIVERY_RELAY_DEAD_LETTER_NOT_POISONED",
          `الصفُّ موجودٌ وحالتُهُ «${decision.observedStatus ?? "unknown"}» لا «poisoned» — لا يُعادُ`,
          { traceId },
        );
      }

      return reply.status(202).send({
        outcome: "requeued",
        ledger,
        event_id: eventId,
        previous_status: decision.previousStatus,
        new_status: RELAY_REQUEUE_TARGET_STATUS,
        /*
         * **كلفةُ الإعادةِ منشورةٌ لا مخفيّةٌ.** الدفترُ لا يحفظُ `occurred_at`،
         * فالإرجاعُ إلى الصفرِ ومسحٌ من أوّلِ الصندوقِ الصادرِ على دفعاتٍ حتّى
         * تعودَ النقطةُ. ومُشغِّلٌ لا يعلمُ ذلكَ يُصعِّدُ حادثةً لأنَّ الصفَّ لم
         * يُطبَّقْ في ثانيةٍ.
         */
        checkpoint_rewound: true,
        rewind_cost: "full_rescan_from_zero",
        gates_readiness: false,
      });
    },
  );

  /*
   * ── إقرارُ صفٍّ مسمومٍ (المراجعةُ 24/N · `M5-13` · §4.27) ───────────
   *
   * `POST /delivery/relay/dead-letters/{ledger}/{eventId}/acknowledge`
   *
   * ## البابُ الثالثُ: ما لا يُعادُ ولا يُنسى
   *
   * §4.23 عينٌ، و§4.24 يدٌ، وهذا **محضرُ حكمٍ**: صفٌّ سببُ سُمِّهِ قائمٌ
   * فإعادتُهُ تُسَمِّمُهُ ثانيةً، وتركُهُ يُبقي `warning` قائماً إلى الأبدِ حتّى
   * يُصمَّتَ التنبيهُ — وبعدَ التصميتِ لا يُرى المسمومُ **الجديدُ** أيضاً.
   *
   * ## و200 لا 202 ولا 204
   *
   * الفعلُ **تمَّ كاملاً** عندَ الجوابِ: الثلاثيُّ مكتوبٌ ومُرتَهَنٌ — ولا
   * دورةَ مُرحِّلٍ تنتظِرُهُ كما في §4.24، فـ202 كانَ سيكذِبُ بالتأجيلِ. و204
   * كانَ سيمنعُ المُشغِّلَ من رؤيةِ **الاسمِ المُركَّبِ الذي كُتِبَ عنهُ**، وهوَ
   * أولُ ما يُراجَعُ في تحقيقٍ.
   *
   * ## ومسارُ تشغيلٍ سادسٌ خارجَ العقدِ المنشورِ
   *
   * على سابقةِ §4.15 · §4.18 · §4.20 · §4.23 · §4.24 حرفاً: موثَّقٌ في
   * `docs/04-api/DELIVERY_HTTP.md` لا في `contracts/api.openapi.yml`.
   *
   * ## ونداءٌ ثانٍ لا يكتُبُ فوقَ الأوّلِ — 200 `already_acknowledged`
   *
   * سابقةُ §4.20 حرفاً، ولا 409: المُشغِّلُ لم يُخطِئْ، والحالةُ التي
   * أرادَها **قائمةٌ**. والجوابُ يحمِلُ إقرارَ الأوّلِ كما هوَ فيرى الثاني
   * اسمَ مَن سبقَهُ وسببَهُ ولا يظنُّ الواقعةَ لهُ.
   *
   * ## ولا يمسُّ الجاهزيّةَ ولا يُنقِصُ `total_poisoned`
   *
   * الصفُّ يبقى `poisoned` ومعدوداً؛ والمُستثنى من **الحكمِ** وحدَهُ
   * (`total_unacknowledged_poisoned`). و`gates_readiness: false` منشورٌ في جوابِ
   * المقياسِ لا مدفونٌ في ADR — سابقةُ §4.17-2.
   */
  app.post(
    "/delivery/relay/dead-letters/:ledger/:eventId/acknowledge",
    { config: scoped(DELIVERY_SCOPES.relayDeadLettersAcknowledge) },
    async (request, reply) => {
      const traceId = String(request.id);
      if (deps.relayDeadLetterAcknowledgementPort === undefined) {
        throw new DeliveryError(
          "DELIVERY_INTERNAL_ERROR",
          "لا منفذَ إقرارٍ مُركَّبٌ — لا يُدَّعى إقرارٌ لم يُكتَبْ (ADR-026 §4.27)",
          { traceId },
        );
      }

      /*
       * نفسُ مُحلِّلِ مُعامِلَيْ الإعادةِ لا نسخةٌ منهُ: الشكلُ والقائمةُ المُصرَّحةُ
       * واحدةٌ، ونسخةٌ ثانيةٌ كانت ستنحرِفُ أوّلَ مرّةٍ يُضافُ دفترٌ.
       */
      const { ledger, eventId } = parseRequeueParams(request.params, traceId);
      const reason = parseAcknowledgementReasonBody(request.body, traceId);

      const caller = request.serviceCaller;
      if (caller === undefined) {
        throw new DeliveryError(
          "DELIVERY_INTERNAL_ERROR",
          "لا هويّةَ مُثبَتةً على مسارٍ مُغلَقٍ — لا يُكتَبُ إقرارٌ بلا مُقِرٍّ",
          { traceId },
        );
      }

      /*
       * والمُقِرُّ يُركَّبُ بـ`composeConflictAcknowledger` نفسِها لا بمُركِّبٍ ثانٍ:
       * الصيغةُ `service:<name>[/on-behalf-of:<publicId>]` تُقرَأُ في تحقيقٍ واحدٍ
       * عبرَ دفترَيْ مسؤوليّةٍ (راياتُ المخزونِ والمسمومُ)، ومُركِّبانِ ينحرِفانِ
       * يجعلانِ جدولَينِ لا يُوصَلُ أحدُهما بالآخرِ. والاسمُ مقيسٌ بـ128 في
       * المُركِّبِ وفي قيدِ القاعدةِ معاً.
       */
      const composed = composeConflictAcknowledger({
        serviceName: caller.serviceName,
        onBehalfOfPublicId: caller.onBehalfOfPublicId,
      });
      if (composed.acknowledger === "rejected") {
        throw new DeliveryError(
          "DELIVERY_INTERNAL_ERROR",
          `تعذَّرَ تركيبُ اسمِ المُقِرِّ من الهويّةِ المُثبَتةِ (${composed.because})`,
          { traceId },
        );
      }

      const acknowledgedAt = now();
      const decision = await deps.relayDeadLetterAcknowledgementPort.acknowledgePoisonedEvent({
        ledger,
        eventId,
        acknowledgedBy: composed.value,
        reason,
        acknowledgedAt,
      });

      if (decision.outcome === "rejected") {
        if (decision.reason === "not_found") {
          throw new DeliveryError(
            "DELIVERY_RELAY_DEAD_LETTER_NOT_FOUND",
            "لا صفَّ بهذا المُعرِّفِ في هذا الدفترِ",
            { traceId, details: { field: "eventId", actual: eventId } },
          );
        }
        /*
         * وكودٌ مُعادٌ من §4.24 لا ثالثٌ جديدٌ: «الصفُّ موجودٌ وحالتُهُ
         * ليست `poisoned`» هيَ الواقعةُ نفسُها بالمعنى نفسِهِ، وكودٌ رابعٌ
         * لمسارٍ مجاورٍ كانَ سيجعلُ مُشغِّلاً يتعلَّمُ قاموسينِ لمعنىً واحدٍ.
         * والحالةُ المقروءةُ في **نصِّ الرسالةِ** لا في `details` لأنَّ عقدَ
         * الخطأِ المنشورَ ثلاثةُ حقولٍ ولا ينشُرُ `details` — سابقةُ §4.24.
         */
        throw new DeliveryError(
          "DELIVERY_RELAY_DEAD_LETTER_NOT_POISONED",
          `الصفُّ موجودٌ وحالتُهُ «${decision.observedStatus ?? "unknown"}» لا «poisoned» — لا يُقرَّ بهِ`,
          { traceId },
        );
      }

      const acknowledgement =
        decision.outcome === "already_acknowledged"
          ? {
              acknowledged_at: decision.acknowledgedAt,
              acknowledged_by: decision.acknowledgedBy,
              reason: decision.acknowledgementReason,
            }
          : { acknowledged_at: acknowledgedAt, acknowledged_by: composed.value, reason };

      return reply.status(200).send({
        outcome: decision.outcome,
        ledger,
        event_id: eventId,
        /*
         * منشورٌ صريحاً: الإقرارُ **لا يُخرِجُ الصفَّ من العدِّ**. ومُشغِّلٌ
         * يقرأُ `acknowledged` ثمَّ يرى `total_poisoned` لم ينقُصْ في المقياسِ كانَ
         * سيفتحُ حادثةً على مسارٍ سليمٍ؛ وقولُ ذلكَ في ADR وحدَهُ لا يقرأُهُ
         * مَن هوَ في حادثةٍ — سابقةُ §4.17-2 حرفاً.
         */
        still_counted_in_total_poisoned: true,
        excluded_from_severity: true,
        acknowledgement,
      });
    },
  );

  return {
    fastify: app,
    close: async () => {
      await app.close();
    },
  };
}
