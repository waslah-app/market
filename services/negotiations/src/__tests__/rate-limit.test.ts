/**
 * CLM-0926 — حدُّ المعدّلِ المشتركُ على حدِّ المفاوضات، عبرَ دالّةِ التركيبِ الإنتاجيّة
 * (`createNegotiationApp`) لا عبرَ تطبيقٍ مصنوعٍ للاختبار.
 *
 * - CodeQL #47: حدُّ النظيرِ قبلَ خطّافِ هويّةِ الخدمةِ وحدُّ `serviceName` بعدَه.
 * - CodeQL #48: `POST /negotiations/:threadId/messages` يُعلنُ `config.rateLimit` ويُفرَضُ عليه.
 *
 * الساعةُ ثابتةٌ في الدلاء (لا تجدّدَ إلا بتحريكِها)، فلا `sleep` ولا توقيتَ هشّ.
 */

import type { InjectOptions } from "fastify";
import { describe, expect, it } from "vitest";

import { serviceAuthHeaders } from "@wasla/service-auth";
import type { KeyedRateLimiter } from "@wasla/service-auth/keyed-rate-limit";
import { createServiceIngressRateLimiters } from "@wasla/service-auth/ingress-rate-limit";
import { createRouteRateLimiters } from "@wasla/service-auth/route-rate-limit";

import { createDirectNegotiationRunner } from "../runner.js";
import {
  NEGOTIATION_MESSAGE_WRITE_RATE_LIMIT,
  NEGOTIATION_MESSAGE_WRITE_RATE_LIMIT_POLICY,
  createNegotiationApp,
} from "../http/app.js";
import { NEGOTIATIONS_SERVICE_AUDIENCE } from "../http/service-identity.js";

import { key, makeDeps, openInput } from "./helpers.js";
import {
  ALL_NEGOTIATIONS_SCOPES,
  buildSignedNegotiationApp,
  createTestKeyRegistry,
} from "./service-identity-support.js";

const PEER = "203.0.113.10";
const OTHER_PEER = "203.0.113.11";

function clock(start = "2027-01-01T00:00:00Z") {
  let ms = Date.parse(start);
  return { now: () => new Date(ms), advance: (seconds: number) => (ms += seconds * 1000) };
}

function wideIngress(now: () => Date) {
  return createServiceIngressRateLimiters(now, {
    callerPerPeer: { capacity: 1_000, refillPerSecond: 1, maxKeys: 100 },
    servicePerCaller: { capacity: 1_000, refillPerSecond: 1, maxKeys: 100 },
    healthPerPeer: { capacity: 1_000, refillPerSecond: 1, maxKeys: 100 },
  } as never);
}

function messageLimiters(now: () => Date, perActor: number, perCaller: number) {
  return createRouteRateLimiters(
    {
      perActor: { capacity: perActor, refillPerSecond: 1, maxKeys: 100 },
      perCaller: { capacity: perCaller, refillPerSecond: 1, maxKeys: 100 },
    },
    now,
  );
}

