/**
 * CLM-0901 — تركيبُ الحدِّ في بوتِ السائقِ كما يُطلقُهُ `main.ts`.
 *
 * ثلاثةُ أسئلة، كلُّها على `buildAppWithEdge` نفسِها لا على `createChannelEdge` معزولًا:
 *  1. `main.ts` يُمرِّرُ `buildAppWithEdge` إلى `runBotApp` (هُويّةً لا نصًّا).
 *  2. الحدُّ فوقَ جذرِ النطاق: `buildDriverFlows` يُستدعى (كـCLM-0900 في بوتِ العميل).
 *  3. N+1 طلبًا من عنوانٍ واحدٍ إلى `/edge/session` ⇒ 429 حقيقيّ (لا 503)، ويشتركُ
 *     `/edge/session/logout` في الدلو، وانتحالُ XFF بلا وكيلٍ موثوقٍ لا يُغيّرُ المفتاح.
 * قبلَ CLM-0901: الحالةُ 1 تفشلُ (المدخلُ يُمرِّرُ غلافًا حولَ `buildApp`) والحالةُ 2 تفشلُ (`[]`).
 * العدُّ لكلِّ نسخةٍ (ذاكرةُ العملية) — لا يُثبتُ هذا الاختبارُ حدًّا مشتركًا بين نسخ.
 */

import { FakeIdentityBootstrap, MockChannelAdapter } from "@wasla/channel-core";
import { EDGE_SESSION_RATE_LIMIT_POLICY } from "@wasla/channel-edge";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { buildAppWithEdge } from "../edge.js";
import "../main.js"; // يُنفِّذُ `void runBotApp(BOT, buildAppWithEdge)` عبرَ المحاكاة
// vi.mock مرفوعٌ فوقَ هذه الاستيرادات، فالمحاكاةُ تسبقُ تنفيذَ main.ts.
import { BOT } from "../server.js";

const { captured, flowCalls } = vi.hoisted(() => ({
  captured: [] as { bot: unknown; build: unknown }[],
  flowCalls: [] as string[],
}));
vi.mock("@wasla/bot-runtime", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@wasla/bot-runtime")>();
  return {
    ...actual,
    runBotApp: (bot: unknown, build: unknown) => {
      captured.push({ bot, build });
      return Promise.resolve();
    },
  };
});
vi.mock("../driver-core.js", async (importOriginal) => {
  const actual = await importOriginal<typeof import("../driver-core.js")>();
  return {
    ...actual,
    buildDriverFlows: (env: Parameters<typeof actual.buildDriverFlows>[0]) => {
      flowCalls.push("flows");
      return actual.buildDriverFlows(env);
    },
  };
});


/** بيئةُ تركيبٍ — مفتاحُ اختبارٍ لا يُعرفُ لأيِّ بيئةٍ حقيقيةٍ. */
// رمزٌ بطولٍ مقبولٍ (لا يُعرفُ لأيِّ روبوتٍ حقيقيّ): رمزٌ قصيرٌ خطأُ تهيئةٍ يُرَدُّ 503 قبلَ
// التحقّق، فلا يبلغُ الطلبُ المشوَّهُ مسارَ 401 الذي يقيسُهُ هذا الاختبار.
const ENV = {
  DRIVER_BOT_TOKEN: "1000000001:test-driver-bot-token-not-a-real-one",
  DRIVER_BOT_WEBHOOK_SECRET: "driver-bot-test-webhook-secret",
  DRIVER_BOT_MINI_APP_URL: "https://apps.wasla.test/driver",
  IDENTITY_SERVICE_URL: "http://identity:8080",
  WASLA_SERVICE_AUTH_KEYS: "test-active:active:bots-test-secret-0123456789abcdef",
  WASLA_SERVICE_AUTH_ACTIVE_KID: "test-active",
  WASLA_SERVICE_TOKEN_REPLAY_MODE: "memory",
  WASLA_EDGE_ENABLED: "true",
};

