/**
 * مُتحقِّقُ الشراءِ عبرَ خدمةِ التسليم (التوجيه §5.2 · CLM-0765).
 *
 * خدمةُ التسليمِ مالكةُ طلباتِ المتاجر (ADR-026)؛ والسوقُ لا يحمل نسخةً منها. فهذا المحوِّلُ
 * يقرأ `GET /store-orders/{orderPublicId}` بتوقيعِ خدمةٍ (`marketplace` → `delivery`،
 * `delivery:store-order:read`) ويُعيد الحقولَ الخمسةَ التي يحكم بها المجال — لا غير.
 *
 * ## ما يُقرأ «غيرَ موجود» وما يُلقى
 * - `404` وحدَه = لا طلبَ (`undefined`) — والمجالُ يُجيب عنه بما يُجيب به عن طلبِ غيرِه.
 * - كلُّ شيءٍ آخر — شبكةٌ، مهلةٌ، `401/403` (مفتاحٌ أو منحٌ ناقص)، `5xx`، جسمٌ لا يطابق العقد —
 *   **يُلقى**، فيصير `MARKETPLACE_UNAVAILABLE` ولا يُكتب تقييم. قراءةُ التعذّرِ «غيرَ موجود» كانت
 *   ستُخفي عطلاً، وقراءتُه «موجوداً» كانت ستفتح التقييمَ بلا شراء.
 */

import { USER_ASSERTION_HEADER, type ServiceRequestSigner, stripTrailingSlashes } from "@wasla/service-auth";

import type { StoreOrderVerifier } from "../app/customer-reviews.js";
import type { VerifiedStoreOrder } from "../domain/customer-review.js";

/** الصلاحيّةُ الوحيدةُ التي يطلبها السوقُ على حدِّ التسليم — قراءةُ طلبِ متجرٍ واحد. */
export const MARKETPLACE_DELIVERY_STORE_ORDER_SCOPES: readonly string[] = ["delivery:store-order:read"];

export interface DeliveryStoreOrderVerifierOptions {
  readonly baseUrl: string;
  readonly signRequest: ServiceRequestSigner;
  readonly timeoutMs?: number;
  readonly fetchImpl?: typeof fetch;
}

const PUBLIC_ID = /^WS-[0-9]{10}$/u;
const STORE_SLUG = /^[a-z][a-z0-9-]{2,47}$/u;

export class StoreOrderVerificationError extends Error {
  constructor(readonly reason: string) {
    super(`store-order verification failed: ${reason}`);
    this.name = "StoreOrderVerificationError";
  }
}

function text(body: Record<string, unknown>, key: string, pattern?: RegExp): string {
  const value = body[key];
  if (typeof value !== "string" || value.length === 0 || (pattern !== undefined && !pattern.test(value))) {
    throw new StoreOrderVerificationError(`response field ${key} missing or malformed`);
  }
  return value;
}

export class DeliveryStoreOrderVerifier implements StoreOrderVerifier {
  private readonly baseUrl: string;
  private readonly timeoutMs: number;
  private readonly fetchImpl: typeof fetch;

  constructor(private readonly options: DeliveryStoreOrderVerifierOptions) {
    this.baseUrl = stripTrailingSlashes(options.baseUrl);
    this.timeoutMs = options.timeoutMs !== undefined && options.timeoutMs > 0 ? options.timeoutMs : 3000;
    this.fetchImpl = options.fetchImpl ?? globalThis.fetch;
  }

  async findStoreOrder(
    orderPublicId: string,
    onBehalfOf: { readonly publicId: string; readonly assertion?: string },
  ): Promise<VerifiedStoreOrder | undefined> {
    if (!PUBLIC_ID.test(orderPublicId)) return undefined;
    const path = `/store-orders/${encodeURIComponent(orderPublicId)}`;
    // باسمِ المُقيِّم (`obo`) ومعه تأكيدُه الواردُ كما هو — التسليمُ هو من يحكم أنّه صاحبُ الطلب.
    const headers = {
      ...this.options.signRequest("GET", path, onBehalfOf.publicId),
      ...(onBehalfOf.assertion === undefined ? {} : { [USER_ASSERTION_HEADER]: onBehalfOf.assertion }),
    };
    let response: Response;
    try {
      response = await this.fetchImpl(`${this.baseUrl}${path}`, {
        method: "GET",
        headers: { ...headers, accept: "application/json" },
        signal: AbortSignal.timeout(this.timeoutMs),
      });
    } catch {
      throw new StoreOrderVerificationError("delivery unreachable or timed out");
    }
    if (response.status === 404) return undefined;
    if (response.status !== 200) throw new StoreOrderVerificationError(`delivery status ${response.status}`);
    let body: unknown;
    try {
      body = await response.json();
    } catch {
      throw new StoreOrderVerificationError("delivery response is not JSON");
    }
    if (typeof body !== "object" || body === null || Array.isArray(body)) {
      throw new StoreOrderVerificationError("delivery response is not an object");
    }
    const record = body as Record<string, unknown>;
    return {
      orderPublicId: text(record, "public_id", PUBLIC_ID),
      customerPublicId: text(record, "customer_ref", PUBLIC_ID),
      storeSlug: text(record, "store_slug", STORE_SLUG),
      fulfillmentState: text(record, "fulfillment_state"),
      paymentState: text(record, "payment_state"),
    };
  }
}