/** تطبيقٌ موقَّعٌ بالتركيبِ الإنتاجيّ وخيطٌ مفتوح. */
async function harness(options: {
  perActor?: number;
  perCaller?: number;
  ingress?: ReturnType<typeof createServiceIngressRateLimiters>;
  messages?: ReturnType<typeof createRouteRateLimiters>;
} = {}) {
  const c = clock();
  const deps = makeDeps();
  const built = buildSignedNegotiationApp({
    runner: createDirectNegotiationRunner(deps),
    ingressRateLimiters: options.ingress ?? wideIngress(c.now),
    messageWriteRateLimiters: options.messages ?? messageLimiters(c.now, options.perActor ?? 2, options.perCaller ?? 2),
  });
  const opened = await built.app.inject({
    method: "POST",
    url: "/negotiations",
    headers: { "idempotency-key": key("open"), "content-type": "application/json" },
    payload: openInput(),
    remoteAddress: PEER,
  });
  expect(opened.statusCode).toBe(201);
  const threadId = (opened.json() as { id: string }).id;
  const url = `/negotiations/${threadId}/messages`;
  const post = (idempotencyKey: string, extra: Partial<InjectOptions> = {}) =>
    built.app.inject({
      method: "POST",
      url,
      headers: { "idempotency-key": idempotencyKey, "content-type": "application/json" },
      payload: { author_role: "customer", body: "هل يمكن التخفيض؟" },
      remoteAddress: PEER,
      ...extra,
    });
  /** نداءٌ موقَّعٌ نيابةً عن مستخدمٍ (`obo`) — المفتاحُ من الرمزِ الموقَّع. */
  const postAs = (publicId: string, idempotencyKey: string) =>
    built.rawInject({
      method: "POST",
      url,
      headers: {
        ...serviceAuthHeaders({
          serviceName: "customer-bot",
          audience: NEGOTIATIONS_SERVICE_AUDIENCE,
          method: "POST",
          path: url,
          keys: built.keys,
          now: new Date(),
          scopes: ALL_NEGOTIATIONS_SCOPES,
          onBehalfOfPublicId: publicId,
        }),
        "idempotency-key": idempotencyKey,
        "content-type": "application/json",
      },
      payload: { author_role: "customer", body: "رسالة" },
      remoteAddress: PEER,
    });
  const count = async () => (await deps.messages.list(threadId)).length;
  return { ...built, deps, clock: c, threadId, url, post, postAs, count };
}

