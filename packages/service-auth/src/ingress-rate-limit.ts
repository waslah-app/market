/**
 * `ingress-rate-limit.ts` — حدودُ مدخلِ الخدماتِ خدمةً-لخدمة (CLM-0904 · M1-08).
 *
 * نمطُ `createBotIngressRateLimiters` نفسُهُ (CLM-0903) منقولًا إلى الخدمات:
 *
 * 1. **قبلَ هويّةِ الخدمة** (`registerServiceIngressPreVerifyLimit`): دلوٌ لكلِّ نظيرِ مقبسٍ
 *    (`socket.remoteAddress`) — يُسجَّلُ قبلَ `registerServiceIdentityOnFastify` فيُرفَضُ
 *    الفيضانُ قبلَ أن يبلغَ فحصَ التوقيعِ وحارسَ الإعادة. **لا وكيلَ موثوقًا** (`trustedProxies`
 *    فارغة)، فـ`X-Forwarded-For` لا يُقرأُ أبدًا: المهاجمُ لا يختارُ مفتاحَه.
 * 2. **بعدَ هويّةِ الخدمة** (`registerServiceIngressPostVerifyLimit`): دلوٌ لكلِّ `serviceName`
 *    مُتحقَّقٍ منه (`svc:<name>`) — يُسجَّلُ بعدَ خطّافِ الهويّة، فالمفتاحُ من رمزٍ موقَّعٍ لا من
 *    ترويسةٍ يكتبُها المنادي. خدمةٌ واحدةٌ عبرَ نظراءَ كثيرين تبقى دلوًا واحدًا.
 * 3. **الصحّة** دلوٌ لكلِّ نظيرٍ منفصلٌ عن المساراتِ الداخليّة، كي لا يُسقِطَ فحصُ صحّةٍ
 *    كثيفٌ نداءاتِ الخدمات ولا العكس.
 *
 * **الجسمُ من الخدمة لا من هنا:** شكلُ خطأِ كلِّ خدمةٍ يعرفُهُ عقدُها (`denialBody`)،
 * فـ`rateLimitedBody` مطلوبٌ من التركيب — هذه الوحدةُ لا تخترعُ مغلَّفًا. الرمزُ المقترحُ
 * `RATE_LIMITED` موجودٌ في `edge-controls.ts`؛ إضافةُ 429 إلى عقودِ الخدماتِ قرارُ مالك.
 *
 * **حدودُ الضمان (مُعلنةٌ):** العدُّ في ذاكرةِ العملية؛ مع N نسخةٍ يصيرُ السقفُ حتى N × الحد.
 * لا يحلُّ هذا محلَّ التفويضِ على مستوى المورد — ذاك لم يُراجَعْ هنا.
 */

import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";

import {
  createInMemoryKeyedRateLimiter,
  resolveClientAddress,
  type KeyedRateLimiter,
} from "./keyed-rate-limit.js";
// يُحمِّلُ توسعةَ `FastifyRequest.serviceCaller`.
import type {} from "./fastify.js";

/** القيمُ المقترحة — نفسُ سعاتِ البوتات (CLM-0903)؛ المالكُ يقرّرُ القيمَ النهائيّة. */
export const SERVICE_INGRESS_RATE_LIMIT_POLICY = {
  callerPerPeer: { capacity: 300, refillPerSecond: 50, maxKeys: 10_000 },
  servicePerCaller: { capacity: 600, refillPerSecond: 100, maxKeys: 1_000 },
  healthPerPeer: { capacity: 120, refillPerSecond: 20, maxKeys: 10_000 },
} as const;

export interface ServiceIngressRateLimiters {
  readonly callerPerPeer: KeyedRateLimiter;
  readonly servicePerCaller: KeyedRateLimiter;
  readonly healthPerPeer: KeyedRateLimiter;
}

export function createServiceIngressRateLimiters(
  now?: () => Date,
  policy: typeof SERVICE_INGRESS_RATE_LIMIT_POLICY = SERVICE_INGRESS_RATE_LIMIT_POLICY,
): ServiceIngressRateLimiters {
  const clock = now ? { now } : {};
  return {
    callerPerPeer: createInMemoryKeyedRateLimiter({ ...policy.callerPerPeer, ...clock }),
    servicePerCaller: createInMemoryKeyedRateLimiter({ ...policy.servicePerCaller, ...clock }),
    healthPerPeer: createInMemoryKeyedRateLimiter({ ...policy.healthPerPeer, ...clock }),
  };
}

