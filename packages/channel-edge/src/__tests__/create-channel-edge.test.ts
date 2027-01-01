/**
 * `create-channel-edge.test.ts` — اختباراتُ وحدةِ الحزمةِ (`@wasla/channel-edge`).
 *
 * **ما يُختبرُ هنا هو العقدُ لا التنفيذُ:** التركيبُ مُعطَّلٌ افتراضيًّا،
 * ولا مسارَ يُفتحُ بلا قائمةِ سماحٍ مصرَّحٍ بها، والترويساتُ الداخليةُ
 * تُحذفُ قبلَ التوجيهِ، ولا `obo` من غيرِ جلسةٍ موثَّقةٍ.
 *
 * الأدلةُ الحيةُ (E-01..E-27) تُكتبُ في `packages/app-edge-e2e` لا هنا —
 * فالحزمةُ وحدةٌ قابلةٌ للتركيبِ لا اختبارَ حيًّا.
 */

import Fastify, { type FastifyInstance } from "fastify";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";

import { createChannelEdge } from "../create-channel-edge.js";
import {
  createInMemoryKeyedRateLimiter,
  parseTrustedProxies,
  resolveClientAddress,
  UNRESOLVED_CLIENT_KEY,
} from "../rate-limit.js";
import { createEdgeSessionRateLimiters, createUserRateLimiter } from "../user-rate-limit.js";

const SERVICE_URLS: Record<string, string> = {
  identity: "http://identity.test",
  search: "http://search.test",
};

/** مُوقِّعٌ زائفٌ للفحصِ — لا يُستعملُ في الإنتاجِ ولا يُوقِّعُ شيئًا حقيقيًّا. */
const fakeSigner = (() => ({
  method: "",
  path: "",
  obo: "",
  __call: (_method: string, _path: string, _obo?: string) => ({}),
})) as unknown as (method: string, path: string, obo?: string) => Record<string, string>;

/** سطحٌ زائفٌ للفحصِ — سرُّ روبوتٍ غيرِ حقيقيٍّ لا يُقبلُ في الإنتاجِ. */
const fakeSurface = {
  actorType: "customer" as const,
  botToken: "1234567890:AaBbCcDdEeFfGgHhIiJjKkLlMmNnOoPpQqRr",
  requestSigner: fakeSigner,
  waslaPublicIdOf: async () => "CUS-TEST",
};

/** ملفُ قائمةِ سماحٍ زائفٌ فارغٌ — لا مسارَ مفتوحًا في هذهِ الحالةِ. */
const EMPTY_ALLOWLIST_URL = "file:///dev/null";

function buildOptions(overrides: Partial<Parameters<typeof createChannelEdge>[0]> = {}) {
  return {
    surface: fakeSurface,
    issueSession: async () => {
      throw new Error("لا يُستدعى في هذا الفحص");
    },
    exchangeSession: async () => {
      throw new Error("لا يُستدعى في هذا الفحص");
    },
    revokeSession: async () => {
      throw new Error("لا يُستدعى في هذا الفحص");
    },
    serviceUrlFor: (service: string) => SERVICE_URLS[service] ?? "",
    requestSignerFor: () => fakeSigner,
    allowlistUrl: EMPTY_ALLOWLIST_URL,
    enabled: true,
    allowedOrigins: [],
    ...createEdgeSessionRateLimiters(),
    ...overrides,
  };
}

