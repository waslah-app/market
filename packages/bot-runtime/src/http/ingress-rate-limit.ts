/**
 * حدُّ معدلِ المدخلِ على تطبيقِ البوت (CLM-0903) — يغطّي كلَّ مسارٍ يستمعُ عليه
 * التطبيقُ، لا مسارَ الجلسةِ وحدَه.
 *
 * ## لماذا هنا لا في `@wasla/channel-edge`
 *
 * `createBotApp` هو الموضعُ الواحدُ الذي تُسجَّلُ فيه مساراتُ البوتاتِ الثلاثة
 * (`/channel/:bot/webhook` و`/channel/messages` و`/channel/:bot/mini-app`
 * و`/channel/:bot/deep-links` و`/health`)، وهو مُطلَقٌ في كلِّ عمليةٍ حيّةٍ سواءٌ
 * أكان الحدُّ (`WASLA_EDGE_ENABLED`) مفعَّلًا أم لا. فالحدُّ هنا يحمي ما يعيشُ في
 * الإنتاجِ اليومَ، والدلوُ نفسُهُ (`createInMemoryKeyedRateLimiter`) من حزمةِ الحدِّ
 * كي لا يوجدَ تنفيذانِ لدلوِ الرموز.
 *
 * ## الطبقات (سياسةُ حمايةِ نقاطِ الدخول §3.2 و§3.3 و§3.5)
 *
 * **الترتيبُ (§3.2):** الحجمُ أوّلًا (`Content-Length` فوقَ `bodyLimit` ⇒ 413 من الترويسةِ
 * وحدَها)، ثم الحدّ (429)، ثم السرُّ أو رمزُ الخدمة (401)، ثم التحليل. وجسمٌ بلا
 * `Content-Length` يتجاوزُ الحدَّ يُرفضُ 413 أثناءَ القراءةِ، قبلَ المعالج.
 *
 * | الفئة | المسار | المفتاح | المرحلة |
 * |---|---|---|---|
 * | `webhook` | `POST /channel/:bot/webhook` | نظيرُ المقبس | قبلَ السرِّ وقبلَ تحليلِ الجسم |
 * | `internal` | كلُّ مسارٍ آخرَ (ومنه غيرُ المسجَّل) | نظيرُ المقبس | قبلَ التحقّقِ من رمزِ الخدمة |
 * | `service` | المساراتُ ذاتُ الصلاحيّات | `serviceName` من الرمزِ المتحقَّقِ منه | بعدَ التحقّق، قبلَ التحليل |
 * | `health` | `GET /health` | نظيرُ المقبس | دلوٌ مستقلٌّ كبير |
 *
 * - **لا يُقرأُ `X-Forwarded-For`** هنا (§3.2: المرسلُ خادمٌ معروف). المفتاحُ نظيرُ
 *   المقبسِ وحدَه، وتعذّرُ حلِّه دلوٌ واحدٌ مقيَّد (`unresolved`) لا إعفاء.
 * - `/health` في دلوٍ مستقلٍّ كي لا يُجوِّعَ فيضانٌ على مسارٍ آخرَ مسبارَ المنصّة.
 * - الرفضُ 429 برمزِ العقدِ القائمِ `CHANNEL_RATE_LIMITED` (errors.md) مع
 *   `Retry-After`، ويُسجَّلُ الرمزُ والمرحلةُ والفئةُ واسمُ الخدمةِ المتحقَّقُ منه
 *   إن وُجد — لا عنوانَ ولا جسمَ ولا ترويسة.
 *
 * ## حدودٌ مُعلنة
 *
 * - **العدُّ في ذاكرةِ كلِّ نسخة** (السياسة §4): N نسخةٍ ⇒ حتى N × الحد.
 * - **خلفَ موزِّعٍ يصيرُ نظيرُ المقبسِ عنوانَ الموزِّع**، فيقتربُ الدلوُ لكلِّ نظيرٍ
 *   من دلوٍ واحدٍ لكلِّ موزِّع. هذا يحمي العمليةَ من الإغراق، ولا يفصلُ مهاجمًا عن
 *   Telegram خلفَ الموزِّعِ نفسِه. Telegram يُعيدُ المحاولةَ على غيرِ 2xx، فالأثرُ
 *   تأخيرٌ لا فقدان. قيمُ الحدودِ **مقترحةٌ** وقرارُها للمالك.
 */

import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";

import { channelError } from "@wasla/channel-core";
import {
  createInMemoryKeyedRateLimiter,
  resolveClientAddress,
  type KeyedRateLimiter,
} from "@wasla/channel-edge";

/** قيمٌ مقترحةٌ في موضعٍ واحد — تُطابقُ وثيقةَ السياسة، وقرارُها للمالك. */
export const BOT_INGRESS_RATE_LIMIT_POLICY = {
  /** الـwebhook لكلِّ نظير: 300 دفعةً ثم 50 في الثانية. */
  webhookPerPeer: { capacity: 300, refillPerSecond: 50, maxKeys: 10_000 },
  /** المساراتُ الداخليةُ قبلَ التحقّقِ لكلِّ نظير: 300 دفعةً ثم 50 في الثانية. */
  internalPerPeer: { capacity: 300, refillPerSecond: 50, maxKeys: 10_000 },
  /** بعدَ التحقّقِ لكلِّ خدمةٍ مُنادية: 600 دفعةً ثم 100 في الثانية. */
  servicePerCaller: { capacity: 600, refillPerSecond: 100, maxKeys: 1_000 },
  /** `/health` لكلِّ نظير: 120 دفعةً ثم 20 في الثانية. */
  healthPerPeer: { capacity: 120, refillPerSecond: 20, maxKeys: 10_000 },
} as const;