/** جسمُ 429 بشكلِ خطأِ الخدمة نفسِها. */
export type ServiceRateLimitedBody = (retryAfterSeconds: number, traceId: string) => unknown;

export interface ServiceIngressLimitOptions {
  readonly limiters: ServiceIngressRateLimiters | undefined;
  /** مساراتُ الصحّةِ المفتوحةُ كما تُسجَّل (`routeOptions.url`). */
  readonly healthRoutes: readonly string[];
  readonly rateLimitedBody: ServiceRateLimitedBody;
}

const NO_TRUSTED_PROXIES: ReadonlySet<string> = new Set();

function assertRequired(options: ServiceIngressLimitOptions | undefined): ServiceIngressLimitOptions & {
  readonly limiters: ServiceIngressRateLimiters;
} {
  const limiters = options?.limiters;
  if (
    options === undefined ||
    limiters === undefined ||
    typeof limiters.callerPerPeer?.take !== "function" ||
    typeof limiters.servicePerCaller?.take !== "function" ||
    typeof limiters.healthPerPeer?.take !== "function" ||
    typeof options.rateLimitedBody !== "function" ||
    !Array.isArray(options.healthRoutes)
  ) {
    throw new Error(
      "SERVICE_INGRESS_RATE_LIMITER_REQUIRED: تطبيقُ خدمةٍ بلا حدودِ المدخلِ الثلاثةِ أو بلا جسمِ 429 — لا يُبنى بلا حدّ",
    );
  }
  return { ...options, limiters };
}

function reject(
  request: FastifyRequest,
  reply: FastifyReply,
  retryAfterSeconds: number,
  body: ServiceRateLimitedBody,
  stage: "pre-verify" | "post-verify",
  ingress: "caller" | "health" | "service",
  service?: string,
): FastifyReply {
  request.log.warn(
    { code: "RATE_LIMITED", stage, ingress, ...(service === undefined ? {} : { service }) },
    "service ingress rate limit exceeded",
  );
  return reply
    .code(429)
    .header("retry-after", String(retryAfterSeconds))
    .send(body(retryAfterSeconds, request.id));
}

/** يُستدعى **قبلَ** تسجيلِ هويّةِ الخدمة. يُعيدُ الحدودَ لتمريرِها إلى حدِّ ما بعدَ الهويّة. */
export function registerServiceIngressPreVerifyLimit(
  app: FastifyInstance,
  options: ServiceIngressLimitOptions,
): ServiceIngressRateLimiters {
  const required = assertRequired(options);
  const health = new Set(required.healthRoutes);
  app.addHook("onRequest", async (request, reply) => {
    const route = request.routeOptions?.url;
    const ingress = route !== undefined && health.has(route) ? "health" : "caller";
    const bucket = ingress === "health" ? required.limiters.healthPerPeer : required.limiters.callerPerPeer;
    const decision = bucket.take(resolveClientAddress(request, NO_TRUSTED_PROXIES));
    if (!decision.allowed) {
      return reject(request, reply, decision.retryAfterSeconds, required.rateLimitedBody, "pre-verify", ingress);
    }
    return undefined;
  });
  return required.limiters;
}

/** يُستدعى **بعدَ** تسجيلِ هويّةِ الخدمة؛ مفتاحُهُ `serviceName` المُتحقَّقُ منه. */
export function registerServiceIngressPostVerifyLimit(
  app: FastifyInstance,
  limiters: ServiceIngressRateLimiters,
  rateLimitedBody: ServiceRateLimitedBody,
): void {
  app.addHook("onRequest", async (request, reply) => {
    const caller = request.serviceCaller;
    if (caller === undefined) return undefined;
    const decision = limiters.servicePerCaller.take(`svc:${caller.serviceName}`);
    if (!decision.allowed) {
      return reject(
        request,
        reply,
        decision.retryAfterSeconds,
        rateLimitedBody,
        "post-verify",
        "service",
        caller.serviceName,
      );
    }
    return undefined;
  });
}