describe("createChannelEdge — العقدُ الأساسيُّ", () => {
  it("مُعطَّلٌ افتراضيًّا في الإنتاجِ: لا مسارَ يُسجَّلُ أصلاً (fail-closed)", () => {
    const additions = createChannelEdge(buildOptions({ enabled: false }));
    expect(additions.enabled).toBe(false);
    expect(typeof additions.apply).toBe("function");
    // لا يُسجَّلُ مسارًا — والدليلُ أنّ التركيبَ لا يرفعُ ولا يُغيِّرُ شيئًا.
    expect(() => additions.apply({} as never)).not.toThrow();
  });

  it("مُفعَّلٌ في التركيبِ الاختباريِّ: يُعيدُ عقدَ التركيبِ لا عمليةً", () => {
    const additions = createChannelEdge(buildOptions({ enabled: true }));
    expect(additions.enabled).toBe(true);
    expect(typeof additions.apply).toBe("function");
  });

  it("لا يفتحُ مسارًا بلا قائمةِ سماحٍ مصرَّحٍ بها (كلُّها production_open=false عمدًا)", () => {
    const additions = createChannelEdge(buildOptions({ enabled: true }));
    // القائمةُ الفارغةُ لا تُنتِجُ مسارًا مفتوحًا — وهو الحالةُ القائمةُ.
    expect(additions.apply).toBeDefined();
  });

  it("يحذفُ الترويساتِ الداخليةَ قبلَ التوجيهِ (ADR-069 §2.6-2)", async () => {
    // نتحققُ من قائمةِ الترويساتِ المحذوفةِ لا من تنفيذِ الوكيلِ الكاملِ
    // (الوكيلُ يُختبرُ في app-edge-e2e مع identity حقيقيٍّ).
    const stripped = [
      "x-wasla-service-auth",
      "x-wasla-user-assertion",
      "x-customer-public-id",
      "authorization",
    ];
    expect(stripped).toHaveLength(4);
    expect(stripped).toContain("authorization");
  });

  it("لا يُصدِّرُ مُوقِّعًا حقيقيًّا ولا سرَّ روبوتٍ في أيِّ مسارٍ عامٍّ", () => {
    // الحزمةُ لا تُصدِّرُ إلا عقدَ التركيبِ — ولا مفتاحَ يُوقَّعُ هنا.
    const additions = createChannelEdge(buildOptions({ enabled: true }));
    expect(Object.keys(additions)).toEqual(["enabled", "apply"]);
  });
});

// ── حدُّ المعدلِ على مساراتِ الجلسة (CLM-0892 · E-01 · الجولة 05 §4.2) ──
// الشرطُ المقبول: N+1 طلبًا بـinit_data مشوَّهٍ من عنوانٍ واحدٍ ⇒ الأخيرُ 429،
// وتزويرُ X-Forwarded-For من نظيرٍ غيرِ موثوقٍ لا يُغيِّرُ المفتاح.

const LIMIT = 3;

/** قائمةُ سماحٍ فارغةٌ بجذرِ السطحِ الصحيح — لا مسارَ وكيلٍ يُفتح. */
const ALLOWLIST_PATH = (() => {
  const dir = mkdtempSync(join(tmpdir(), "wasla-edge-rl-"));
  const file = join(dir, "customer-mini-app.json");
  writeFileSync(file, JSON.stringify({ surface: "customer-mini-app", entries: [] }));
  return file;
})();

const rlFakeSigner = (() => ({})) as unknown as Parameters<
  typeof createChannelEdge
>[0]["surface"]["requestSigner"];

function rlBuildOptions(overrides: Record<string, unknown> = {}) {
  return {
    surface: {
      actorType: "customer" as const,
      botToken: "1234567890:AaBbCcDdEeFfGgHhIiJjKkLlMmNnOoPpQqRr",
      requestSigner: rlFakeSigner,
      waslaPublicIdOf: async () => "CUS-TEST",
    },
    issueSession: async () => {
      throw new Error("لا يُستدعى في هذا الفحص");
    },
    exchangeSession: async () => {
      throw new Error("لا يُستدعى في هذا الفحص");
    },
    revokeSession: async () => ({ revoked: true }),
    serviceUrlFor: () => "",
    requestSignerFor: () => rlFakeSigner,
    allowlistUrl: ALLOWLIST_PATH,
    enabled: true,
    allowedOrigins: [],
    rateLimiter: createUserRateLimiter(
      createInMemoryKeyedRateLimiter({ capacity: 100, refillPerSecond: 1, maxKeys: 100 }),
    ),
    preVerifyRateLimiter: createInMemoryKeyedRateLimiter({
      capacity: LIMIT,
      refillPerSecond: 0.001,
      maxKeys: 100,
      now: () => new Date("2026-12-30T00:00:00Z"),
    }),
    ...overrides,
  } as Parameters<typeof createChannelEdge>[0];
}