/** الحدودُ الأربعة — إلزاميّةٌ في `createBotApp` بلا قيمةٍ افتراضيّةٍ هناك. */
export interface BotIngressRateLimiters {
  readonly webhookPerPeer: KeyedRateLimiter;
  readonly internalPerPeer: KeyedRateLimiter;
  readonly servicePerCaller: KeyedRateLimiter;
  readonly healthPerPeer: KeyedRateLimiter;
}

/** تركيبٌ واحدٌ للجذورِ والاختبارات. */
export function createBotIngressRateLimiters(
  now?: () => Date,
  policy: typeof BOT_INGRESS_RATE_LIMIT_POLICY = BOT_INGRESS_RATE_LIMIT_POLICY,
): BotIngressRateLimiters {
  const clock = now ? { now } : {};
  return {
    webhookPerPeer: createInMemoryKeyedRateLimiter({ ...policy.webhookPerPeer, ...clock }),
    internalPerPeer: createInMemoryKeyedRateLimiter({ ...policy.internalPerPeer, ...clock }),
    servicePerCaller: createInMemoryKeyedRateLimiter({ ...policy.servicePerCaller, ...clock }),
    healthPerPeer: createInMemoryKeyedRateLimiter({ ...policy.healthPerPeer, ...clock }),
  };
}

const WEBHOOK_ROUTE = "/channel/:bot/webhook";
const HEALTH_ROUTE = "/health";
/** لا وكيلَ موثوقًا على حدِّ البوت: المفتاحُ نظيرُ المقبسِ وحده. */
const NO_TRUSTED_PROXIES: ReadonlySet<string> = new Set();

type IngressClass = "webhook" | "internal" | "health";

function classOf(request: FastifyRequest): IngressClass {
  const route = request.routeOptions?.url;
  if (route === WEBHOOK_ROUTE) return "webhook";
  if (route === HEALTH_ROUTE) return "health";
  return "internal";
}

function assertRequired(limiters: BotIngressRateLimiters | undefined): BotIngressRateLimiters {
  if (
    limiters === undefined ||
    typeof limiters.webhookPerPeer?.take !== "function" ||
    typeof limiters.internalPerPeer?.take !== "function" ||
    typeof limiters.servicePerCaller?.take !== "function" ||
    typeof limiters.healthPerPeer?.take !== "function"
  ) {
    throw new Error(
      "CHANNEL_INGRESS_RATE_LIMITER_REQUIRED: createBotApp بلا حدودِ المدخلِ الأربعة — لا يُبنى تطبيقُ بوتٍ بلا حدّ",
    );
  }
  return limiters;
}

function reject(
  request: FastifyRequest,
  reply: FastifyReply,
  retryAfterSeconds: number,
  stage: "pre-verify" | "post-verify",
  ingress: IngressClass | "service",
  service?: string,
): never {
  request.log.warn(
    {
      code: "CHANNEL_RATE_LIMITED",
      stage,
      ingress,
      ...(service === undefined ? {} : { service }),
    },
    "ingress rate limit exceeded",
  );
  reply.header("retry-after", String(retryAfterSeconds));
  throw channelError("CHANNEL_RATE_LIMITED", "تجاوز حدود المعدّل — أعد المحاولة لاحقاً");
}

/**
 * الطبقةُ الأولى: تُركَّبُ **قبلَ** `registerServiceIdentity` فتسبقُ التحقّقَ من رمزِ
 * الخدمةِ وسرَّ الـwebhook وتحليلَ الجسم.
 */
export function registerIngressPreVerifyLimit(
  app: FastifyInstance,
  limiters: BotIngressRateLimiters | undefined,
): BotIngressRateLimiters {
  const required = assertRequired(limiters);
  const bodyLimit = app.initialConfig.bodyLimit ?? 1_048_576;
  app.addHook("onRequest", async (request, reply) => {
    const declared = Number(request.headers["content-length"]);
    if (Number.isFinite(declared) && declared > bodyLimit) {
      throw channelError("CHANNEL_PAYLOAD_TOO_LARGE", "جسم الطلب يتجاوز الحدّ الأقصى");
    }
    const ingress = classOf(request);
    const bucket =
      ingress === "webhook"
        ? required.webhookPerPeer
        : ingress === "health"
          ? required.healthPerPeer
          : required.internalPerPeer;
    const decision = bucket.take(resolveClientAddress(request, NO_TRUSTED_PROXIES));
    if (!decision.allowed) reject(request, reply, decision.retryAfterSeconds, "pre-verify", ingress);
  });
  return required;
}

/**
 * الطبقةُ الثانية: تُركَّبُ **بعدَ** `registerServiceIdentity` (الخطافاتُ تجري بترتيبِ
 * تسجيلِها)، فتقرأُ `serviceName` من الرمزِ الذي تحقّقَ منه الحاجزُ لا من ترويسة.
 * مسارٌ مفتوحٌ لا مُناديَ له فلا يمرُّ بها.
 */
export function registerIngressPostVerifyLimit(
  app: FastifyInstance,
  limiters: BotIngressRateLimiters,
): void {
  app.addHook("onRequest", async (request, reply) => {
    const caller = request.serviceCaller;
    if (caller === undefined) return;
    const decision = limiters.servicePerCaller.take(`svc:${caller.serviceName}`);
    if (!decision.allowed) {
      reject(request, reply, decision.retryAfterSeconds, "post-verify", "service", caller.serviceName);
    }
  });
}
