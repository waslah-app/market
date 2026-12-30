/**
 * CLM-0903 — حدُّ معدلِ المدخلِ على `createBotApp` (سياسةُ حمايةِ نقاطِ الدخول §3.2/§3.3/§3.5).
 *
 * سياسةٌ صغيرةٌ (سعةُ 3) كي يُقاسَ N+1 ⇒ 429 بلا آلافِ الطلبات. القيمُ الإنتاجيّةُ
 * تُقاسُ في دليلِ التركيبِ لكلِّ بوت (`bots/*\/src/__tests__/ingress-composition.test.ts`).
 */

import { describe, expect, it } from "vitest";

import { createBotApp } from "../http/app.js";
import {
  BOT_INGRESS_RATE_LIMIT_POLICY,
  createBotIngressRateLimiters,
} from "../http/ingress-rate-limit.js";

import { authHeaders, harnessFor, signFor, startUpdate } from "./harness.js";

const CAP = 3;
const SMALL = {
  webhookPerPeer: { capacity: CAP, refillPerSecond: 0.001, maxKeys: 100 },
  internalPerPeer: { capacity: CAP, refillPerSecond: 0.001, maxKeys: 100 },
  servicePerCaller: { capacity: CAP, refillPerSecond: 0.001, maxKeys: 100 },
  healthPerPeer: { capacity: CAP, refillPerSecond: 0.001, maxKeys: 100 },
} as unknown as typeof BOT_INGRESS_RATE_LIMIT_POLICY;

function small() {
  return harnessFor("driver", { ingressRateLimiters: createBotIngressRateLimiters(undefined, SMALL) });
}

const PEER = "203.0.113.7";

describe("webhook (§3.2): الحدُّ قبلَ السرِّ وقبلَ تحليلِ الجسم", () => {
  it("N+1 طلبًا بسرٍّ خاطئٍ من نظيرٍ واحد ⇒ 401 ثم 429 مع Retry-After، بلا أيِّ أثرٍ جانبي", async () => {
    const { rawInject, channel, outbox, identity } = small();
    for (let i = 0; i < CAP; i++) {
      const res = await rawInject({
        method: "POST",
        url: "/channel/driver/webhook",
        headers: authHeaders("wrong-secret-value-0000"),
        payload: startUpdate(100 + i),
        remoteAddress: PEER,
      });
      expect(res.statusCode).toBe(401);
    }
    const over = await rawInject({
      method: "POST",
      url: "/channel/driver/webhook",
      headers: authHeaders("wrong-secret-value-0000"),
      payload: startUpdate(200),
      remoteAddress: PEER,
    });
    expect(over.statusCode).toBe(429);
    expect(JSON.parse(over.body).code).toBe("CHANNEL_RATE_LIMITED");
    expect(Number(over.headers["retry-after"])).toBeGreaterThanOrEqual(1);
    expect(channel.sent).toHaveLength(0);
    expect(outbox.types()).toHaveLength(0);
    expect(identity.calls).toHaveLength(0);
  });

  it("الدلوُ لكلِّ نظير: نظيرٌ آخرُ يمرُّ، وانتحالُ X-Forwarded-For لا يُغيّرُ المفتاح", async () => {
    const { rawInject } = small();
    for (let i = 0; i <= CAP; i++) {
      await rawInject({
        method: "POST",
        url: "/channel/driver/webhook",
        headers: { ...authHeaders("wrong-secret-value-0000"), "x-forwarded-for": `198.51.100.${i}` },
        payload: {},
        remoteAddress: PEER,
      });
    }
    const spoofed = await rawInject({
      method: "POST",
      url: "/channel/driver/webhook",
      headers: { ...authHeaders("wrong-secret-value-0000"), "x-forwarded-for": "198.51.100.250" },
      payload: {},
      remoteAddress: PEER,
    });
    expect(spoofed.statusCode).toBe(429);
    const other = await rawInject({
      method: "POST",
      url: "/channel/driver/webhook",
      headers: authHeaders("wrong-secret-value-0000"),
      payload: {},
      remoteAddress: "203.0.113.8",
    });
    expect(other.statusCode).toBe(401);
  });

  it("السرُّ قبلَ التحليل: جسمٌ مشوَّهٌ بلا سرٍّ صحيح ⇒ 401 لا 400", async () => {
    const { rawInject } = harnessFor("driver");
    const res = await rawInject({
      method: "POST",
      url: "/channel/driver/webhook",
      headers: authHeaders("wrong-secret-value-0000"),
      payload: "{not json",
      remoteAddress: PEER,
    });
    expect(res.statusCode).toBe(401);
  });

  it("السرُّ الصحيحُ والجسمُ المشوَّه ⇒ 400 كما كان (العقدُ لم يتغيّر للمُرسِلِ الصادق)", async () => {
    const { rawInject } = harnessFor("driver");
    const res = await rawInject({
      method: "POST",
      url: "/channel/driver/webhook",
      headers: authHeaders(),
      payload: "{not json",
      remoteAddress: PEER,
    });
    expect(res.statusCode).toBe(400);
  });

  it("حدُّ الحجم: جسمٌ فوقَ bodyLimit ⇒ 413", async () => {
    const { rawInject } = harnessFor("driver");
    const res = await rawInject({
      method: "POST",
      url: "/channel/driver/webhook",
      headers: authHeaders(),
      payload: JSON.stringify({ update_id: 1, pad: "x".repeat(1_100_000) }),
      remoteAddress: PEER,
    });
    expect(res.statusCode).toBe(413);
  });

  it("طلبٌ صادقٌ تحتَ الحدّ ⇒ 202", async () => {
    const { rawInject } = small();
    const res = await rawInject({
      method: "POST",
      url: "/channel/driver/webhook",
      headers: authHeaders(),
      payload: startUpdate(1),
      remoteAddress: PEER,
    });
    expect(res.statusCode).toBe(202);
  });
});

