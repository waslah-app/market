/**
 * CLM-0903 — حدودُ المدخلِ في تركيبِ بوتِ العميل كما يُطلقُهُ `main.ts` (§3.2 · §3.3 · §3.5).
 *
 * كلُّ حالةٍ على `buildAppWithEdge` نفسِها — الدالّةِ التي يُمرِّرُها `main.ts` إلى `runBotApp` —
 * **بلا تمريرِ حدودٍ** من الاختبار: الحدودُ هي ما يضعُهُ التركيبُ افتراضيًّا، بسعاتِ
 * `BOT_INGRESS_RATE_LIMIT_POLICY` الإنتاجيّة. الساعةُ وحدَها مُجمَّدةٌ (`Date`) كي لا يُعبَّأَ
 * الدلوُ أثناءَ الحلقة؛ لا يُحاكى المحدِّدُ ولا الخطّاف.
 * العدُّ لكلِّ نسخةٍ (ذاكرةُ العملية) — لا يُثبتُ هذا الاختبارُ حدًّا مشتركًا بين نسخ.
 */

import { BOT_INGRESS_RATE_LIMIT_POLICY } from "@wasla/bot-runtime";
import { FakeIdentityBootstrap, MockChannelAdapter } from "@wasla/channel-core";
import { WEBHOOK_SECRET_HEADER } from "@wasla/contracts-channel";
import { ServiceAuthKeyRegistry, serviceAuthHeaders } from "@wasla/service-auth";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { buildAppWithEdge } from "../edge.js";
import { CHANNEL_SCOPES, CHANNEL_SERVICE_AUDIENCE } from "../server.js";

const WEBHOOK = "/channel/customer/webhook";
const MESSAGES = "/channel/messages";
const HEALTH = "/health";

const ENV = {
  CUSTOMER_BOT_TOKEN: "1000000001:test-customer-bot-token-not-a-real-one",
  CUSTOMER_BOT_WEBHOOK_SECRET: "customer-bot-test-webhook-secret",
  CUSTOMER_BOT_MINI_APP_URL: "https://apps.wasla.test/customer",
  IDENTITY_SERVICE_URL: "http://identity:8080",
  WASLA_SERVICE_AUTH_KEYS: "test-active:active:bots-test-secret-0123456789abcdef",
  WASLA_SERVICE_AUTH_ACTIVE_KID: "test-active",
  WASLA_SERVICE_TOKEN_REPLAY_MODE: "memory",
};

const TEST_KEYS = new ServiceAuthKeyRegistry({
  keys: [{ kid: "test-active", secret: "bots-test-secret-0123456789abcdef", status: "active" }],
  activeKid: "test-active",
});

function signed(method: string, url: string): Record<string, string> {
  return serviceAuthHeaders({
    serviceName: "customer-bot",
    audience: CHANNEL_SERVICE_AUDIENCE,
    method,
    path: url,
    keys: TEST_KEYS,
    scopes: Object.values(CHANNEL_SCOPES),
    now: new Date(),
  });
}

function build() {
  const { app } = buildAppWithEdge({
    env: ENV,
    channel: new MockChannelAdapter(),
    identity: new FakeIdentityBootstrap(),
    logger: false,
  });
  return app;
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"], now: new Date("2026-12-30T00:00:00Z") });
});
afterEach(() => {
  vi.useRealTimers();
});

