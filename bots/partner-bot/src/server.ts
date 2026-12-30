/**
 * Wiring of the partner bot (الشريك) — importable, and with no side effects.
 *
 * Reads PARTNER_BOT_TOKEN, PARTNER_BOT_WEBHOOK_SECRET and PARTNER_BOT_MINI_APP_URL from
 * the environment (docs/02-architecture/CHANNEL_BOTS.md → Configuration) and
 * serves the channel contract on PARTNER_BOT_PORT, default 8085.
 */

import { type BotApp, buildBotApp, type BotRuntimeOverrides, createBotIngressRateLimiters } from "@wasla/bot-runtime";

/** The bot this deployable serves. Nothing else in this package may vary. */
export const BOT = "partner" as const;

// Re-exported for tests: the channel scopes and audience are part of the
// service-identity boundary this root wires.
export { CHANNEL_SCOPES, CHANNEL_SERVICE_AUDIENCE } from "@wasla/bot-runtime";

/**
 * Builds the partner bot without binding a port.
 *
 * This is the seam the tests use, so what they assert is the real composition
 * root and not a re-creation of it.
 */
export function buildApp(overrides?: BotRuntimeOverrides): BotApp {
  // CLM-0903 (§3.2/§3.3/§3.5): حدودُ المدخلِ صريحةٌ في جذرِ التركيب — بمفتاحِ نظيرِ المقبس.
  return buildBotApp(BOT, {
    ...overrides,
    ingressRateLimiters: overrides?.ingressRateLimiters ?? createBotIngressRateLimiters(),
  });
}
