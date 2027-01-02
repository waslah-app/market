/**
 * `route-rate-limit.ts` — حدُّ معدلٍ لمسارٍ بعينه فوقَ حدِّ المدخل (CLM-0926 · CodeQL #48).
 *
 * المسارُ يُعلنُ فئتَه في خياراتِه: `config: { ..., rateLimit: "<فئة>" }`. والخطّافُ هنا يقرأُ
 * هذا الإعلانَ نفسَه ويفرضُه بدلوِ `createInMemoryKeyedRateLimiter` المشترك، فلا يوجدُ تنفيذٌ
 * ثانٍ لدلوِ الرموز. الإعلانُ بلا فرضٍ مستحيل: فئةٌ غيرُ مركّبةٍ تُسقِطُ الإقلاعَ عندَ `onRoute`.
 *
 * **الترتيب:** يُسجَّلُ **بعدَ** `registerServiceIdentityOnFastify`، فيجري في `onRequest` بعدَ
 * التحقّقِ من الهويّة وقبلَ تحليلِ الجسمِ والمعالج. فالطلبُ المرفوضُ 401/403 لا يستهلكُ رمزًا،
 * والطلبُ المرفوضُ 429 لا يبلغُ المعالجَ ولا يكتبُ شيئًا.
 *
 * **المفتاح** من هويّةٍ متحقَّقٍ منها لا من ترويسةٍ يكتبُها المنادي:
 * 1. `user:<actor>:<publicId>` حين يوجدُ `endUser` (تأكيدٌ متحقَّقٌ منه، ADR-060).
 * 2. `obo:<service>:<publicId>` حين يغيبُ التأكيدُ ويحملُ رمزُ الخدمةِ الموقَّعُ `obo`.
 * 3. `svc:<service>` حين لا يوجدُ مستخدمٌ مُسمّى، في دلوٍ مستقلٍّ أوسع (`perCaller`).
 * 4. نظيرُ المقبسِ لمسارٍ مفتوحٍ بلا منادٍ مُثبَت، ولا يُقرأُ `X-Forwarded-For`.
 *
 * **حدودُ الضمان (مُعلنة):** العدُّ في ذاكرةِ العملية؛ مع N نسخةٍ يصيرُ السقفُ حتى N × الحد.
 * وإعادةُ المحاولةِ بمفتاحِ التفرّدِ نفسِه تستهلكُ رمزًا كأيِّ طلب: الحدُّ لا يقرأُ المخزن.
 */

import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";

import type { ServiceRateLimitedBody } from "./ingress-rate-limit.js";
import {
  createInMemoryKeyedRateLimiter,
  resolveClientAddress,
  type KeyedRateLimiter,
  type KeyedRateLimiterOptions,
} from "./keyed-rate-limit.js";
import type {} from "./fastify.js";

/** دلوان لكلِّ فئة: لكلِّ مستخدمٍ مُسمّى، ولكلِّ منادٍ بلا مستخدم. */
export interface RouteRateLimiters {
  readonly perActor: KeyedRateLimiter;
  readonly perCaller: KeyedRateLimiter;
}

export interface RouteRateLimitPolicy {
  readonly perActor: Omit<KeyedRateLimiterOptions, "now">;
  readonly perCaller: Omit<KeyedRateLimiterOptions, "now">;
}

export function createRouteRateLimiters(policy: RouteRateLimitPolicy, now?: () => Date): RouteRateLimiters {
  const clock = now ? { now } : {};
  return {
    perActor: createInMemoryKeyedRateLimiter({ ...policy.perActor, ...clock }),
    perCaller: createInMemoryKeyedRateLimiter({ ...policy.perCaller, ...clock }),
  };
}

export interface ServiceRouteRateLimitOptions {
  /** فئةٌ ← دلواها. كلُّ `config.rateLimit` مُعلَنٍ على مسارٍ يجبُ أن يوجدَ هنا. */
  readonly limiters: Readonly<Record<string, RouteRateLimiters>> | undefined;
  readonly rateLimitedBody: ServiceRateLimitedBody;
}

const NO_TRUSTED_PROXIES: ReadonlySet<string> = new Set();

function isLimiters(value: RouteRateLimiters | undefined): value is RouteRateLimiters {
  return typeof value?.perActor?.take === "function" && typeof value?.perCaller?.take === "function";
}