describe("CLM-0926 · #48 — حدُّ كتابةِ الرسائل", () => {
  it("يُعلنُ المسارُ فئتَه، والسياسةُ الافتراضيّةُ مُسمّاة", () => {
    expect(NEGOTIATION_MESSAGE_WRITE_RATE_LIMIT).toBe("negotiations.message-write");
    expect(NEGOTIATION_MESSAGE_WRITE_RATE_LIMIT_POLICY.perActor.capacity).toBe(20);
  });

  it("بعدَ الحدِّ: 429 مع Retry-After ورمزِ العقد، ولا صفَّ رسالةٍ جديد", async () => {
    const h = await harness({ perCaller: 2 });
    const before = await h.count();
    expect((await h.post(key("a"))).statusCode).toBe(201);
    expect((await h.post(key("b"))).statusCode).toBe(201);
    const over = await h.post(key("c"));
    expect(over.statusCode).toBe(429);
    expect(Number(over.headers["retry-after"])).toBeGreaterThanOrEqual(1);
    const body = over.json() as { error: { code: string }; trace_id: string };
    expect(body.error.code).toBe("NEGOTIATION_RATE_LIMITED");
    expect(body.trace_id.length).toBeGreaterThan(0);
    expect(await h.count()).toBe(before + 2);
  });

  it("إعادةُ المحاولةِ المشروعة: المفتاحُ نفسُه ضمنَ الحدِّ يعيدُ 200 بلا صفٍّ ثانٍ", async () => {
    const h = await harness({ perCaller: 3 });
    const k = key("retry");
    const first = await h.post(k);
    expect(first.statusCode).toBe(201);
    const replay = await h.post(k);
    expect(replay.statusCode).toBe(200);
    expect(replay.body).toBe(first.body);
    expect((await h.deps.messages.list(h.threadId)).filter((m) => m.body === "هل يمكن التخفيض؟").length).toBe(1);
  });

  it("عندَ الحدّ: إعادةُ المفتاحِ نفسِه 429 بلا كتابة، وبعدَ Retry-After تعيدُ 200 المحفوظ", async () => {
    const h = await harness({ perCaller: 1 });
    const k = key("edge");
    const first = await h.post(k);
    expect(first.statusCode).toBe(201);
    const limited = await h.post(k);
    expect(limited.statusCode).toBe(429);
    const wait = Number(limited.headers["retry-after"]);
    h.clock.advance(wait);
    const replay = await h.post(k);
    expect(replay.statusCode).toBe(200);
    expect(replay.body).toBe(first.body);
    expect((await h.deps.messages.list(h.threadId)).filter((m) => m.body === "هل يمكن التخفيض؟").length).toBe(1);
  });

  it("الهويّةُ أوّلًا: طلبٌ بلا توقيعٍ يبقى 401 ولو نفدَ الدلو، ولا يستهلكُ رمزًا", async () => {
    const h = await harness({ perCaller: 1 });
    for (let i = 0; i < 5; i += 1) {
      const unsigned = await h.rawInject({
        method: "POST",
        url: h.url,
        headers: { "idempotency-key": key("u"), "content-type": "application/json" },
        payload: { author_role: "customer", body: "x" },
        remoteAddress: PEER,
      });
      expect(unsigned.statusCode).toBe(401);
    }
    expect((await h.post(key("ok"))).statusCode).toBe(201);
    expect((await h.post(key("over"))).statusCode).toBe(429);
    const unsignedAfter = await h.rawInject({
      method: "POST",
      url: h.url,
      headers: { "idempotency-key": key("u2"), "content-type": "application/json" },
      payload: { author_role: "customer", body: "x" },
      remoteAddress: PEER,
    });
    expect(unsignedAfter.statusCode).toBe(401);
  });

  it("صلاحيّةٌ ناقصةٌ تبقى 403 لا 429", async () => {
    const h = await harness({ perCaller: 1 });
    expect((await h.post(key("ok"))).statusCode).toBe(201);
    const forbidden = await h.rawInject({
      method: "POST",
      url: h.url,
      headers: {
        ...serviceAuthHeaders({
          serviceName: "customer-bot",
          audience: NEGOTIATIONS_SERVICE_AUDIENCE,
          method: "POST",
          path: h.url,
          keys: h.keys,
          now: new Date(),
          scopes: ["negotiations:message:read"],
        }),
        "idempotency-key": key("f"),
        "content-type": "application/json",
      },
      payload: { author_role: "customer", body: "x" },
      remoteAddress: PEER,
    });
    expect(forbidden.statusCode).toBe(403);
  });

  it("ضمنَ الحدّ: Idempotency-Key المفقودُ يبقى 400 كما كان", async () => {
    const h = await harness({ perCaller: 5 });
    const missing = await h.app.inject({
      method: "POST",
      url: h.url,
      headers: { "content-type": "application/json" },
      payload: { author_role: "customer", body: "x" },
      remoteAddress: PEER,
    });
    expect(missing.statusCode).toBe(400);
    expect((missing.json() as { error: { code: string } }).error.code).toBe("NEGOTIATION_IDEMPOTENCY_KEY_REQUIRED");
  });

  it("عزلُ المفاتيح: مستخدمٌ استنفدَ دلوَه لا يحجبُ مستخدمًا آخرَ ولا المساراتِ الأخرى", async () => {
    const h = await harness({ perActor: 2, perCaller: 50 });
    expect((await h.postAs("WS-2000000001", key("a1"))).statusCode).toBe(201);
    expect((await h.postAs("WS-2000000001", key("a2"))).statusCode).toBe(201);
    expect((await h.postAs("WS-2000000001", key("a3"))).statusCode).toBe(429);
    expect((await h.postAs("WS-2000000002", key("b1"))).statusCode).toBe(201);
    const read = await h.app.inject({ method: "GET", url: h.url, remoteAddress: PEER });
    expect(read.statusCode).toBe(200);
  });

  it("التزامن: طلباتٌ متوازيةٌ فوقَ السعةِ تُنشئُ السعةَ بالضبط", async () => {
    const h = await harness({ perCaller: 3 });
    const before = await h.count();
    const results = await Promise.all(Array.from({ length: 10 }, (_, i) => h.post(key(`p${i}`))));
    const codes = results.map((r) => r.statusCode);
    expect(codes.filter((c) => c === 201).length).toBe(3);
    expect(codes.filter((c) => c === 429).length).toBe(7);
    expect(await h.count()).toBe(before + 3);
  });

  it("لا مسارَ بديل: الشرطةُ المائلةُ الأخيرةُ والتركيبُ الافتراضيُّ مقيَّدان", async () => {
    const h = await harness({ perCaller: 1 });
    expect((await h.post(key("s1"))).statusCode).toBe(201);
    const slash = await h.post(key("s2"), { url: `${h.url}/` });
    expect([404, 429]).toContain(slash.statusCode);
    expect(slash.statusCode).not.toBe(201);

    // التركيبُ بلا دلاءٍ مُمرَّرة: السياسةُ الافتراضيّةُ مفروضة (20 لكلِّ مستخدم، 600 لمنادٍ بلا مستخدم).
    const deps = makeDeps();
    const built = buildSignedNegotiationApp({ runner: createDirectNegotiationRunner(deps) });
    const opened = await built.app.inject({
      method: "POST",
      url: "/negotiations",
      headers: { "idempotency-key": key("o"), "content-type": "application/json" },
      payload: openInput(),
    });
    const url = `/negotiations/${(opened.json() as { id: string }).id}/messages`;
    const codes: number[] = [];
    for (let i = 0; i < 21; i += 1) {
      const r = await built.rawInject({
        method: "POST",
        url,
        headers: {
          ...serviceAuthHeaders({
            serviceName: "customer-bot",
            audience: NEGOTIATIONS_SERVICE_AUDIENCE,
            method: "POST",
            path: url,
            keys: built.keys,
            now: new Date(),
            scopes: ALL_NEGOTIATIONS_SCOPES,
            onBehalfOfPublicId: "WS-2000000001",
          }),
          "idempotency-key": key(`d${i}`),
          "content-type": "application/json",
        },
        payload: { author_role: "customer", body: `رسالة ${i}` },
      });
      codes.push(r.statusCode);
    }
    expect(codes.slice(0, 20).every((c) => c === 201)).toBe(true);
    expect(codes[20]).toBe(429);
  });

  it("الفشلُ مغلق: دلوٌ يرمي خطأً لا يمرّرُ الطلبَ ولا يكتب", async () => {
    const throwing: KeyedRateLimiter = {
      take: () => {
        throw new Error("limiter store down");
      },
    };
    const h = await harness({ messages: { perActor: throwing, perCaller: throwing } });
    const before = await h.count();
    const r = await h.post(key("t"));
    expect(r.statusCode).toBe(503);
    expect(r.json().error.code).toBe("NEGOTIATION_UNAVAILABLE");
    expect(await h.count()).toBe(before);
  });

  it("الإقلاعُ يسقطُ بدلاءِ رسائلَ ناقصة", () => {
    expect(() =>
      createNegotiationApp({
        runner: createDirectNegotiationRunner(makeDeps()),
        serviceIdentity: { keys: createTestKeyRegistry(), replayGuard: undefined as never },
        messageWriteRateLimiters: { perActor: undefined, perCaller: undefined } as never,
      }),
    ).toThrow(/SERVICE_ROUTE_RATE_LIMITER_REQUIRED/);
  });
});

