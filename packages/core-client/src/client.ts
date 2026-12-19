/**
 * WASLA CORE client for Market — typed against contracts/openapi/core-v1.yaml.
 *
 * Market owns its commercial data; Core owns identity, sessions, roles,
 * permissions, trust, reputation aggregation and cross-product eventing. Every
 * call here asks Core; nothing is cached as a second source of truth.
 *
 * Two credentials exist and are never mixed:
 *  - the Market *service* credential (role `service`, service_name
 *    `wasla-market`) — used to submit events and resolve identities;
 *  - the *end-user* session token — forwarded as-is to verify the session and
 *    to ask Core whether that person holds a permission. Market never decides
 *    a permission from a user id the client sent.
 *
 * Status: Active
 */
import { CoreHttp, type CoreHttpOptions } from "./http.js";
import { CoreRequestError } from "./errors.js";
import type { CoreEventEnvelope } from "./envelopes.js";

export type ChannelType = "telegram" | "phone" | "email" | "web" | "partner_api";
export type CoreRole = "platform_admin" | "org_admin" | "org_member" | "support_agent" | "service";
export type CorePermission =
  | "identity.read"
  | "identity.write"
  | "organization.read"
  | "organization.write"
  | "fulfillment.request"
  | "fulfillment.read"
  | "money.authorize"
  | "support.act"
  | "events.submit"
  | "events.replay"
  | "events.revive"
  | "subscription.read"
  | "subscription.write"
  | "reputation.read"
  | "session.issue";

export interface IdentityResolved {
  readonly identity_id: string;
  readonly principal_id: string;
  readonly status: "active" | "suspended" | "merged";
  readonly created: boolean;
}

export interface AuthenticatedPrincipal {
  readonly principal_id: string;
  readonly identity_id: string;
  readonly session_id: string;
  readonly organization_ids: readonly string[];
  readonly roles: readonly CoreRole[];
  readonly permissions: readonly CorePermission[];
  readonly service_name?: string | null;
}

export interface IssuedSession {
  readonly session_id: string;
  readonly access_token: string;
  readonly token_type: "Bearer";
  readonly expires_at: string;
}

export interface AccessDecision {
  readonly allowed: boolean;
  readonly principal_id?: string;
}

export interface EventAccepted {
  readonly event_id: string;
  readonly accepted: boolean;
  readonly first_delivery: boolean;
}

export interface ReputationStanding {
  readonly organization_id: string;
  readonly subject_type: "identity" | "organization";
  readonly subject_id: string;
  readonly signal_count: number;
  readonly retracted_count: number;
  readonly counts: Record<string, number>;
  readonly rating_count: number;
  readonly rating_sum: number;
  readonly average_rating_milli: number | null;
}

export interface CoreClientOptions extends CoreHttpOptions {
  /** Market's service credential (Core bearer token). Never logged. */
  readonly serviceToken: string;
}

export interface CallContext {
  readonly correlationId?: string;
}

export class CoreClient {
  readonly http: CoreHttp;
  private readonly serviceToken: string;

  constructor(options: CoreClientOptions) {
    this.http = new CoreHttp(options);
    this.serviceToken = options.serviceToken;
  }

  /** Who the *service credential* is — used at boot to prove the wiring. */
  async whoAmI(ctx: CallContext = {}): Promise<AuthenticatedPrincipal> {
    return this.currentSession(this.serviceToken, ctx);
  }

  /**
   * Resolve (or create) the Core identity for a channel account.
   * Idempotent by (channel_type, external_id); Core never merges here.
   *
   * CLM-0800 (owner decision 6.2): the body carries only the channel account.
   * No legacy-identity bridge fields: Core retired them (Core ADR 0037,
   * waslah-app/core#179) and answers 400 to any undeclared body field.
   */
  async resolveIdentity(
    input: {
      channel_type: ChannelType;
      external_id: string;
      display_name?: string | null;
    },
    ctx: CallContext = {},
  ): Promise<IdentityResolved> {
    const res = await this.http.request<IdentityResolved>({
      method: "POST",
      path: "/v1/identities",
      body: { channel_type: input.channel_type, external_id: input.external_id, ...(input.display_name !== undefined ? { display_name: input.display_name } : {}) },
      token: this.serviceToken,
      correlationId: ctx.correlationId,
      idempotent: true,
    });
    return res.body;
  }