function assertRequired(
  options: ServiceRouteRateLimitOptions | undefined,
): Readonly<Record<string, RouteRateLimiters>> {
  const limiters = options?.limiters;
  if (
    options === undefined ||
    limiters === undefined ||
    limiters === null ||
    typeof options.rateLimitedBody !== "function" ||
    Object.keys(limiters).length === 0 ||
    !Object.values(limiters).every(isLimiters)
  ) {
    throw new Error(
      "SERVICE_ROUTE_RATE_LIMITER_REQUIRED: حدُّ المسارِ بلا دلاءٍ كاملةٍ أو بلا جسمِ 429 — لا يُبنى بلا حدّ",
    );
  }
  return limiters;
}

function declaredClass(config: unknown): string | undefined {
  const value = (config as { rateLimit?: unknown } | undefined)?.rateLimit;
  if (value === undefined) return undefined;
  if (typeof value !== "string" || value.length === 0) {
    throw new Error("SERVICE_ROUTE_RATE_LIMIT_INVALID: config.rateLimit يجبُ أن يكونَ اسمَ فئةٍ نصّيًّا");
  }
  return value;
}

/** المفتاحُ ودلوُه — من الهويّةِ المتحقَّقِ منها وحدَها. */
function keyOf(request: FastifyRequest, limiters: RouteRateLimiters): { key: string; bucket: KeyedRateLimiter } {
  const user = request.endUser;
  if (user !== undefined) return { key: `user:${user.actorType}:${user.publicId}`, bucket: limiters.perActor };
  const caller = request.serviceCaller;
  if (caller !== undefined) {
    if (caller.onBehalfOfPublicId !== undefined && caller.onBehalfOfPublicId.length > 0) {
      return { key: `obo:${caller.serviceName}:${caller.onBehalfOfPublicId}`, bucket: limiters.perActor };
    }
    return { key: `svc:${caller.serviceName}`, bucket: limiters.perCaller };
  }
  return { key: `peer:${resolveClientAddress(request, NO_TRUSTED_PROXIES)}`, bucket: limiters.perCaller };
}

function reject(
  request: FastifyRequest,
  reply: FastifyReply,
  retryAfterSeconds: number,
  body: ServiceRateLimitedBody,
  routeClass: string,
): FastifyReply {
  request.log.warn(
    {
      code: "RATE_LIMITED",
      stage: "route",
      route_class: routeClass,
      ...(request.serviceCaller === undefined ? {} : { service: request.serviceCaller.serviceName }),
    },
    "route rate limit exceeded",
  );
  return reply
    .code(429)
    .header("retry-after", String(retryAfterSeconds))
    .send(body(retryAfterSeconds, request.id));
}

/**
 * يُستدعى **بعدَ** تسجيلِ هويّةِ الخدمةِ و**قبلَ** تسجيلِ المسارات، كي يرى حاجزُ `onRoute`
 * كلَّ مسارٍ يُعلنُ فئة.
 */
export function registerServiceRouteRateLimit(app: FastifyInstance, options: ServiceRouteRateLimitOptions): void {
  const limiters = assertRequired(options);
  const body = options.rateLimitedBody;

  app.addHook("onRoute", (route) => {
    const routeClass = declaredClass(route.config);
    if (routeClass === undefined) return;
    if (!Object.hasOwn(limiters, routeClass)) {
      throw new Error(
        `SERVICE_ROUTE_RATE_LIMITER_REQUIRED: المسار ${String(route.method)} ${route.path} يُعلنُ الفئةَ «${routeClass}» ولا دلوَ لها`,
      );
    }
  });

  app.addHook("onRequest", async (request, reply) => {
    const routeClass = declaredClass(request.routeOptions?.config);
    if (routeClass === undefined) return undefined;
    const classLimiters = limiters[routeClass];
    // حاجزُ `onRoute` يمنعُ هذا؛ والمغلقُ افتراضيًّا لا يمرّرُ فئةً بلا دلو.
    if (classLimiters === undefined) return reject(request, reply, 1, body, routeClass);
    const { key, bucket } = keyOf(request, classLimiters);
    const decision = bucket.take(`${routeClass}|${key}`);
    if (!decision.allowed) return reject(request, reply, decision.retryAfterSeconds, body, routeClass);
    return undefined;
  });
}