describe("CLM-0926 · #47 — حدُّ المدخلِ حولَ هويّةِ الخدمة", () => {
  function tightIngress(now: () => Date) {
    return createServiceIngressRateLimiters(now, {
      callerPerPeer: { capacity: 3, refillPerSecond: 1, maxKeys: 100 },
      servicePerCaller: { capacity: 4, refillPerSecond: 1, maxKeys: 100 },
      healthPerPeer: { capacity: 2, refillPerSecond: 1, maxKeys: 100 },
    } as never);
  }

  it("قبلَ التحقّق: بلا توقيعٍ 401 حتى الحدّ ثم 429 مع Retry-After، وXFF المزوَّرُ لا يمنحُ دلوًا جديدًا", async () => {
    const c = clock();
    const built = buildSignedNegotiationApp({
      runner: createDirectNegotiationRunner(makeDeps()),
      ingressRateLimiters: tightIngress(c.now),
    });
    const hit = (xff: string, remoteAddress = PEER) =>
      built.rawInject({ method: "GET", url: "/negotiations?orderPublicId=ORD-1000000001", headers: { "x-forwarded-for": xff }, remoteAddress });
    expect((await hit("198.51.100.1")).statusCode).toBe(401);
    expect((await hit("198.51.100.2")).statusCode).toBe(401);
    expect((await hit("198.51.100.3")).statusCode).toBe(401);
    const over = await hit("198.51.100.4");
    expect(over.statusCode).toBe(429);
    expect(Number(over.headers["retry-after"])).toBeGreaterThanOrEqual(1);
    expect((over.json() as { error: { code: string } }).error.code).toBe("NEGOTIATION_RATE_LIMITED");
    // نظيرٌ آخرُ دلوٌ آخر: الفيضانُ من نظيرٍ لا يحجبُ غيرَه.
    expect((await hit("198.51.100.1", OTHER_PEER)).statusCode).toBe(401);
  });

  it("بعدَ التحقّق: دلوُ serviceName من الرمزِ الموقَّع، ويتخطّى تغييرَ النظير", async () => {
    const c = clock();
    const built = buildSignedNegotiationApp({
      runner: createDirectNegotiationRunner(makeDeps()),
      ingressRateLimiters: createServiceIngressRateLimiters(c.now, {
        callerPerPeer: { capacity: 100, refillPerSecond: 1, maxKeys: 100 },
        servicePerCaller: { capacity: 2, refillPerSecond: 1, maxKeys: 100 },
        healthPerPeer: { capacity: 100, refillPerSecond: 1, maxKeys: 100 },
      } as never),
    });
    const get = (remoteAddress: string) =>
      built.app.inject({ method: "GET", url: "/negotiations?orderPublicId=ORD-1000000001", remoteAddress });
    expect((await get("203.0.113.21")).statusCode).toBe(200);
    expect((await get("203.0.113.22")).statusCode).toBe(200);
    const over = await get("203.0.113.23");
    expect(over.statusCode).toBe(429);
    expect(over.headers["retry-after"]).toBeDefined();
  });

  it("/health مفتوحٌ في دلوٍ مستقلّ: فيضانُه لا يحجبُ المساراتِ المصنَّفة", async () => {
    const c = clock();
    const built = buildSignedNegotiationApp({
      runner: createDirectNegotiationRunner(makeDeps()),
      ingressRateLimiters: tightIngress(c.now),
    });
    const health = () => built.rawInject({ method: "GET", url: "/health", remoteAddress: PEER });
    expect((await health()).statusCode).toBe(200);
    expect((await health()).statusCode).toBe(200);
    expect((await health()).statusCode).toBe(429);
    expect(
      (await built.app.inject({ method: "GET", url: "/negotiations?orderPublicId=ORD-1000000001", remoteAddress: PEER })).statusCode,
    ).toBe(200);
  });

  it("المسارُ المجهولُ يبقى مطالَبًا بهويّةٍ مثبتة (401) ضمنَ الحدّ", async () => {
    const built = buildSignedNegotiationApp({ runner: createDirectNegotiationRunner(makeDeps()) });
    const unknown = await built.rawInject({ method: "GET", url: "/no-such-route", remoteAddress: PEER });
    expect(unknown.statusCode).toBe(401);
  });

  it("الإقلاعُ يسقطُ بحدودِ مدخلٍ ناقصة", () => {
    expect(() =>
      createNegotiationApp({
        runner: createDirectNegotiationRunner(makeDeps()),
        serviceIdentity: { keys: createTestKeyRegistry(), replayGuard: undefined as never },
        ingressRateLimiters: { callerPerPeer: undefined } as never,
      }),
    ).toThrow(/SERVICE_INGRESS_RATE_LIMITER_REQUIRED/);
  });
});
