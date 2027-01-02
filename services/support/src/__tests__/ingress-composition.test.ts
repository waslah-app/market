/**
 * CLM-0904 — حدودُ مدخلِ خدمةِ الدعم كما يُطلقُها `src/http/server.ts` (M1-08).
 *
 * كلُّ حالةٍ على `createSupportApp` نفسِها — الدالّةِ التي يناديها `server.ts` — **بلا تمريرِ حدودٍ**
 * من الاختبار: الحدودُ ما يضعُهُ التركيبُ افتراضيًّا بسعاتِ `SERVICE_INGRESS_RATE_LIMIT_POLICY`.
 * وهويّةُ الخدمةِ مُفعَّلةٌ كما في `server.ts` (مفاتيحُ وحارسُ إعادة). الساعةُ وحدَها مُجمَّدةٌ
 * (`Date`) كي لا يُعبَّأَ الدلوُ أثناءَ الحلقة؛ لا يُحاكى المحدِّدُ ولا الخطّاف.
 * العدُّ لكلِّ نسخةٍ (ذاكرةُ العملية) — لا يُثبتُ هذا الاختبارُ حدًّا مشتركًا بين نسخ.
 */

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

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

// ── R10-169-01 (CLM-0920): 429 معلنٌ في العقد، وجسمُه الحيُّ يطابقُ تعريفَه ─────────────────────
const CONTRACT = readFileSync(
  join(dirname(fileURLToPath(import.meta.url)), "..", "..", "contracts", "api.openapi.yml"),
  "utf8",
);

/** كتلُ العمليّات تحتَ `paths:` (مسافتان للمسار، أربعٌ للفعل) — قراءةٌ نصّيّةٌ بلا محلّلِ YAML. */
function operationBlocks(text: string): Array<{ op: string; body: string }> {
  const paths = text.slice(text.indexOf("\npaths:\n"), text.indexOf("\ncomponents:\n") > text.indexOf("\npaths:\n") ? text.indexOf("\ncomponents:\n") : undefined);
  const out: Array<{ op: string; body: string }> = [];
  let path = "";
  let current: { op: string; lines: string[] } | null = null;
  for (const line of paths.split("\n")) {
    const p = /^ {2}(\/\S*):\s*$/.exec(line);
    const m = /^ {4}(get|post|put|patch|delete):\s*$/.exec(line);
    if (p || m || /^\S/.test(line)) {
      if (current) out.push({ op: current.op, body: current.lines.join("\n") });
      current = null;
    }
    if (p) path = p[1]!;
    if (m) current = { op: `${m[1]!.toUpperCase()} ${path}`, lines: [] };
    else if (current) current.lines.push(line);
  }
  if (current) out.push({ op: current.op, body: current.lines.join("\n") });
  return out;
}

/** كتلةُ `components.responses.RateLimited` نصًّا. */
function rateLimitedComponent(text: string): string {
  const start = text.indexOf("\n    RateLimited:\n");
  expect(start, "components.responses.RateLimited مفقود").toBeGreaterThan(-1);
  const rest = text.slice(start + 1).split("\n");
  const lines = [rest[0]!];
  for (const line of rest.slice(1)) {
    if (/^ {0,4}\S/.test(line)) break;
    lines.push(line);
  }
  return lines.join("\n");
}

describe("عقدُ 429 (R10-169-01)", () => {
  it("كلُّ عمليّةٍ في العقدِ تُعلنُ 429 ← RateLimited", () => {
    const ops = operationBlocks(CONTRACT);
    expect(ops.length).toBeGreaterThan(0);
    const missing = ops
      .filter((o) => !/['"]429['"]:\s*\n\s+\$ref: '#\/components\/responses\/RateLimited'/.test(o.body))
      .map((o) => o.op);
    expect(missing).toEqual([]);
  });

  it("جسمُ 429 الحيُّ وترويسةُ Retry-After يطابقانِ RateLimited في العقد", async () => {
    const component = rateLimitedComponent(CONTRACT);
    expect(component).toMatch(/Retry-After:\s*\n(?:.*\n)*?\s+type: integer\s*\n\s+minimum: 1/);
    if (/\$ref: '#\/components\/schemas\//.test(component)) {
      // المخطّطُ مشتركٌ (رمزٌ نصّيٌّ عامّ)، فالرمزُ يُعلنُ في فهرسِ الأخطاء.
      const errors = readFileSync(
        join(dirname(fileURLToPath(import.meta.url)), "..", "..", "contracts", "errors.md"),
        "utf8",
      );
      expect(errors).toMatch(/\| `RATE_LIMITED` \|/);
    } else {
      expect(component).toMatch(/enum: \[RATE_LIMITED\]/);
    }

    const app = build();
    const CAPACITY = SERVICE_INGRESS_RATE_LIMIT_POLICY.callerPerPeer.capacity;
    let over: Awaited<ReturnType<typeof app.inject>> | undefined;
    for (let i = 0; i <= CAPACITY; i++) {
      over = await app.inject({ method: "POST", url: PROTECTED, payload: {}, remoteAddress: "203.0.113.70" });
    }
    expect(over!.statusCode).toBe(429);
    const retryAfter = over!.headers["retry-after"];
    expect(String(retryAfter)).toMatch(/^[1-9][0-9]*$/);

    const body = over!.json() as Record<string, unknown>;
    const envelope = /required: \[error\]/.test(component)
      ? (body.error as Record<string, unknown>)
      : body;
    expect(RATE_LIMITED(body)).toBe("RATE_LIMITED");
    // المفاتيحُ المطلوبةُ في العقدِ موجودةٌ ونصّيّة، ولا مفتاحَ خارجَها.
    const requiredMatch = /\$ref: '#\/components\/schemas\/(\w+)'/.exec(component);
    const requiredLine = requiredMatch
      ? new RegExp(`\\n    ${requiredMatch[1]}:\\n(?:.*\\n)*?\\s+required:\\s*(\\[[^\\]]*\\]|\\n(?:\\s+- \\w+\\n)+)`).exec(CONTRACT)![1]!
      : [...component.matchAll(/required: (\[[^\]]*\])/g)].at(-1)![1]!;
    const required = requiredLine.replace(/[\[\]-]/g, " ").split(/[\s,]+/).filter(Boolean);
    expect(required.length).toBeGreaterThan(0);
    for (const key of required) expect(typeof envelope[key], key).toBe("string");
    expect(Object.keys(envelope).sort()).toEqual([...required].sort());
  });
});
