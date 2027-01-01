/**
 * CLM-0926 — الحدُّ المشتركُ حولَ خطّافِ الهويّة (CodeQL #47) وحدُّ المسار (CodeQL #48)
 * على مستوى الحزمة. التركيبُ في الخدمة يثبتُه
 * `services/negotiations/src/__tests__/rate-limit.test.ts`.
 */

import Fastify, { type FastifyInstance } from "fastify";
import { describe, expect, it } from "vitest";

import { registerServiceIdentityOnFastify, type ServiceIdentityDenial } from "../fastify.js";
import { createServiceIngressRateLimiters, type ServiceIngressRateLimiters } from "../ingress-rate-limit.js";
import { ServiceAuthKeyRegistry } from "../keys.js";
import { InMemoryServiceTokenReplayGuard } from "../replay.js";
import { serviceAuthHeaders } from "../http.js";
import { createRouteRateLimiters, registerServiceRouteRateLimit } from "../route-rate-limit.js";

const KID = "k-test-0001";
const SECRET = "test-secret-0123456789abcdefghijkl";
const AUDIENCE = "alpha";
const SCOPE = "alpha:thing:write";
const FIXED = new Date("2027-01-01T00:00:00Z");

const keys = () =>
  new ServiceAuthKeyRegistry({ keys: [{ kid: KID, secret: SECRET, status: "active" }], activeKid: KID });
const denialBody = (denial: ServiceIdentityDenial, traceId: string) => ({ code: denial.code, trace: traceId });
const limitedBody = (_r: number, traceId: string) => ({ code: "RATE_LIMITED", trace: traceId });

function ingress(caller: number, service: number): ServiceIngressRateLimiters {
  return createServiceIngressRateLimiters(() => FIXED, {
    callerPerPeer: { capacity: caller, refillPerSecond: 1, maxKeys: 100 },
    servicePerCaller: { capacity: service, refillPerSecond: 1, maxKeys: 100 },
    healthPerPeer: { capacity: 2, refillPerSecond: 1, maxKeys: 100 },
  } as never);
}

function app(options: { ingress?: ServiceIngressRateLimiters; routeCapacity?: number; withIngress?: boolean }) {
  const registry = keys();
  const a = Fastify({ logger: false });
  registerServiceIdentityOnFastify(a, {
    audience: AUDIENCE,
    keys: registry,
    replayGuard: new InMemoryServiceTokenReplayGuard(),
    denialBody,
    boundaryLabel: "حد alpha",
    ...(options.withIngress === false
      ? {}
      : { ingressRateLimit: { limiters: options.ingress ?? ingress(100, 100), healthRoutes: ["/health"], rateLimitedBody: limitedBody } }),
  });
  if (options.routeCapacity !== undefined) {
    registerServiceRouteRateLimit(a, {
      limiters: {
        "alpha.write": createRouteRateLimiters(
          {
            perActor: { capacity: options.routeCapacity, refillPerSecond: 1, maxKeys: 100 },
            perCaller: { capacity: options.routeCapacity, refillPerSecond: 1, maxKeys: 100 },
          },
          () => FIXED,
        ),
      },
      rateLimitedBody: limitedBody,
    });
  }
  a.get("/health", { config: { serviceIdentity: "open" } }, async () => ({ ok: true }));
  let writes = 0;
  a.post(
    "/things",
    { config: { serviceIdentity: { scopes: [SCOPE] }, ...(options.routeCapacity === undefined ? {} : { rateLimit: "alpha.write" }) } },
    async () => ({ writes: ++writes }),
  );
  const signed = (extra: { serviceName?: string; obo?: string; scopes?: string[] } = {}) =>
    serviceAuthHeaders({
      serviceName: extra.serviceName ?? "beta",
      audience: AUDIENCE,
      method: "POST",
      path: "/things",
      keys: registry,
      now: new Date(),
      scopes: extra.scopes ?? [SCOPE],
      ...(extra.obo === undefined ? {} : { onBehalfOfPublicId: extra.obo }),
    });
  return { app: a, signed, writes: () => writes };
}

const post = (a: FastifyInstance, headers: Record<string, string> = {}, remoteAddress = "203.0.113.1") =>
  a.inject({ method: "POST", url: "/things", headers, remoteAddress });

