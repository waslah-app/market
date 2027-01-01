/**
 * M4-02 Golden Journey harness — staging URL builder and HTTP client.
 *
 * Service URLs come from WASLA_SERVICE_URL_TEMPLATE (provider-neutral, no default host);
 * the observability collector is the service "observability".
 *
 * Environment:
 *   GOLDEN_STAGING_BASE — if unset, tests skip (not running against staging)
 *   GOLDEN_SERVICE_AUTH_KEY — if set, sent as x-wasla-service-auth header
 *   GOLDAL_SERVICE_AUTH_KID — key ID for the auth header
 *
 * This harness is intentionally minimal: it builds URLs, makes fetch calls,
 * and returns structured results. Journey tests use it to drive staging.
 */

export interface StagingConfig {
  /** Service base URLs: WASLA_SERVICE_URL_TEMPLATE (see serviceUrl) */
  readonly enabled: boolean;
  /** Service auth key (optional — some endpoints require it) */
  readonly authKey?: string;
  readonly authKid?: string;
}

/** Why WASLA_SERVICE_URL_TEMPLATE cannot be used, or null when it can. */
export function serviceUrlTemplateProblem(t: string | undefined): string | null {
  if (!t || !t.includes("{service}")) {
    return "WASLA_SERVICE_URL_TEMPLATE is not set (it must contain {service}) — no default host";
  }
  return null;
}

export function stagingConfig(): StagingConfig {
  const enabled = !!process.env.GOLDEN_STAGING_BASE;
  // R12-175: the opt-in is refused up front when the URL template is unusable, so a run that
  // sets only GOLDEN_STAGING_BASE fails with one clear reason instead of on its first lookup.
  const problem = enabled ? serviceUrlTemplateProblem(process.env.WASLA_SERVICE_URL_TEMPLATE) : null;
  if (problem) throw new Error(`GOLDEN_STAGING_BASE is set but ${problem}`);
  return {
    enabled,
    authKey: process.env.GOLDEN_SERVICE_AUTH_KEY,
    authKid: process.env.GOLDEN_SERVICE_AUTH_KID,
  };
}

/**
 * Base URL of one deployed service, from the provider-neutral template
 * WASLA_SERVICE_URL_TEMPLATE (e.g. "https://{service}.your-domain" or
 * "http://{service}:8080"). No host is baked in (D-OWN-DEPLOY · CLM-0910).
 */
export function serviceUrl(service: string, path: string = "/health"): string {
  const t = process.env.WASLA_SERVICE_URL_TEMPLATE;
  const problem = serviceUrlTemplateProblem(t);
  if (problem || !t) throw new Error(problem ?? "WASLA_SERVICE_URL_TEMPLATE is not set");
  return `${stripTrailingSlashes(t.replaceAll("{service}", service))}${path}`;
}

export function observatoryUrl(path: string = "/healthz"): string {
  return serviceUrl("observability", path);
}

export interface FetchResult {
  readonly ok: boolean;
  readonly status: number;
  readonly body: unknown;
  readonly durationMs: number;
}

export async function fetchJson(
  url: string,
  opts: {
    method?: string;
    headers?: Record<string, string>;
    body?: string;
    authKey?: string;
    authKid?: string;
  } = {},
): Promise<FetchResult> {
  const headers: Record<string, string> = {
    "content-type": "application/json",
    ...opts.headers,
  };
  if (opts.authKey) {
    headers["x-wasla-service-auth"] = opts.authKid
      ? `${opts.authKid}:${opts.authKey}`
      : opts.authKey;
  }
  const start = Date.now();
  try {
    const res = await fetch(url, {
      method: opts.method ?? "GET",
      headers,
      body: opts.body,
    });
    const text = await res.text();
    let body: unknown = text;
    try {
      body = JSON.parse(text);
    } catch {
      // keep as text
    }
    return {
      ok: res.ok,
      status: res.status,
      body,
      durationMs: Date.now() - start,
    };
  } catch (err) {
    return {
      ok: false,
      status: 0,
      body: String(err),
      durationMs: Date.now() - start,
    };
  }
}

/**
 * All services in the golden journey scope, mapped to their health endpoints.
 */
export const GOLDEN_SERVICES = [
  "identity",
  "customers",
  "drivers",
  "geography",
  "orders",
  "delivery",
  "dispatch",
  "matching",
  "negotiations",
  "marketplace",
  "search",
  "subscriptions",
  "reputation",
  "audit",
] as const;

export type GoldenService = (typeof GOLDEN_SERVICES)[number];

/**
 * Service prefix → service name mapping (from infra/edge/app-rewrites.json).
 */
export const SERVICE_PREFIXES: Record<string, string> = {
  "/audit": "audit",
  "/candidacy": "matching",
  "/categories": "marketplace",
  "/customers": "customers",
  "/delivery": "delivery",
  "/dispatch": "dispatch",
  "/drivers": "drivers",
  "/geo": "geography",
  "/identity": "identity",
  "/matching": "matching",
  "/negotiations": "negotiations",
  "/orders": "orders",
  "/products": "marketplace",
  "/referrals": "subscriptions",
  "/reputation": "reputation",
  "/search": "search",
  "/store-orders": "delivery",
  "/stores": "marketplace",
  "/subscriptions": "subscriptions",
};

/**
 * CLM-0922: حذفُ الشرطاتِ الأخيرةِ خطّيٌّ بلا تراجع (نسخةُ `@wasla/service-auth`
 * `stripTrailingSlashes`؛ هذه الحزمةُ لا تعتمدُ عليها). كان `replace` بتعبيرِ
 * «شرطاتٍ في النهاية» تربيعيًّا على شرطاتٍ يتبعُها حرف (CodeQL `js/polynomial-redos`).
 */
function stripTrailingSlashes(value: string): string {
  let end = value.length;
  while (end > 0 && value.charCodeAt(end - 1) === 0x2f) end--;
  return value.slice(0, end);
}
