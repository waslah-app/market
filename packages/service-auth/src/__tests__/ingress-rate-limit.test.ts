/**
 * CLM-0904 — حدودُ مدخلِ الخدمةِ ترفضُ الغيابَ عند التركيب، ومفتاحُ النظيرِ لا يقرأُ XFF.
 * سلوكُ التركيبِ في كلِّ خدمةٍ تثبتُهُ `services/<s>/src/__tests__/ingress-composition.test.ts`.
 */

import Fastify from "fastify";
import { describe, expect, it } from "vitest";

import {
  createServiceIngressRateLimiters,
  registerServiceIngressPreVerifyLimit,
  type ServiceIngressRateLimiters,
} from "../ingress-rate-limit.js";

const body = (_r: number, traceId: string) => ({ code: "RATE_LIMITED", message: "m", trace_id: traceId });

describe("registerServiceIngressPreVerifyLimit", () => {
  it("يرفضُ التركيبَ بلا حدودٍ أو بحدٍّ ناقصٍ أو بلا جسمِ 429", () => {
    const app = Fastify();
    expect(() => registerServiceIngressPreVerifyLimit(app, { limiters: undefined, healthRoutes: [], rateLimitedBody: body })).toThrow(
      /SERVICE_INGRESS_RATE_LIMITER_REQUIRED/,
    );
    const partial = { ...createServiceIngressRateLimiters(), healthPerPeer: undefined } as unknown as ServiceIngressRateLimiters;
    expect(() => registerServiceIngressPreVerifyLimit(app, { limiters: partial, healthRoutes: [], rateLimitedBody: body })).toThrow(
      /SERVICE_INGRESS_RATE_LIMITER_REQUIRED/,
    );
    expect(() =>
      registerServiceIngressPreVerifyLimit(app, {
        limiters: createServiceIngressRateLimiters(),
        healthRoutes: [],
        rateLimitedBody: undefined as never,
      }),
    ).toThrow(/SERVICE_INGRESS_RATE_LIMITER_REQUIRED/);
  });

  it("مفتاحُ النظيرِ نظيرُ المقبس: XFF متغيّرٌ لا يمنحُ دلوًا جديدًا، و429 يحملُ Retry-After وجسمَ الخدمة", async () => {
    const app = Fastify();
    const now = new Date("2026-12-30T00:00:00Z");
    registerServiceIngressPreVerifyLimit(app, {
      limiters: createServiceIngressRateLimiters(() => now, {
        callerPerPeer: { capacity: 2, refillPerSecond: 1, maxKeys: 10 },
        servicePerCaller: { capacity: 2, refillPerSecond: 1, maxKeys: 10 },
        healthPerPeer: { capacity: 2, refillPerSecond: 1, maxKeys: 10 },
      } as never),
      healthRoutes: ["/health"],
      rateLimitedBody: body,
    });
    app.get("/x", async () => ({ ok: true }));
    const hit = (xff: string) => app.inject({ method: "GET", url: "/x", headers: { "x-forwarded-for": xff }, remoteAddress: "203.0.113.1" });
    expect((await hit("198.51.100.1")).statusCode).toBe(200);
    expect((await hit("198.51.100.2")).statusCode).toBe(200);
    const over = await hit("198.51.100.3");
    expect(over.statusCode).toBe(429);
    expect(Number(over.headers["retry-after"])).toBeGreaterThan(0);
    expect(over.json().code).toBe("RATE_LIMITED");
  });
});