describe("CLM-0926 · #47 — ingressRateLimit في registerServiceIdentityOnFastify", () => {
  it("المفتاحُ موجودٌ بقيمةٍ ناقصة ⇒ الإقلاعُ يسقط، لا تشغيلَ بلا حدّ", () => {
    const a = Fastify();
    expect(() =>
      registerServiceIdentityOnFastify(a, {
        audience: AUDIENCE,
        keys: keys(),
        replayGuard: new InMemoryServiceTokenReplayGuard(),
        denialBody,
        boundaryLabel: "x",
        ingressRateLimit: undefined,
      }),
    ).toThrow(/SERVICE_INGRESS_RATE_LIMITER_REQUIRED/);
  });

  it("غيابُ المفتاحِ لا يغيّرُ السلوك: حاجزُ onRoute والمغلقُ افتراضيًّا كما كانا", async () => {
    const { app: a } = app({ withIngress: false });
    expect(() => a.get("/unclassified", async () => ({}))).toThrow(/بلا تصنيف هوية خدمة/);
    for (let i = 0; i < 5; i += 1) expect((await post(a)).statusCode).toBe(401);
  });

  it("حاجزُ onRoute باقٍ مع الحدّ", () => {
    const { app: a } = app({});
    expect(() => a.get("/unclassified", async () => ({}))).toThrow(/بلا تصنيف هوية خدمة/);
  });

  it("قبلَ التحقّق: 401 حتى الحدّ ثم 429 + Retry-After، وXFF لا يغيّرُ المفتاح", async () => {
    const { app: a } = app({ ingress: ingress(2, 100) });
    expect((await post(a, { "x-forwarded-for": "198.51.100.1" })).statusCode).toBe(401);
    expect((await post(a, { "x-forwarded-for": "198.51.100.2" })).statusCode).toBe(401);
    const over = await post(a, { "x-forwarded-for": "198.51.100.3" });
    expect(over.statusCode).toBe(429);
    expect(Number(over.headers["retry-after"])).toBeGreaterThanOrEqual(1);
    expect(over.json().code).toBe("RATE_LIMITED");
  });

  it("بعدَ التحقّق: الرفضُ 401/403 لا يستهلكُ دلوَ serviceName، والمقبولُ يستهلكُه", async () => {
    const { app: a, signed } = app({ ingress: ingress(100, 2) });
    for (let i = 0; i < 4; i += 1) expect((await post(a)).statusCode).toBe(401);
    expect((await post(a, signed({ scopes: ["alpha:other"] }))).statusCode).toBe(403);
    expect((await post(a, signed())).statusCode).toBe(200);
    expect((await post(a, signed(), "203.0.113.9")).statusCode).toBe(200);
    const over = await post(a, signed(), "203.0.113.8");
    expect(over.statusCode).toBe(429);
    // خدمةٌ أخرى دلوٌ آخر.
    expect((await post(a, signed({ serviceName: "gamma" }))).statusCode).toBe(200);
  });

  it("المسارُ المفتوحُ (/health) في دلوٍ مستقلّ", async () => {
    const { app: a } = app({});
    const h = () => a.inject({ method: "GET", url: "/health", remoteAddress: "203.0.113.1" });
    expect((await h()).statusCode).toBe(200);
    expect((await h()).statusCode).toBe(200);
    expect((await h()).statusCode).toBe(429);
  });
});