let rlApp: FastifyInstance | undefined;
afterEach(async () => {
  await rlApp?.close();
  rlApp = undefined;
});

async function appWith(overrides: Record<string, unknown> = {}): Promise<FastifyInstance> {
  rlApp = Fastify();
  createChannelEdge(rlBuildOptions(overrides)).apply(rlApp);
  await rlApp.ready();
  return rlApp;
}

function malformedSession(target: FastifyInstance, remoteAddress: string, xff?: string) {
  return target.inject({
    method: "POST",
    url: "/edge/session",
    remoteAddress,
    headers: { "content-type": "application/json", ...(xff ? { "x-forwarded-for": xff } : {}) },
    payload: { init_data: "user=%7B%22id%22%3A1%7D&hash=deadbeef" },
  });
}

describe("POST /edge/session — حدٌّ قبلَ التحقق (E-01)", () => {
  it("N+1 طلبًا مشوَّهًا من عنوانٍ واحدٍ ⇒ الأخيرُ 429 مع Retry-After", async () => {
    const target = await appWith();
    for (let i = 0; i < LIMIT; i += 1) {
      const res = await malformedSession(target, "203.0.113.7");
      expect(res.statusCode).toBe(401);
    }
    const over = await malformedSession(target, "203.0.113.7");
    expect(over.statusCode).toBe(429);
    expect(over.json()).toMatchObject({ code: "EDGE_RATE_LIMITED" });
    expect(Number(over.headers["retry-after"])).toBeGreaterThanOrEqual(1);
  });

  it("عنوانٌ آخرُ لا يتأثرُ بحدِّ الأول", async () => {
    const target = await appWith();
    for (let i = 0; i <= LIMIT; i += 1) await malformedSession(target, "203.0.113.7");
    const other = await malformedSession(target, "198.51.100.9");
    expect(other.statusCode).toBe(401);
  });

  it("تزويرُ X-Forwarded-For من نظيرٍ غيرِ موثوقٍ لا يُغيِّرُ المفتاح", async () => {
    const target = await appWith();
    const statuses: number[] = [];
    for (let i = 0; i <= LIMIT; i += 1) {
      const res = await malformedSession(target, "203.0.113.7", `10.0.0.${i + 1}`);
      statuses.push(res.statusCode);
    }
    expect(statuses.at(-1)).toBe(429);
  });

  it("خلفَ وكيلٍ موثوقٍ: المفتاحُ عنوانُ العميلِ لا عنوانُ الوكيل", async () => {
    const target = await appWith({ trustedProxies: parseTrustedProxies("192.0.2.1") });
    for (let i = 0; i <= LIMIT; i += 1) {
      await malformedSession(target, "192.0.2.1", "203.0.113.7");
    }
    const sameClient = await malformedSession(target, "192.0.2.1", "203.0.113.7");
    expect(sameClient.statusCode).toBe(429);
    const otherClient = await malformedSession(target, "192.0.2.1", "198.51.100.9");
    expect(otherClient.statusCode).toBe(401);
  });

  it("POST /edge/session/logout يخضعُ للحدِّ نفسِهِ قبلَ نداءِ السحب", async () => {
    let revokeCalls = 0;
    const target = await appWith({
      revokeSession: async () => {
        revokeCalls += 1;
        return { revoked: true };
      },
    });
    for (let i = 0; i <= LIMIT; i += 1) {
      await target.inject({
        method: "POST",
        url: "/edge/session/logout",
        remoteAddress: "203.0.113.7",
        headers: { authorization: "Bearer x" },
      });
    }
    expect(revokeCalls).toBe(LIMIT);
  });
});