describe("حدُّ الويب هوك قبلَ السرِّ والتحليل (§3.2)", () => {
  const CAPACITY = BOT_INGRESS_RATE_LIMIT_POLICY.webhookPerPeer.capacity;

  it("N+1 طلبًا بسرٍّ خاطئٍ من نظيرٍ واحدٍ ⇒ 401 ثم 429، وانتحالُ XFF لا يُغيّرُ المفتاح", async () => {
    const app = build();
    for (let i = 0; i < CAPACITY; i++) {
      const res = await app.inject({
        method: "POST",
        url: WEBHOOK,
        headers: { [WEBHOOK_SECRET_HEADER]: "wrong", "x-forwarded-for": `198.51.100.${i % 250}` },
        payload: { update_id: i },
        remoteAddress: "203.0.113.7",
      });
      expect(res.statusCode).toBe(401);
    }
    const over = await app.inject({
      method: "POST",
      url: WEBHOOK,
      headers: { [WEBHOOK_SECRET_HEADER]: "wrong", "x-forwarded-for": "198.51.100.251" },
      payload: { update_id: 0 },
      remoteAddress: "203.0.113.7",
    });
    expect(over.statusCode).toBe(429);
    expect(over.json().code).toBe("CHANNEL_RATE_LIMITED");
    expect(Number(over.headers["retry-after"])).toBeGreaterThan(0);
    const other = await app.inject({
      method: "POST",
      url: WEBHOOK,
      headers: { [WEBHOOK_SECRET_HEADER]: "wrong" },
      payload: { update_id: 0 },
      remoteAddress: "203.0.113.8",
    });
    expect(other.statusCode).toBe(401);
  });

  it("سرٌّ خاطئٌ بجسمٍ مشوَّه ⇒ 401 (السرُّ قبلَ التحليل)، وجسمٌ فوقَ الحدّ ⇒ 413 لا 503", async () => {
    const app = build();
    const bad = await app.inject({
      method: "POST",
      url: WEBHOOK,
      headers: { [WEBHOOK_SECRET_HEADER]: "wrong", "content-type": "application/json" },
      payload: "{not json",
      remoteAddress: "203.0.113.9",
    });
    expect(bad.statusCode).toBe(401);
    const big = await app.inject({
      method: "POST",
      url: WEBHOOK,
      headers: { [WEBHOOK_SECRET_HEADER]: ENV.CUSTOMER_BOT_WEBHOOK_SECRET, "content-type": "application/json" },
      payload: JSON.stringify({ pad: "x".repeat(1_100_000) }),
      remoteAddress: "203.0.113.9",
    });
    expect(big.statusCode).toBe(413);
    expect(big.json().code).toBe("CHANNEL_PAYLOAD_TOO_LARGE");
  });
});

describe("حدُّ المساراتِ الداخليّةِ قبلَ رمزِ الخدمةِ وبعدَه (§3.3)", () => {
  it("N+1 طلبًا بلا رمزٍ من نظيرٍ واحدٍ إلى /channel/messages ⇒ 401 ثم 429", async () => {
    const app = build();
    const CAPACITY = BOT_INGRESS_RATE_LIMIT_POLICY.internalPerPeer.capacity;
    for (let i = 0; i < CAPACITY; i++) {
      const res = await app.inject({ method: "POST", url: MESSAGES, payload: {}, remoteAddress: "203.0.113.20" });
      expect(res.statusCode).toBe(401);
    }
    const over = await app.inject({ method: "POST", url: MESSAGES, payload: {}, remoteAddress: "203.0.113.20" });
    expect(over.statusCode).toBe(429);
    expect(over.json().code).toBe("CHANNEL_RATE_LIMITED");
  });

  it("N+1 طلبًا موقَّعًا من خدمةٍ واحدةٍ عبرَ نظراءَ متعدّدين ⇒ 429 بمفتاحِ الخدمة", async () => {
    const app = build();
    const CAPACITY = BOT_INGRESS_RATE_LIMIT_POLICY.servicePerCaller.capacity;
    const peer = (i: number) => `192.0.2.${i % 200}`;
    for (let i = 0; i < CAPACITY; i++) {
      const res = await app.inject({
        method: "POST",
        url: MESSAGES,
        headers: signed("POST", MESSAGES),
        payload: {},
        remoteAddress: peer(i),
      });
      // موقَّعٌ صالحٌ يبلغُ التحقّقَ من الجسم (400) — فالحدُّ التالي حدُّ الخدمةِ لا 401.
      expect(res.statusCode).toBe(400);
    }
    const over = await app.inject({
      method: "POST",
      url: MESSAGES,
      headers: signed("POST", MESSAGES),
      payload: {},
      remoteAddress: "192.0.2.250",
    });
    expect(over.statusCode).toBe(429);
    expect(over.json().code).toBe("CHANNEL_RATE_LIMITED");
  });
});

describe("حدُّ الصحّة (§3.5)", () => {
  it("N+1 طلبًا من نظيرٍ واحدٍ إلى /health ⇒ 200 ثم 429، ونظيرٌ آخرُ لا يتأثّر", async () => {
    const app = build();
    const CAPACITY = BOT_INGRESS_RATE_LIMIT_POLICY.healthPerPeer.capacity;
    for (let i = 0; i < CAPACITY; i++) {
      const res = await app.inject({ method: "GET", url: HEALTH, remoteAddress: "203.0.113.30" });
      expect(res.statusCode).toBe(200);
    }
    const over = await app.inject({ method: "GET", url: HEALTH, remoteAddress: "203.0.113.30" });
    expect(over.statusCode).toBe(429);
    const other = await app.inject({ method: "GET", url: HEALTH, remoteAddress: "203.0.113.31" });
    expect(other.statusCode).toBe(200);
  });
});
