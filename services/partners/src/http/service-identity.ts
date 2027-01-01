/**
 * Service identity for the partners boundary.
 * (ADR-055 §2, ADR-018 §2)
 */

import type { FastifyInstance } from "fastify";
import type { ServiceAuthKeyRegistry, ServiceTokenReplayGuard } from "@wasla/service-auth";
import { registerServiceIdentityOnFastify, type ServiceIdentityRouteConfig } from "@wasla/service-auth/fastify";

export const PARTNERS_SERVICE_AUDIENCE = "partners";

export const PARTNERS_SCOPES = {
  credentialIssue: "partners:credential:issue",
  credentialRead: "partners:credential:read",
  credentialRevoke: "partners:credential:revoke",
  webhookCreate: "partners:webhook:create",
  webhookRead: "partners:webhook:read",
  webhookDelete: "partners:webhook:delete",
  usageRead: "partners:usage:read",
  auditRead: "partners:audit:read",
  lifecycleRead: "partners:lifecycle:read",
  lifecycleSuspend: "partners:lifecycle:suspend",
  lifecycleReinstate: "partners:lifecycle:reinstate",
} as const;

export interface MarketplaceServiceIdentityOptions {
  readonly keys: ServiceAuthKeyRegistry;
  readonly replayGuard: ServiceTokenReplayGuard;
  readonly audience?: string;
  readonly now?: () => Date;
  readonly clockSkewSeconds?: number;
  readonly maxTtlSeconds?: number;
}

export type MarketplaceRouteConfig = ServiceIdentityRouteConfig;

/**
 * CLM-0896: وضعُ الهويّةِ صريحٌ لا مُستنتَج. `"disabled"` للاختباراتِ وحدَها (لا يمرّرُهُ
 * `server.ts`)، وأيُّ كائنٍ ينقصُهُ `keys` أو `replayGuard` يرمي عندَ التركيب — كان قبلَ
 * ذلك يُعطِّلُ الهويّةَ صامتًا. والجذرُ الإنتاجيُّ يقرأُ المفاتيحَ بـ`keyRegistryFromEnv` الذي
 * يرمي عندَ غيابِها، فلا يُقلعُ بلا مصادقة.
 */
export type PartnersServiceIdentity = MarketplaceServiceIdentityOptions | "disabled";

export class PartnersServiceIdentityConfigError extends Error {}

export function registerServiceIdentity(
  app: FastifyInstance,
  options: PartnersServiceIdentity | Partial<MarketplaceServiceIdentityOptions>,
): void {
  // CLM-0444 (RISK-0059): every route is now classified in app.ts (OPEN or scoped).
  // RISK-0059 was a boot failure from registering identity without keys; "disabled" keeps
  // that path for tests, and partial config is now an explicit error instead of a silent skip.
  if (options === "disabled") return;
  if (!options.keys || !options.replayGuard) {
    throw new PartnersServiceIdentityConfigError(
      "هويّةُ خدمةِ الشركاءِ ناقصةٌ (keys وreplayGuard معًا أو \"disabled\" صراحةً) — لا تعطيلَ صامت.",
    );
  }
  registerServiceIdentityOnFastify(app, {
    audience: options.audience ?? PARTNERS_SERVICE_AUDIENCE,
    keys: options.keys,
    replayGuard: options.replayGuard,
    denialBody: (decision, traceId) => ({
      error: { code: decision.code, message: decision.message },
      trace_id: traceId,
    }),
    boundaryLabel: "حد الشركاء",
    ...(options.now ? { now: options.now } : {}),
    ...(options.clockSkewSeconds !== undefined ? { clockSkewSeconds: options.clockSkewSeconds } : {}),
    ...(options.maxTtlSeconds !== undefined ? { maxTtlSeconds: options.maxTtlSeconds } : {}),
  });
}