describe("المساراتُ الداخليّة (§3.3): قبلَ التحقّقِ لكلِّ نظير، وبعدَهُ لكلِّ خدمة", () => {
  it("N+1 طلبًا بلا رمزٍ من نظيرٍ واحد ⇒ 401 ثم 429 (قبلَ التحقّق)", async () => {
    const { rawInject } = small();
    for (let i = 0; i < CAP; i++) {
      const res = await rawInject({ method: "GET", url: "/channel/driver/mini-app", remoteAddress: PEER });
      expect(res.statusCode).toBe(401);
    }
    const over = await rawInject({ method: "POST", url: "/channel/messages", payload: {}, remoteAddress: PEER });
    expect(over.statusCode).toBe(429);
    expect(JSON.parse(over.body).code).toBe("CHANNEL_RATE_LIMITED");
  });

  it("بعدَ التحقّق: N+1 طلبًا موقَّعًا من خدمةٍ واحدةٍ عبرَ نظراءَ مختلفين ⇒ 429، وخدمةٌ أخرى تمرّ", async () => {
    const { rawInject } = small();
    const url = "/channel/driver/mini-app";
    for (let i = 0; i < CAP; i++) {
      const res = await rawInject({
        method: "GET",
        url,
        headers: signFor("GET", url, { serviceName: "dispatch" }),
        remoteAddress: `203.0.113.${20 + i}`,
      });
      expect(res.statusCode).toBe(200);
    }
    const over = await rawInject({
      method: "GET",
      url,
      headers: signFor("GET", url, { serviceName: "dispatch" }),
      remoteAddress: "203.0.113.40",
    });
    expect(over.statusCode).toBe(429);
    const other = await rawInject({
      method: "GET",
      url,
      headers: signFor("GET", url, { serviceName: "orders" }),
      remoteAddress: "203.0.113.41",
    });
    expect(other.statusCode).toBe(200);
  });

  it("مسارٌ غيرُ مسجَّلٍ يقعُ في دلوِ الداخلِ نفسِه (لا بابَ بلا حدّ)", async () => {
    const { rawInject } = small();
    for (let i = 0; i < CAP; i++) {
      await rawInject({ method: "GET", url: `/nope/${i}`, remoteAddress: PEER });
    }
    const over = await rawInject({ method: "GET", url: "/channel/driver/mini-app", remoteAddress: PEER });
    expect(over.statusCode).toBe(429);
  });
});

describe("/health (§3.5): دلوٌ مستقلٌّ لا يُجوِّعُهُ فيضانٌ على مسارٍ آخر", () => {
  it("فيضانُ الـwebhook لا يمسُّ /health، و/health نفسُهُ محدود", async () => {
    const { rawInject } = small();
    for (let i = 0; i <= CAP; i++) {
      await rawInject({ method: "POST", url: "/channel/driver/webhook", payload: {}, remoteAddress: PEER });
    }
    for (let i = 0; i < CAP; i++) {
      const res = await rawInject({ method: "GET", url: "/health", remoteAddress: PEER });
      expect(res.statusCode).toBe(200);
    }
    const over = await rawInject({ method: "GET", url: "/health", remoteAddress: PEER });
    expect(over.statusCode).toBe(429);
  });
});

describe("الإخفاقُ المغلق", () => {
  it("createBotApp بلا حدودِ المدخلِ يرفضُ البناء", () => {
    expect(() =>
      createBotApp({
        // @ts-expect-error — الحقلُ إلزاميٌّ، والاختبارُ يُثبتُ الرفضَ في التشغيلِ أيضًا
        ingressRateLimiters: undefined,
        deps: {} as never,
        serviceIdentity: {} as never,
        webhookSecret: undefined,
      }),
    ).toThrow("CHANNEL_INGRESS_RATE_LIMITER_REQUIRED");
  });
});