  /**
   * Read one CORE identity by id.
   *
   * A product that links a resource to a person or an organization stores the
   * id and must confirm it is still a live identity before writing it — there is
   * no useful "guess and repair later" for an owner link. A 404 is answered as
   * `null`; every other failure throws, so a caller cannot read an outage as
   * "the identity does not exist" and quietly drop a link.
   */
  async getIdentity(
    identityId: string,
    ctx: CallContext = {},
  ): Promise<{ readonly identity_id: string; readonly status: "active" | "suspended" | "merged" } | null> {
    try {
      const res = await this.http.request<{ identity_id: string; status: "active" | "suspended" | "merged" }>({
        method: "GET",
        path: `/v1/identities/${encodeURIComponent(identityId)}`,
        token: this.serviceToken,
        correlationId: ctx.correlationId,
        idempotent: true,
      });
      return res.body;
    } catch (error) {
      if (error instanceof CoreRequestError && error.status === 404) return null;
      throw error;
    }
  }

  /** Verify an end-user bearer token. Throws CoreUnauthenticatedError on 401. */
  async currentSession(token: string, ctx: CallContext = {}): Promise<AuthenticatedPrincipal> {
    const res = await this.http.request<AuthenticatedPrincipal>({
      method: "GET",
      path: "/v1/sessions/current",
      token,
      correlationId: ctx.correlationId,
      idempotent: true,
    });
    return res.body;
  }

  /** Issue a session (requires `session.issue` on the service credential). */
  async issueSession(
    input: { principal_id: string; channel_type: ChannelType },
    ctx: CallContext = {},
  ): Promise<IssuedSession> {
    const res = await this.http.request<IssuedSession>({
      method: "POST",
      path: "/v1/sessions",
      body: input,
      token: this.serviceToken,
      correlationId: ctx.correlationId,
      idempotent: false,
    });
    return res.body;
  }

  /** Revoke a session. With the user's own token: logout. */
  async revokeSession(token: string, sessionId: string, ctx: CallContext = {}): Promise<void> {
    await this.http.request<null>({
      method: "POST",
      path: "/v1/sessions/revoke",
      body: { session_id: sessionId },
      token,
      correlationId: ctx.correlationId,
      idempotent: true,
    });
  }

  /** Ask Core whether the holder of `token` has `permission` (in an org). */
  async checkAccess(
    token: string,
    permission: CorePermission,
    organizationId?: string,
    ctx: CallContext = {},
  ): Promise<AccessDecision> {
    const res = await this.http.request<AccessDecision>({
      method: "POST",
      path: "/v1/access/check",
      body: organizationId ? { permission, organization_id: organizationId } : { permission },
      token,
      correlationId: ctx.correlationId,
      idempotent: true,
    });
    return res.body;
  }

  /** Submit a Market event. Redelivery of the same event_id is safe. */
  async submitEvent(envelope: CoreEventEnvelope, ctx: CallContext = {}): Promise<EventAccepted> {
    const res = await this.http.request<EventAccepted>({
      method: "POST",
      path: "/v1/events",
      body: envelope,
      token: this.serviceToken,
      correlationId: ctx.correlationId ?? envelope.correlation_id,
      idempotent: true,
    });
    return res.body;
  }

  /** Read Core's derived standing (reputation is Core's; review text stays in Market). */
  async getReputation(
    token: string,
    subject: { subject_type: "identity" | "organization"; subject_id: string; organization_id: string },
    ctx: CallContext = {},
  ): Promise<ReputationStanding> {
    const q = new URLSearchParams({ organization_id: subject.organization_id });
    const res = await this.http.request<ReputationStanding>({
      method: "GET",
      path: `/v1/reputation/${encodeURIComponent(subject.subject_type)}/${encodeURIComponent(subject.subject_id)}?${q}`,
      token,
      correlationId: ctx.correlationId,
      idempotent: true,
    });
    return res.body;
  }

  /** The caller's own trust graph, as Core holds it. */
  async trustOverview(token: string, ctx: CallContext = {}): Promise<unknown> {
    const res = await this.http.request<unknown>({
      method: "GET",
      path: "/v1/trust/overview",
      token,
      correlationId: ctx.correlationId,
      idempotent: true,
    });
    return res.body;
  }
}
