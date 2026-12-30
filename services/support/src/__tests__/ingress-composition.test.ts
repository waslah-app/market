/**
 * CLM-0904 — حدودُ مدخلِ خدمةِ الدعم كما يُطلقُها `src/http/server.ts` (M1-08).
 *
 * كلُّ حالةٍ على `createSupportApp` نفسِها — الدالّةِ التي يناديها `server.ts` — **بلا تمريرِ حدودٍ**
 * من الاختبار: الحدودُ ما يضعُهُ التركيبُ افتراضيًّا بسعاتِ `SERVICE_INGRESS_RATE_LIMIT_POLICY`.
 * وهويّةُ الخدمةِ مُفعَّلةٌ كما في `server.ts` (مفاتيحُ وحارسُ إعادة). الساعةُ وحدَها مُجمَّدةٌ
 * (`Date`) كي لا يُعبَّأَ الدلوُ أثناءَ الحلقة؛ لا يُحاكى المحدِّدُ ولا الخطّاف.
 * العدُّ لكلِّ نسخةٍ (ذاكرةُ العملية) — لا يُثبتُ هذا الاختبارُ حدًّا مشتركًا بين نسخ.
 */

import {
  InMemoryServiceTokenReplayGuard,
  ServiceAuthKeyRegistry,
  serviceAuthHeaders,
} from "@wasla/service-auth";
import { SERVICE_INGRESS_RATE_LIMIT_POLICY } from "@wasla/service-auth/ingress-rate-limit";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { createSupportApp } from "../http/app.js";
import { SUPPORT_SCOPES, SUPPORT_SERVICE_AUDIENCE } from "../http/service-identity.js";
import { InMemoryReputationBridge } from "../infrastructure/reputation-bridge.js";
import {
  InMemorySupportEventPublisher,
  InMemorySupportTicketStore,
} from "../infrastructure/in-memory.js";

const PROTECTED = "/support/tickets/T-1/escalate";
const HEALTH = "/health";
const SECRET = "ingress-test-secret-0123456789abcdef";

const KEYS = new ServiceAuthKeyRegistry({
  keys: [{ kid: "test-active", secret: SECRET, status: "active" }],
  activeKid: "test-active",
});

function signed(serviceName: string): Record<string, string> {
  return serviceAuthHeaders({
    serviceName,
    audience: SUPPORT_SERVICE_AUDIENCE,
    method: "POST",
    path: PROTECTED,
    keys: KEYS,
    scopes: Object.values(SUPPORT_SCOPES),
    now: new Date(),
  });
}

function build() {
  const serviceIdentity = { keys: KEYS, replayGuard: new InMemoryServiceTokenReplayGuard() };
  return createSupportApp({
    store: new InMemorySupportTicketStore(),
    publisher: new InMemorySupportEventPublisher(),
    reputationBridge: new InMemoryReputationBridge(),
    serviceIdentity,
  });
}

const RATE_LIMITED = (body: unknown): string | undefined => (body as { error?: { code?: string } }).error?.code;

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"], now: new Date("2026-12-30T00:00:00Z") });
});
afterEach(() => {
  vi.useRealTimers();
});

describe("حدُّ النظيرِ قبلَ هويّةِ الخدمة", () => {
  it("N+1 طلبًا بلا رمزٍ من نظيرٍ واحدٍ ⇒ 401 ثم 429، وانتحالُ XFF لا يُغيّرُ المفتاح، ونظيرٌ آخرُ لا يتأثّر", async () => {
    const app = build();
    const CAPACITY = SERVICE_INGRESS_RATE_LIMIT_POLICY.callerPerPeer.capacity;
    for (let i = 0; i < CAPACITY; i++) {
      const res = await app.inject({
        method: "POST",
        url: PROTECTED,
        headers: { "x-forwarded-for": `198.51.100.${i % 250}` },
        payload: {},
        remoteAddress: "203.0.113.7",
      });
      expect(res.statusCode).toBe(401);
    }
    const over = await app.inject({
      method: "POST",
      url: PROTECTED,
      headers: { "x-forwarded-for": "198.51.100.251" },
      payload: {},
      remoteAddress: "203.0.113.7",
    });
    expect(over.statusCode).toBe(429);
    expect(RATE_LIMITED(over.json())).toBe("RATE_LIMITED");
    expect(Number(over.headers["retry-after"])).toBeGreaterThan(0);
    const other = await app.inject({ method: "POST", url: PROTECTED, payload: {}, remoteAddress: "203.0.113.8" });
    expect(other.statusCode).toBe(401);
  });
});

describe("حدُّ serviceName بعدَ هويّةِ الخدمة", () => {
  it("N+1 طلبًا موقَّعًا من خدمةٍ واحدةٍ عبرَ نظراءَ متعدّدين ⇒ 400 ثم 429، وخدمةٌ أخرى لا تتأثّر", async () => {
    const app = build();
    const CAPACITY = SERVICE_INGRESS_RATE_LIMIT_POLICY.servicePerCaller.capacity;
    const peer = (i: number) => `192.0.2.${i % 200}`;
    for (let i = 0; i < CAPACITY; i++) {
      const res = await app.inject({
        method: "POST",
        url: PROTECTED,
        headers: signed("admin-portal"),
        payload: {},
        remoteAddress: peer(i),
      });
      // موقَّعٌ صالحٌ يبلغُ التحقّقَ من الجسم — فالحدُّ التالي حدُّ الخدمةِ لا 401.
      expect(res.statusCode).toBe(400);
    }
    const over = await app.inject({
      method: "POST",
      url: PROTECTED,
      headers: signed("admin-portal"),
      payload: {},
      remoteAddress: "192.0.2.250",
    });
    expect(over.statusCode).toBe(429);
    expect(RATE_LIMITED(over.json())).toBe("RATE_LIMITED");
    const another = await app.inject({
      method: "POST",
      url: PROTECTED,
      headers: signed("customer-bot"),
      payload: {},
      remoteAddress: "192.0.2.251",
    });
    expect(another.statusCode).toBe(400);
  });
});

describe("حدُّ الصحّةِ لكلِّ نظير", () => {
  it("N+1 طلبًا من نظيرٍ واحدٍ إلى /health ⇒ 200 ثم 429، ونظيرٌ آخرُ لا يتأثّر", async () => {
    const app = build();
    const CAPACITY = SERVICE_INGRESS_RATE_LIMIT_POLICY.healthPerPeer.capacity;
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
