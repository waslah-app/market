/**
 * CLM-0900 — الحدُّ يُركَّبُ فوقَ جذرِ النطاقِ لا بدلَهُ.
 *
 * `main.ts` يُطلقُ `buildAppWithEdge`. فإن بنى هذا التطبيقَ عبرَ `buildBotApp` المجرّدِ
 * لا عبرَ `buildApp` من `server.ts`، لم يُستدعَ `buildCustomerFlows` أصلًا، فتعملُ العمليةُ
 * الحيّةُ بلا تدفّقاتِ النطاق — العيبُ الذي أصلحَهُ Phase 05 · MR 5/6 عائدًا من بابِ الحدّ.
 * قبلَ الإصلاح: الحالةُ الثانيةُ تفشلُ (`[]` بدلَ `["flows"]`).
 */

import { FakeIdentityBootstrap, MockChannelAdapter } from "@wasla/channel-core";
import { describe, expect, it, vi } from "vitest";

const calls: string[] = [];
vi.mock("../customer-core.js", async (importOriginal) => {
  const actual = await importOriginal<typeof import("../customer-core.js")>();
  return {
    ...actual,
    buildCustomerFlows: (env: Parameters<typeof actual.buildCustomerFlows>[0]) => {
      calls.push("flows");
      return actual.buildCustomerFlows(env);
    },
  };
});

const { buildAppWithEdge } = await import("../edge.js");
const { buildApp } = await import("../server.js");

/** بيئةُ تركيبٍ — مفتاحُ اختبارٍ لا يُعرفُ لأيِّ بيئةٍ حقيقيةٍ. */
const ENV = {
  CUSTOMER_BOT_TOKEN: "token-value",
  CUSTOMER_BOT_WEBHOOK_SECRET: "customer-bot-test-webhook-secret",
  CUSTOMER_BOT_MINI_APP_URL: "https://apps.wasla.test/customer",
  WASLA_SERVICE_AUTH_KEYS: "test-active:active:bots-test-secret-0123456789abcdef",
  WASLA_SERVICE_AUTH_ACTIVE_KID: "test-active",
  WASLA_SERVICE_TOKEN_REPLAY_MODE: "memory",
};

function overrides(env: Record<string, string | undefined>) {
  return { env, channel: new MockChannelAdapter(), identity: new FakeIdentityBootstrap(), logger: false as const };
}

describe("الحدُّ فوقَ جذرِ النطاق (CLM-0900)", () => {
  it("ضابط: buildApp يستدعي جذرَ النطاقِ مرّةً", () => {
    calls.length = 0;
    buildApp(overrides(ENV));
    expect(calls).toEqual(["flows"]);
  });

  it("buildAppWithEdge (ما يُطلقُهُ main.ts) يستدعي جذرَ النطاقِ نفسَهُ — والحدُّ معطَّل", () => {
    calls.length = 0;
    buildAppWithEdge(overrides(ENV));
    expect(calls).toEqual(["flows"]);
  });

  it("buildAppWithEdge يستدعي جذرَ النطاقِ والحدُّ مُمكَّن", async () => {
    calls.length = 0;
    const { app } = buildAppWithEdge(
      overrides({ ...ENV, IDENTITY_SERVICE_URL: "http://identity:8080", WASLA_EDGE_ENABLED: "true" }),
    );
    expect(calls).toEqual(["flows"]);
    const res = await app.inject({ method: "POST", url: "/edge/session", payload: {} });
    expect(res.statusCode).not.toBe(404);
  });
});
