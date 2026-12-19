/**
 * Market's authentication boundary: every end-user request is verified by Core.
 *
 * - The token is read from `Authorization: Bearer` only; a user id, role or
 *   organization supplied in the body/query is never trusted.
 * - Core outage ⇒ fail closed (`unavailable`), never "allow".
 * - Revocation is honoured: by default nothing is cached, so the next request
 *   after a revoke is refused. A short positive cache can be enabled, bounded
 *   by `maxCacheMs` (≤ 30 s) and by the session's own expiry.
 * - CLM-0801 (Core B-42): the positive cache never serves a membership-bearing
 *   decision. `requirePermission` always re-reads the session from Core, and a
 *   cached `verify` hit carries no membership claims (`organization_ids`,
 *   `roles` and `permissions` are empty), so a revoked or changed membership
 *   can never be read from Market's cache. With `maxCacheMs > 0` a revoked
 *   session may still pass plain `verify` for up to `maxCacheMs`; callers that
 *   need revocation to be immediate keep the default 0.
 * - Authorization is Core's: `requirePermission` asks /v1/access/check with the
 *   user's own token; Market keeps no parallel role table.
 *
 * Status: Active
 */
import type { AuthenticatedPrincipal, CoreClient, CorePermission } from "./client.js";
import { CoreRequestError, CoreUnauthenticatedError, CoreUnavailableError } from "./errors.js";

export type VerifyOutcome =
  | { readonly ok: true; readonly principal: AuthenticatedPrincipal; readonly token: string }
  | { readonly ok: false; readonly reason: "missing_token" | "malformed_token" | "unauthenticated" | "unavailable" | "forbidden" };

/** HTTP status a gateway should answer for a failed outcome. */
export function statusFor(reason: Exclude<VerifyOutcome, { ok: true }>["reason"]): number {
  switch (reason) {
    case "missing_token":
    case "malformed_token":
    case "unauthenticated":
      return 401;
    case "forbidden":
      return 403;
    case "unavailable":
      return 503;
  }
}

const BEARER_RE = /^Bearer ([A-Za-z0-9._~+/=-]{8,4096})$/;

export function extractBearer(header: string | string[] | undefined | null): { token: string } | { reason: "missing_token" | "malformed_token" } {
  if (header == null || header === "") return { reason: "missing_token" };
  if (Array.isArray(header)) return { reason: "malformed_token" };
  const m = BEARER_RE.exec(header);
  return m ? { token: m[1]! } : { reason: "malformed_token" };
}

export interface CoreSessionVerifierOptions {
  readonly maxCacheMs?: number;
  readonly now?: () => number;
}

export class CoreSessionVerifier {
  private readonly cache = new Map<string, { principal: AuthenticatedPrincipal; until: number }>();
  private readonly maxCacheMs: number;
  private readonly now: () => number;

  constructor(private readonly core: CoreClient, options: CoreSessionVerifierOptions = {}) {
    this.maxCacheMs = Math.min(Math.max(0, options.maxCacheMs ?? 0), 30_000);
    this.now = options.now ?? (() => Date.now());
  }

  async verify(authorization: string | string[] | undefined | null, correlationId?: string): Promise<VerifyOutcome> {
    return this.verifyWith(authorization, correlationId, true);
  }

  private async verifyWith(authorization: string | string[] | undefined | null, correlationId: string | undefined, allowCache: boolean): Promise<VerifyOutcome> {
    const bearer = extractBearer(authorization);
    if ("reason" in bearer) return { ok: false, reason: bearer.reason };
    const token = bearer.token;
    if (allowCache && this.maxCacheMs > 0) {
      const hit = this.cache.get(token);
      // A cached hit proves only "this token was a user session a moment ago";
      // it never carries membership claims (CLM-0801).
      if (hit && hit.until > this.now()) return { ok: true, principal: withoutMembership(hit.principal), token };
      this.cache.delete(token);
    }
    try {
      const principal = await this.core.currentSession(token, { correlationId });
      if (principal.service_name) {
        // A service credential is not an end user; it must not act as one.
        return { ok: false, reason: "forbidden" };
      }
      if (this.maxCacheMs > 0) this.cache.set(token, { principal, until: this.now() + this.maxCacheMs });
      return { ok: true, principal, token };
    } catch (err) {
      return { ok: false, reason: classify(err) };
    }
  }

  /** Forget a token immediately (call on logout). */
  forget(token: string): void {
    this.cache.delete(token);
  }

  /** Verify then ask Core for `permission`. Never decided locally. */
  async requirePermission(
    authorization: string | string[] | undefined | null,
    permission: CorePermission,
    organizationId?: string,
    correlationId?: string,
  ): Promise<VerifyOutcome> {
    // Membership-bearing decision: never from the cache (CLM-0801).
    const v = await this.verifyWith(authorization, correlationId, false);
    if (!v.ok) return v;
    try {
      const decision = await this.core.checkAccess(v.token, permission, organizationId, { correlationId });
      if (!decision.allowed) return { ok: false, reason: "forbidden" };
      if (decision.principal_id && decision.principal_id !== v.principal.principal_id) {
        return { ok: false, reason: "forbidden" };
      }
      return v;
    } catch (err) {
      return { ok: false, reason: classify(err) };
    }
  }
}

function withoutMembership(principal: AuthenticatedPrincipal): AuthenticatedPrincipal {
  return { ...principal, organization_ids: [], roles: [], permissions: [] };
}

function classify(err: unknown): "unauthenticated" | "unavailable" | "forbidden" {
  if (err instanceof CoreUnauthenticatedError) return "unauthenticated";
  if (err instanceof CoreUnavailableError) return "unavailable";
  if (err instanceof CoreRequestError) return err.status === 403 ? "forbidden" : err.status === 400 ? "unauthenticated" : "unavailable";
  return "unavailable";
}