describe("CLM-0926 · #48 — registerServiceRouteRateLimit", () => {
  it("يرفضُ التركيبَ بلا دلاءٍ أو بدلوٍ ناقصٍ أو بلا جسمِ 429", () => {
    const a = Fastify();
    expect(() => registerServiceRouteRateLimit(a, { limiters: undefined, rateLimitedBody: limitedBody })).toThrow(
      /SERVICE_ROUTE_RATE_LIMITER_REQUIRED/,
    );
    expect(() => registerServiceRouteRateLimit(a, { limiters: {}, rateLimitedBody: limitedBody })).toThrow(
      /SERVICE_ROUTE_RATE_LIMITER_REQUIRED/,
    );
    expect(() =>
      registerServiceRouteRateLimit(a, { limiters: { x: { perActor: undefined } as never }, rateLimitedBody: limitedBody }),
    ).toThrow(/SERVICE_ROUTE_RATE_LIMITER_REQUIRED/);
    expect(() =>
      registerServiceRouteRateLimit(a, {
        limiters: { x: createRouteRateLimiters({ perActor: { capacity: 1, refillPerSecond: 1, maxKeys: 1 }, perCaller: { capacity: 1, refillPerSecond: 1, maxKeys: 1 } }) },
        rateLimitedBody: undefined as never,
      }),
    ).toThrow(/SERVICE_ROUTE_RATE_LIMITER_REQUIRED/);
  });

  it("مسارٌ يُعلنُ فئةً بلا دلوٍ أو فئةً غيرَ نصّيّة ⇒ الإقلاعُ يسقط", () => {
    const a = Fastify();
    registerServiceRouteRateLimit(a, {
      limiters: { known: createRouteRateLimiters({ perActor: { capacity: 1, refillPerSecond: 1, maxKeys: 1 }, perCaller: { capacity: 1, refillPerSecond: 1, maxKeys: 1 } }) },
      rateLimitedBody: limitedBody,
    });
    expect(() => a.get("/a", { config: { rateLimit: "unknown" } }, async () => ({}))).toThrow(/SERVICE_ROUTE_RATE_LIMITER_REQUIRED/);
    expect(() => a.get("/b", { config: { rateLimit: 7 } }, async () => ({}))).toThrow(/SERVICE_ROUTE_RATE_LIMIT_INVALID/);
    expect(() => a.get("/c", { config: { rateLimit: "known" } }, async () => ({}))).not.toThrow();
  });

  it("بعدَ الحدّ: 429 ولا يبلغُ المعالج؛ وobo مستقلٌّ لكلِّ مستخدم", async () => {
    const { app: a, signed, writes } = app({ routeCapacity: 1 });
    expect((await post(a, signed({ obo: "WS-1" }))).statusCode).toBe(200);
    expect((await post(a, signed({ obo: "WS-1" }))).statusCode).toBe(429);
    expect(writes()).toBe(1);
    expect((await post(a, signed({ obo: "WS-2" }))).statusCode).toBe(200);
    expect((await post(a, signed())).statusCode).toBe(200);
    expect((await post(a, signed())).statusCode).toBe(429);
    expect(writes()).toBe(3);
  });

  it("endUser المتحقَّقُ منه يتقدّمُ على obo في المفتاح", async () => {
    // خطّافٌ سابقٌ يحاكي ما يضعُه التحقّقُ من الهويّة والتأكيد.
    const b = Fastify();
    b.addHook("onRequest", async (request) => {
      const user = request.headers["x-test-user"];
      request.serviceCaller = { kind: "service", serviceName: "beta", audience: AUDIENCE, scopes: [], onBehalfOfPublicId: "WS-OBO" } as never;
      if (typeof user === "string") request.endUser = { publicId: user, actorType: "customer", via: "beta" };
    });
    registerServiceRouteRateLimit(b, {
      limiters: {
        w: createRouteRateLimiters(
          { perActor: { capacity: 1, refillPerSecond: 1, maxKeys: 10 }, perCaller: { capacity: 100, refillPerSecond: 1, maxKeys: 10 } },
          () => FIXED,
        ),
      },
      rateLimitedBody: limitedBody,
    });
    b.post("/w", { config: { rateLimit: "w" } }, async () => ({ ok: true }));
    const hit = (user?: string) =>
      b.inject({ method: "POST", url: "/w", headers: user === undefined ? {} : { "x-test-user": user } });
    expect((await hit("U1")).statusCode).toBe(200);
    expect((await hit("U1")).statusCode).toBe(429);
    expect((await hit("U2")).statusCode).toBe(200);
    // بلا endUser: المفتاحُ obo، دلوٌ مستقلٌّ عن U1 وU2.
    expect((await hit()).statusCode).toBe(200);
    expect((await hit()).statusCode).toBe(429);
  });

  it("مسارٌ مفتوحٌ بلا منادٍ: المفتاحُ نظيرُ المقبس، وXFF لا يمنحُ دلوًا جديدًا", async () => {
    const a = Fastify();
    registerServiceRouteRateLimit(a, {
      limiters: {
        open: createRouteRateLimiters(
          { perActor: { capacity: 1, refillPerSecond: 1, maxKeys: 10 }, perCaller: { capacity: 1, refillPerSecond: 1, maxKeys: 10 } },
          () => FIXED,
        ),
      },
      rateLimitedBody: limitedBody,
    });
    a.post("/o", { config: { rateLimit: "open" } }, async () => ({ ok: true }));
    const hit = (xff: string) => a.inject({ method: "POST", url: "/o", headers: { "x-forwarded-for": xff }, remoteAddress: "203.0.113.5" });
    expect((await hit("198.51.100.1")).statusCode).toBe(200);
    expect((await hit("198.51.100.2")).statusCode).toBe(429);
  });
});
