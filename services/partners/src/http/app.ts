/**
 * Partners service — HTTP app factory.
 * (ADR-055 §6)
 */

import Fastify, { type FastifyInstance } from "fastify";
import { ownerPublicIdOf } from "@wasla/auth-sdk";
import { TenantAccessDeniedError, TenantRoleError } from "../domain/tenant-guard.js";
import { registerServiceIdentity, type PartnersServiceIdentity, type MarketplaceRouteConfig, PARTNERS_SCOPES } from "./service-identity.js";
import { revokeCredential } from "../use-cases/revoke-credential.js";
import { suspendTenant } from "../use-cases/suspend-tenant.js";
import { reinstateTenant } from "../use-cases/reinstate-tenant.js";
import { assertTenantMember } from "../domain/tenant-guard.js";
import { STORE_MODERATION_CLAIM, type ModerationAuthorityPort, type StoreStaffPort, type CredentialStore, type WebhookStore, type UsageStore, type AuditStore, type LifecycleStore } from "../ports.js";
import type { FastifyReply, FastifyRequest } from "fastify";

export interface PartnerAppOptions {
  readonly staffPort: StoreStaffPort;
  readonly credentialStore: CredentialStore;
  readonly webhookStore: WebhookStore;
  readonly usageStore: UsageStore;
  readonly auditStore: AuditStore;
  readonly lifecycleStore: LifecycleStore;
  readonly logger?: boolean;
  /** CLM-0896: إلزاميٌّ وصريح — كائنٌ كاملٌ أو `"disabled"` للاختبارات. */
  readonly serviceIdentity: PartnersServiceIdentity;
  /** CLM-0896: غيابُهُ يرفضُ التعليقَ وإعادةَ التنشيطِ للجميع (فشلٌ مغلق). */
  readonly moderationAuthority?: ModerationAuthorityPort;
}

const FORBIDDEN = { error: { code: "AUTHZ_FORBIDDEN", message: "الصلاحيّةُ المطلوبةُ غيرُ ممنوحة." } } as const;

/**
 * CLM-0896: الفاعلُ هو `obo` في رمزِ الخدمةِ الموقَّعِ (`request.serviceCaller`) وحدَه.
 * ترويسةُ `x-wasla-principal` لا تُقرأُ أبدًا: أيُّ منادٍ يملكُ الصلاحيّةَ كان يكتبُ فيها من يشاء.
 */
function signedActor(request: FastifyRequest): string | undefined {
  const caller = request.serviceCaller;
  const obo = caller === undefined ? undefined : ownerPublicIdOf(caller);
  return typeof obo === "string" && obo.trim() !== "" ? obo : undefined;
}

function denyWithoutActor(reply: FastifyReply) {
  return reply.status(403).send(FORBIDDEN);
}