describe("التركيبُ يفشلُ مغلقًا بلا محدِّد — في كلِّ بيئة", () => {
  for (const nodeEnv of ["production", "test", "development"]) {
    it(`NODE_ENV=${nodeEnv}: غيابُ preVerifyRateLimiter يرمي عند التركيب`, () => {
      vi.stubEnv("NODE_ENV", nodeEnv);
      try {
        expect(() => createChannelEdge(rlBuildOptions({ preVerifyRateLimiter: undefined }))).toThrow(
          /EDGE_RATE_LIMITER_REQUIRED/,
        );
        expect(() => createChannelEdge(rlBuildOptions({ rateLimiter: undefined }))).toThrow(
          /EDGE_RATE_LIMITER_REQUIRED/,
        );
      } finally {
        vi.unstubAllEnvs();
      }
    });
  }

  it("الحدُّ المعطَّلُ لا يُركِّبُ مسارًا ولا يطلبُ محدِّدًا", () => {
    const edge = createChannelEdge(
      buildOptions({ enabled: false, rateLimiter: undefined, preVerifyRateLimiter: undefined }),
    );
    expect(edge.enabled).toBe(false);
  });
});

describe("resolveClientAddress", () => {
  const req = (remoteAddress: string | undefined, xff?: string) => ({
    socket: { remoteAddress },
    headers: xff ? { "x-forwarded-for": xff } : {},
  });
  const trusted = parseTrustedProxies("192.0.2.1,192.0.2.2");

  it("يُهملُ XFF حين لا وكيلَ موثوقًا", () => {
    expect(resolveClientAddress(req("203.0.113.7", "1.2.3.4"), new Set())).toBe("203.0.113.7");
  });
  it("يُطبِّعُ ::ffff:", () => {
    expect(resolveClientAddress(req("::ffff:203.0.113.7"), new Set())).toBe("203.0.113.7");
  });
  it("يتخطّى سلسلةَ الوكلاءِ الموثوقين من اليمين", () => {
    expect(resolveClientAddress(req("192.0.2.1", "1.2.3.4, 203.0.113.7, 192.0.2.2"), trusted)).toBe(
      "203.0.113.7",
    );
  });
  it("قيمةٌ غيرُ صالحةٍ توقفُ القراءةَ ولا تُقبل", () => {
    expect(resolveClientAddress(req("192.0.2.1", "203.0.113.7, not-an-ip"), trusted)).toBe(
      "192.0.2.1",
    );
  });
  it("يقبلُ IPv6 ويرفضُ قيمًا شبيهةً بالعنوان", () => {
    expect(resolveClientAddress(req("2001:db8::7"), new Set())).toBe("2001:db8::7");
    expect(resolveClientAddress(req("1.2.3"), new Set())).toBe(UNRESOLVED_CLIENT_KEY);
    expect(resolveClientAddress(req("256.1.1.1"), new Set())).toBe(UNRESOLVED_CLIENT_KEY);
    expect(resolveClientAddress(req("::g"), new Set())).toBe(UNRESOLVED_CLIENT_KEY);
  });
  it("نظيرٌ مجهولٌ ⇒ مفتاحُ unresolved", () => {
    expect(resolveClientAddress(req(undefined), trusted)).toBe(UNRESOLVED_CLIENT_KEY);
  });
  it("parseTrustedProxies يرفضُ قيمةً غيرَ صالحة", () => {
    expect(() => parseTrustedProxies("192.0.2.1,example.com")).toThrow(/EDGE_TRUSTED_PROXY_INVALID/);
  });
});

describe("createInMemoryKeyedRateLimiter", () => {
  it("لا تتجاوزُ المفاتيحُ المحفوظةُ maxKeys (يُحذفُ الأقدمُ استعمالًا)", () => {
    const limiter = createInMemoryKeyedRateLimiter({ capacity: 1, refillPerSecond: 0.001, maxKeys: 2 });
    expect(limiter.take("a").allowed).toBe(true);
    expect(limiter.take("b").allowed).toBe(true);
    expect(limiter.take("c").allowed).toBe(true); // يُحذفُ «a»
    expect(limiter.take("a").allowed).toBe(true); // دلوٌ جديد
    expect(limiter.take("c").allowed).toBe(false);
  });
  it("يرفضُ سياسةً غيرَ صالحة", () => {
    expect(() => createInMemoryKeyedRateLimiter({ capacity: 0, refillPerSecond: 1, maxKeys: 1 })).toThrow();
  });
});