function build(env: Record<string, string | undefined>) {
  const { app } = buildAppWithEdge({
    env,
    channel: new MockChannelAdapter(),
    identity: new FakeIdentityBootstrap(),
    logger: false,
  });
  return app;
}

let savedEnabled: string | undefined;
beforeEach(() => {
  savedEnabled = process.env.WASLA_EDGE_ENABLED;
  delete process.env.WASLA_EDGE_ENABLED;
});
afterEach(() => {
  if (savedEnabled !== undefined) process.env.WASLA_EDGE_ENABLED = savedEnabled;
});

describe("مدخلُ بوتِ السائقِ يُطلقُ تركيبَ الحدّ (CLM-0901)", () => {
  it("main.ts يُمرِّرُ BOT وbuildAppWithEdge إلى runBotApp", () => {
    expect(captured.length).toBe(1);
    expect(captured[0]!.bot).toBe(BOT);
    expect(captured[0]!.build).toBe(buildAppWithEdge);
  });

  it("الحدُّ فوقَ جذرِ النطاق: buildDriverFlows يُستدعى، معطَّلًا ومُمكَّنًا", () => {
    const { WASLA_EDGE_ENABLED: _e, ...disabled } = ENV;
    void _e;
    flowCalls.length = 0;
    build(disabled);
    build(ENV);
    expect(flowCalls).toEqual(["flows", "flows"]);
  });

  it("بلا تمكينٍ من env التركيب: لا مسارَ حدٍّ (401 من حاجزِ هويةِ الخدمةِ) حتى لو ضُبطَ process.env", async () => {
    process.env.WASLA_EDGE_ENABLED = "true";
    try {
      const { WASLA_EDGE_ENABLED: _e, ...disabled } = ENV;
      void _e;
      const res = await build(disabled).inject({ method: "POST", url: "/edge/session", payload: {} });
      expect(res.statusCode).toBe(401);
    } finally {
      delete process.env.WASLA_EDGE_ENABLED;
    }
  });
});

describe("حدُّ المعدلِ قبلَ التحققِ في تركيبِ بوتِ السائق (E-01 · CLM-0901)", () => {
  const CAPACITY = EDGE_SESSION_RATE_LIMIT_POLICY.preVerifyPerAddress.capacity;

  it("N+1 طلبًا مشوَّهًا من عنوانٍ واحدٍ إلى /edge/session ⇒ 429، ويشتركُ /edge/session/logout في الدلو", async () => {
    const app = build(ENV);
    for (let i = 0; i < CAPACITY; i++) {
      const res = await app.inject({
        method: "POST",
        url: "/edge/session",
        payload: { init_data: "malformed" },
        remoteAddress: "203.0.113.7",
        // انتحالُ XFF لا يُغيّرُ المفتاح: trustedProxies فارغٌ في هذا التركيب.
        headers: { "x-forwarded-for": `198.51.100.${i}` },
      });
      // قبلَ الحدّ: رفضٌ دلاليٌّ من التحقّقِ نفسِهِ (401)، لا 503 ولا 429.
      expect(res.statusCode).toBe(401);
    }
    const over = await app.inject({
      method: "POST",
      url: "/edge/session",
      payload: { init_data: "malformed" },
      remoteAddress: "203.0.113.7",
      headers: { "x-forwarded-for": "198.51.100.250" },
    });
    expect(over.statusCode).toBe(429);
    expect(JSON.parse(over.body).code).toBe("EDGE_RATE_LIMITED");
    const logout = await app.inject({
      method: "POST",
      url: "/edge/session/logout",
      payload: {},
      remoteAddress: "203.0.113.7",
    });
    expect(logout.statusCode).toBe(429);
    const other = await app.inject({
      method: "POST",
      url: "/edge/session",
      payload: { init_data: "malformed" },
      remoteAddress: "203.0.113.8",
    });
    expect(other.statusCode).not.toBe(429);
  });
});