export function createPartnersApp(options: PartnerAppOptions): FastifyInstance {
  const app = Fastify({ logger: options.logger ?? false });

  // Map domain errors to HTTP status codes
  app.setErrorHandler((err, _request, reply) => {
    if (err instanceof TenantAccessDeniedError) {
      return reply.status(403).send({ error: { code: "TENANT_ACCESS_DENIED", message: err.message } });
    }
    if (err instanceof TenantRoleError) {
      return reply.status(403).send({ error: { code: "TENANT_ROLE_DENIED", message: err.message } });
    }
    return reply.send(err);
  });

  registerServiceIdentity(app, options.serviceIdentity);

  const OPEN: MarketplaceRouteConfig = { serviceIdentity: "open" };
  function scoped(...scopes: readonly string[]): MarketplaceRouteConfig {
    return { serviceIdentity: { scopes } };
  }
  /** مسارٌ يمسُّ مَورِدًا يملكُهُ إنسانٌ: الرمزُ يحملُ obo وإلّا 403 عندَ الحدِّ (M1-05B). */
  function onBehalf(...scopes: readonly string[]): MarketplaceRouteConfig {
    return { serviceIdentity: { scopes, beneficiary: "required" } };
  }
  async function holdsModeration(actor: string): Promise<boolean> {
    if (!options.moderationAuthority) return false;
    return options.moderationAuthority.holdsClaim(actor, STORE_MODERATION_CLAIM);
  }

  app.get("/partners/health", { config: OPEN }, async () => ({ status: "ok" }));

  app.get("/partners/ready", { config: OPEN }, async () => {
    try {
      await options.lifecycleStore.get("00000000-0000-0000-0000-000000000000");
      return { status: "ready" };
    } catch {
      return { status: "unavailable" };
    }
  });

  // CLM-0896: الإصدارُ معطَّلٌ حتى يوجدَ مسارُ مصادقةٍ بالمفتاحِ في الإنتاج. قبلَ ذلك كان
  // المسارُ يُصدِرُ مفتاحًا لا يقبلُهُ أيُّ مسارٍ (لا مستدعيَ لـfindByHash) فيُوهِمُ بقدرةٍ غيرِ موجودة.
  // `issueCredential` يبقى مختبَرًا وحدَهُ حتى يُقرَّرَ مسارُ المصادقة.
  app.post("/partners/credentials", { config: onBehalf(PARTNERS_SCOPES.credentialIssue) }, async (_request, reply) => {
    return reply.status(403).send({
      error: { code: "AUTHZ_FORBIDDEN", message: "إصدارُ مفاتيحِ API معطَّلٌ حتى يوجدَ مسارُ مصادقةٍ بالمفتاح." },
    });
  });

  app.get("/partners/credentials", { config: onBehalf(PARTNERS_SCOPES.credentialRead) }, async (request, reply) => {
    const query = request.query as { storeId: string };
    const actor = signedActor(request);
    if (!actor) return denyWithoutActor(reply);
    // CLM-0896: كان يُعيدُ 200 بجسمٍ يقولُ 401، ويسردُ مفاتيحَ أيِّ متجرٍ لأيِّ منادٍ.
    await assertTenantMember(options.staffPort, query.storeId, actor);
    const creds = await options.credentialStore.listByTenant(query.storeId);
    return { credentials: creds };
  });

  app.delete("/partners/credentials/:id", { config: onBehalf(PARTNERS_SCOPES.credentialRevoke) }, async (request, reply) => {
    const { id } = request.params as { id: string };
    const body = request.body as { storeId: string };
    const actor = signedActor(request);
    if (!actor) return denyWithoutActor(reply);
    await revokeCredential(options.staffPort, options.credentialStore, options.auditStore, {
      storeId: body.storeId,
      actorPublicId: actor,
      credentialId: id,
    });
    return reply.status(204).send();
  });

  app.post("/partners/lifecycle/suspend", { config: onBehalf(PARTNERS_SCOPES.lifecycleSuspend) }, async (request, reply) => {
    const body = request.body as { storeId: string; reason: string };
    const actor = signedActor(request);
    if (!actor) return denyWithoutActor(reply);
    // قرارُ المالكِ (أ): السلطةُ قبلَ أيِّ قراءةٍ أو انتقال.
    if (!(await holdsModeration(actor))) return reply.status(403).send(FORBIDDEN);
    await suspendTenant(options.lifecycleStore, options.auditStore, {
      storeId: body.storeId,
      actorPublicId: actor,
      reason: body.reason,
    });
    return reply.status(200).send({ status: "suspended" });
  });

  app.post("/partners/lifecycle/reinstate", { config: onBehalf(PARTNERS_SCOPES.lifecycleReinstate) }, async (request, reply) => {
    const body = request.body as { storeId: string };
    const actor = signedActor(request);
    if (!actor) return denyWithoutActor(reply);
    // قرارُ المالكِ (أ): مالكُ المتجرِ لا يرفعُ تعليقَ المنصّة.
    if (!(await holdsModeration(actor))) return reply.status(403).send(FORBIDDEN);
    await reinstateTenant(options.lifecycleStore, options.auditStore, {
      storeId: body.storeId,
      actorPublicId: actor,
    });
    return reply.status(200).send({ status: "active" });
  });

  app.get("/partners/lifecycle", { config: scoped(PARTNERS_SCOPES.lifecycleRead) }, async (request, reply) => {
    const query = request.query as { storeId: string };
    const lifecycle = await options.lifecycleStore.get(query.storeId);
    if (!lifecycle) {
      return reply.status(404).send({ error: { code: "LIFECYCLE_NOT_FOUND", message: "Lifecycle not found" } });
    }
    return lifecycle;
  });

  app.get("/partners/audit", { config: scoped(PARTNERS_SCOPES.auditRead) }, async (request) => {
    const query = request.query as { storeId: string; limit?: string };
    const limit = parseInt(query.limit ?? "50") || 50;
    const entries = await options.auditStore.listByTenant(query.storeId, limit);
    return { entries };
  });

  app.get("/partners/usage", { config: scoped(PARTNERS_SCOPES.usageRead) }, async (request) => {
    const query = request.query as { storeId: string };
    const now = new Date();
    const windowStart = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate(), now.getUTCHours())).toISOString();
    const usage = await options.usageStore.get(query.storeId, windowStart);
    return usage ?? { tenantStoreId: query.storeId, windowStart, apiCalls: 0, webhookDeliveries: 0 };
  });

  return app;
}
