import { describe, expect, it } from "vitest";
import {
  CoreClient,
  CoreClientConfigError,
  CoreHttp,
  CoreRequestError,
  CoreSessionVerifier,
  CoreUnauthenticatedError,
  CoreUnavailableError,
  CoreWebhookReceiver,
  CoreEventSink,
  EnvelopeValidationError,
  UnmappedOutboxEventError,
  coreClientFromEnv,
  extractBearer,
  marketNotificationRequested,
  marketOrderCreated,
  marketReviewRated,
  marketReviewRetracted,
  signBody,
  statusFor,
  type FetchLike,
  type InboxStore,
} from "../index.js";

const ORG = "11111111-1111-4111-8111-111111111111";
const PRINCIPAL = "22222222-2222-4222-8222-222222222222";
const SECRET = "s".repeat(40);

type Call = { url: string; init: RequestInit };
function fakeFetch(responses: Array<Response | Error>): { fetch: FetchLike; calls: Call[] } {
  const calls: Call[] = [];
  return {
    calls,
    fetch: async (url, init) => {
      calls.push({ url, init });
      const r = responses.shift();
      if (!r) throw new Error("no more responses");
      if (r instanceof Error) throw r;
      return r;
    },
  };
}
const json = (status: number, body: unknown) =>
  new Response(body === null ? null : JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const principal = { principal_id: PRINCIPAL, identity_id: PRINCIPAL, session_id: PRINCIPAL, organization_ids: [ORG], roles: ["org_member"], permissions: ["identity.read"], service_name: null };
const client = (f: FetchLike, extra: Record<string, unknown> = {}) =>
  new CoreClient({ baseUrl: "https://core.test", serviceToken: "svc-token-123456", fetch: f, sleep: async () => {}, ...extra });

describe("CoreHttp configuration", () => {
  it("refuses a missing or non-https base URL", () => {
    expect(() => new CoreHttp({ baseUrl: "" })).toThrow(CoreClientConfigError);
    expect(() => new CoreHttp({ baseUrl: "http://core.test" })).toThrow(/https/);
    expect(() => new CoreHttp({ baseUrl: "http://127.0.0.1:1", allowInsecureHttp: true })).not.toThrow();
  });
  it("coreClientFromEnv refuses without URL or token and never allows http in production", () => {
    expect(() => coreClientFromEnv({})).toThrow(/WASLA_CORE_URL/);
    expect(() => coreClientFromEnv({ WASLA_CORE_URL: "https://c" })).toThrow(/SERVICE_TOKEN/);
    expect(() =>
      coreClientFromEnv({ WASLA_CORE_URL: "http://c", WASLA_CORE_SERVICE_TOKEN: "t", WASLA_CORE_ALLOW_INSECURE_HTTP: "1", NODE_ENV: "production" }),
    ).toThrow(/https/);
  });
});

describe("requests", () => {
  it("sends bearer + correlation id and only the channel account on identity resolution", async () => {
    const f = fakeFetch([json(201, { identity_id: PRINCIPAL, principal_id: PRINCIPAL, status: "active", created: true })]);
    const r = await client(f.fetch).resolveIdentity({ channel_type: "telegram", external_id: "42" }, { correlationId: "corr-1" });
    expect(r.created).toBe(true);
    const h = f.calls[0]!.init.headers as Record<string, string>;
    expect(h["x-correlation-id"]).toBe("corr-1");
    expect(h.authorization).toBe("Bearer svc-token-123456");
    // CLM-0800 (owner decision 6.2): no legacy-identity bridge fields on the wire.
    expect(JSON.parse(String(f.calls[0]!.init.body))).toEqual({ channel_type: "telegram", external_id: "42" });
  });
  it("CLM-0800: identity resolution sends only the channel account, even if a caller passes more", async () => {
    const f = fakeFetch([json(200, { identity_id: PRINCIPAL, principal_id: PRINCIPAL, status: "active", created: false })]);
    const smuggled = { channel_type: "telegram", external_id: "43", display_name: "N", bridge_key: "WS-1", producer: "wasla-market" } as unknown as Parameters<CoreClient["resolveIdentity"]>[0];
    await client(f.fetch).resolveIdentity(smuggled);
    const body = JSON.parse(String(f.calls[0]!.init.body)) as Record<string, unknown>;
    // Exact key set: no field beyond the channel account reaches Core, whatever its name
    // (the retired bridge fields of Core ADR 0037 included).
    expect(Object.keys(body).sort()).toEqual(["channel_type", "display_name", "external_id"]);
    expect(body).toEqual({ channel_type: "telegram", external_id: "43", display_name: "N" });
  });
  it("retries idempotent calls on 503/timeout and then succeeds", async () => {
    const f = fakeFetch([json(503, { code: "unavailable" }), new Error("ECONNREFUSED"), json(200, principal)]);
    const p = await client(f.fetch).currentSession("user-token-123");
    expect(p.principal_id).toBe(PRINCIPAL);
    expect(f.calls).toHaveLength(3);
  });
  it("reports and counts a 5xx even when a retry recovers (a retry must not hide Core's 500)", async () => {
    // S18 (Core #151): POST /v1/identities answered 500 under concurrency and the
    // retry turned it into a success, so nothing in Market recorded the defect.
    const f = fakeFetch([json(500, { code: "internal" }), json(200, { identity_id: PRINCIPAL, principal_id: PRINCIPAL, status: "active", created: false })]);
    const seen: unknown[] = [];
    const c = client(f.fetch, { onRetryableFailure: (e: unknown) => seen.push(e) });
    const r = await c.resolveIdentity({ channel_type: "telegram", external_id: "42" }, { correlationId: "corr-s18" });
    expect(r.created).toBe(false);
    expect(f.calls).toHaveLength(2);
    expect(seen).toEqual([
      { event: "core.retryable_failure", method: "POST", path: "/v1/identities", status: 500, attempt: 1, attempts: 3, willRetry: true, correlationId: "corr-s18" },
    ]);
    expect(c.http.stats).toEqual({ retryableFailures: 1, recoveredAfterRetry: 1 });
  });
  it("reports every attempt of an exhausted retry, the last with willRetry=false", async () => {
    const f = fakeFetch([json(503, {}), new Error("ECONNREFUSED"), json(502, {})]);
    const seen: Array<{ status: number | null; willRetry: boolean }> = [];
    const c = client(f.fetch, { onRetryableFailure: (e: { status: number | null; willRetry: boolean }) => seen.push(e) });
    await expect(c.currentSession("user-token-123")).rejects.toBeInstanceOf(CoreUnavailableError);
    expect(seen.map((e) => [e.status, e.willRetry])).toEqual([[503, true], [null, true], [502, false]]);
    expect(c.http.stats).toEqual({ retryableFailures: 3, recoveredAfterRetry: 0 });
  });
  it("writes the default report to stderr without the token, and a throwing reporter does not change the outcome", async () => {
    const lines: string[] = [];
    const original = process.stderr.write.bind(process.stderr);
    process.stderr.write = ((chunk: string | Uint8Array) => { lines.push(String(chunk)); return true; }) as typeof process.stderr.write;
    try {
      const f = fakeFetch([json(500, {}), json(200, principal)]);
      await client(f.fetch).currentSession("user-token-secret-123");
    } finally {
      process.stderr.write = original;
    }
    const reports = lines.filter((l) => l.includes("core.retryable_failure"));
    expect(reports).toHaveLength(1);
    expect(JSON.parse(reports[0]!)).toMatchObject({ method: "GET", status: 500, willRetry: true });
    expect(reports[0]).not.toContain("user-token-secret-123");
    const f2 = fakeFetch([json(500, {}), json(200, principal)]);
    const c2 = client(f2.fetch, { onRetryableFailure: () => { throw new Error("reporter down"); } });
    await expect(c2.currentSession("tok-12345678")).resolves.toMatchObject({ principal_id: PRINCIPAL });
  });
  it("does not retry a non-idempotent call", async () => {
    const f = fakeFetch([json(503, {}), json(201, {})]);
    await expect(client(f.fetch).issueSession({ principal_id: PRINCIPAL, channel_type: "web" })).rejects.toBeInstanceOf(CoreUnavailableError);
    expect(f.calls).toHaveLength(1);
  });
  it("does not retry 4xx and surfaces Core's error code", async () => {
    const f = fakeFetch([json(403, { code: "forbidden", message: "no", retryable: false, correlation_id: "x" })]);
    const err = await client(f.fetch).submitEvent(marketOrderCreated({ order_id: "o1", organization_id: ORG, requested_service: "delivery" })).catch((e) => e);
    expect(err).toBeInstanceOf(CoreRequestError);
    expect(err.code).toBe("forbidden");
    expect(f.calls).toHaveLength(1);
  });
  it("maps 401 to CoreUnauthenticatedError", async () => {
    const f = fakeFetch([json(401, { code: "unauthenticated" })]);
    await expect(client(f.fetch).currentSession("bad-token-123")).rejects.toBeInstanceOf(CoreUnauthenticatedError);
  });
  it("aborts a request that exceeds its deadline", async () => {
    const hang: FetchLike = (_u, init) =>
      new Promise((_r, reject) => init.signal?.addEventListener("abort", () => reject(new Error("aborted"))));
    const c = client(hang, { timeoutMs: 20, retries: 0 });
    await expect(c.currentSession("tok-12345678")).rejects.toBeInstanceOf(CoreUnavailableError);
  });
  it("opens the circuit after repeated failures and fails fast, then half-opens", async () => {
    let now = 0;
    const f = fakeFetch([new Error("down"), new Error("down"), json(200, principal)]);
    const c = client(f.fetch, { retries: 0, breakerThreshold: 2, breakerCooldownMs: 1000, clock: { now: () => now } });
    await expect(c.currentSession("tok-12345678")).rejects.toBeInstanceOf(CoreUnavailableError);
    await expect(c.currentSession("tok-12345678")).rejects.toBeInstanceOf(CoreUnavailableError);
    expect(c.http.breaker.state).toBe("open");
    await expect(c.currentSession("tok-12345678")).rejects.toThrow(/circuit is open/);
    expect(f.calls).toHaveLength(2);
    now = 1500;
    await expect(c.currentSession("tok-12345678")).resolves.toMatchObject({ principal_id: PRINCIPAL });
    expect(c.http.breaker.state).toBe("closed");
  });
});

describe("envelopes", () => {
  it("builds market.order.created v1 with a stable event id", () => {
    const id = "33333333-3333-4333-8333-333333333333";
    const e = marketOrderCreated({ order_id: "WSL-ORD-1", organization_id: ORG, requested_service: "delivery" }, { event_id: id });
    expect(e).toMatchObject({ event_id: id, event_type: "market.order.created", version: 1, producer: "wasla-market", entity_type: "order", entity_id: "WSL-ORD-1", correlation_id: id });
  });
  it("rejects invalid payloads before they leave Market", () => {
    expect(() => marketOrderCreated({ order_id: "", organization_id: ORG, requested_service: "x" })).toThrow(EnvelopeValidationError);
    expect(() => marketOrderCreated({ order_id: "o", organization_id: "not-uuid", requested_service: "x" })).toThrow(/uuid/);
    expect(() => marketReviewRated({ review_reference: "r", organization_id: ORG, subject_type: "organization", subject_id: ORG, rating: 6, rated_at: new Date().toISOString() })).toThrow(/1..5/);
  });
});

describe("market.review.retracted v1 (ADR-078)", () => {
  const at = "2026-12-12T10:00:00.000Z";
  it("builds the envelope under the review reference the rating used", () => {
    const id = "55555555-5555-4555-8555-555555555555";
    const e = marketReviewRetracted({ review_reference: "rev:1", organization_id: ORG, reason: "reviewer_amended", retracted_at: at }, { event_id: id });
    expect(e).toMatchObject({ event_id: id, event_type: "market.review.retracted", version: 1, entity_type: "review", entity_id: "rev:1" });
    expect(Object.keys(e.payload).sort()).toEqual(["organization_id", "reason", "retracted_at", "review_reference"]);
  });
  it("refuses a retraction without a reason, a tenant or a valid instant", () => {
    expect(() => marketReviewRetracted({ review_reference: "r", organization_id: ORG, reason: "  ", retracted_at: at })).toThrow(/reason/);
    expect(() => marketReviewRetracted({ review_reference: "r", organization_id: "x", reason: "y", retracted_at: at })).toThrow(/uuid/);
    expect(() => marketReviewRetracted({ review_reference: "r", organization_id: ORG, reason: "y", retracted_at: "nope" })).toThrow(/ISO/);
    expect(() => marketReviewRetracted({ review_reference: "", organization_id: ORG, reason: "y", retracted_at: at })).toThrow(/review_reference/);
  });
});

describe("market.notification.requested v1", () => {
  const RECIPIENT = "44444444-4444-4444-8444-444444444444";
  const base = {
    request_id: "order_confirmed:WSL-ORD-1",
    organization_id: ORG,
    recipient_identity_id: RECIPIENT,
    channel: "telegram" as const,
    template_key: "order_confirmed" as const,
    data: { order_reference: "WSL-ORD-1", store_name: "Noura Coffee" },
    requested_at: "2026-12-10T09:00:00.000Z",
  };
  const entity = { type: "commercial_order", id: "WSL-ORD-1" };

  it("carries exactly the seven contract fields under a stable event id", () => {
    const id = "55555555-5555-4555-8555-555555555555";
    const e = marketNotificationRequested({ ...base, extra: "x" } as never, entity, { event_id: id });
    expect(e).toMatchObject({ event_id: id, event_type: "market.notification.requested", version: 1, producer: "wasla-market", entity_type: "commercial_order", entity_id: "WSL-ORD-1" });
    expect(Object.keys(e.payload).sort()).toEqual(["channel", "data", "organization_id", "recipient_identity_id", "request_id", "requested_at", "template_key"]);
  });

  it("refuses what CORE's edge would refuse, before the outbox", () => {
    const bad: Array<[Record<string, unknown>, RegExp]> = [
      [{ template_key: "free_text" }, /template_key/],
      [{ channel: "sms" }, /channel/],
      [{ recipient_identity_id: "WS-0000000001" }, /uuid/],
      [{ data: { "Order Ref": "x", order_reference: "r", store_name: "s" } }, /lower-case/],
      [{ data: { order_reference: "r", store_name: "s", nested: { a: 1 } } }, /scalar|strings/],
      [{ data: { order_reference: "r", store_name: "x".repeat(501) } }, /too long/],
      [{ data: { store_name: "s" } }, /order_reference/],
      [{ data: { order_reference: "r" } }, /store_name/],
      [{ requested_at: "yesterday" }, /ISO/],
      [{ request_id: "r".repeat(129) }, /128/],
    ];
    for (const [patch, re] of bad) {
      expect(() => marketNotificationRequested({ ...base, ...patch } as never, entity)).toThrow(re);
    }
  });

  it("order_ready needs only the reference", () => {
    const e = marketNotificationRequested({ ...base, template_key: "order_ready", data: { order_reference: "WSL-ORD-1" } }, entity);
    expect(e.payload.template_key).toBe("order_ready");
  });
});

describe("CoreSessionVerifier", () => {
  it("never accepts a missing, repeated or malformed Authorization header", async () => {
    expect(extractBearer(undefined)).toEqual({ reason: "missing_token" });
    expect(extractBearer(["Bearer a", "Bearer b"])).toEqual({ reason: "malformed_token" });
    expect(extractBearer("Basic abcdefgh")).toEqual({ reason: "malformed_token" });
    const v = new CoreSessionVerifier(client(fakeFetch([]).fetch));
    expect(await v.verify(undefined)).toEqual({ ok: false, reason: "missing_token" });
  });
  it("fails closed with 503 when Core is unreachable", async () => {
    const v = new CoreSessionVerifier(client(fakeFetch([new Error("x"), new Error("x"), new Error("x")]).fetch));
    const r = await v.verify("Bearer user-token-123");
    expect(r).toEqual({ ok: false, reason: "unavailable" });
    expect(statusFor("unavailable")).toBe(503);
  });
  it("refuses a service credential acting as an end user", async () => {
    const v = new CoreSessionVerifier(client(fakeFetch([json(200, { ...principal, service_name: "wasla-move" })]).fetch));
    expect(await v.verify("Bearer svc-token-xyz")).toEqual({ ok: false, reason: "forbidden" });
  });
  it("re-asks Core on every request by default, so revocation is immediate", async () => {
    const f = fakeFetch([json(200, principal), json(401, { code: "unauthenticated" })]);
    const v = new CoreSessionVerifier(client(f.fetch));
    expect((await v.verify("Bearer user-token-123")).ok).toBe(true);
    expect(await v.verify("Bearer user-token-123")).toEqual({ ok: false, reason: "unauthenticated" });
  });
  it("caps the optional positive cache at 30s", async () => {
    let now = 0;
    const f = fakeFetch([json(200, principal), json(401, {})]);
    const v = new CoreSessionVerifier(client(f.fetch), { maxCacheMs: 999_999, now: () => now });
    await v.verify("Bearer user-token-123");
    now = 29_000;
    expect((await v.verify("Bearer user-token-123")).ok).toBe(true);
    now = 31_000;
    expect((await v.verify("Bearer user-token-123")).ok).toBe(false);
  });
  it("CLM-0801: with the cache on, requirePermission re-reads the session, so a revoke is refused at once", async () => {
    let now = 0;
    const f = fakeFetch([
      json(200, principal),
      json(200, principal),
      json(200, { allowed: true, principal_id: PRINCIPAL }),
      json(401, { code: "unauthenticated" }),
    ]);
    const v = new CoreSessionVerifier(client(f.fetch), { maxCacheMs: 30_000, now: () => now });
    expect((await v.verify("Bearer user-token-123")).ok).toBe(true);
    now = 1_000;
    expect((await v.requirePermission("Bearer user-token-123", "organization.read", ORG)).ok).toBe(true);
    // Core revokes the session (or the membership); the cache still holds the token.
    now = 2_000;
    expect(await v.requirePermission("Bearer user-token-123", "organization.read", ORG)).toEqual({ ok: false, reason: "unauthenticated" });
    expect(f.calls.map((c) => new URL(c.url).pathname)).toEqual(["/v1/sessions/current", "/v1/sessions/current", "/v1/access/check", "/v1/sessions/current"]);
  });
  it("CLM-0801: a cached verify hit carries no membership claims", async () => {
    let now = 0;
    const f = fakeFetch([json(200, principal)]);
    const v = new CoreSessionVerifier(client(f.fetch), { maxCacheMs: 30_000, now: () => now });
    const fresh = await v.verify("Bearer user-token-123");
    expect(fresh.ok && fresh.principal.organization_ids).toEqual([ORG]);
    now = 1_000;
    const cached = await v.verify("Bearer user-token-123");
    expect(cached.ok).toBe(true);
    if (!cached.ok) return;
    expect(cached.principal.principal_id).toBe(PRINCIPAL);
    expect(cached.principal.organization_ids).toEqual([]);
    expect(cached.principal.roles).toEqual([]);
    expect(cached.principal.permissions).toEqual([]);
    expect(f.calls).toHaveLength(1);
  });
  it("asks Core for permissions with the user's own token and denies on allowed=false", async () => {
    const f = fakeFetch([json(200, principal), json(200, { allowed: false, principal_id: PRINCIPAL })]);
    const v = new CoreSessionVerifier(client(f.fetch));
    expect(await v.requirePermission("Bearer user-token-123", "organization.write", ORG)).toEqual({ ok: false, reason: "forbidden" });
    const h = f.calls[1]!.init.headers as Record<string, string>;
    expect(h.authorization).toBe("Bearer user-token-123");
    expect(JSON.parse(String(f.calls[1]!.init.body))).toEqual({ permission: "organization.write", organization_id: ORG });
  });
});

function memoryInbox(): InboxStore & { seen: Set<string> } {
  const seen = new Set<string>();
  return {
    seen,
    async runOnce(entry, effect) {
      if (seen.has(entry.event_id)) return "duplicate";
      await effect(null); // throws ⇒ not recorded (rollback)
      seen.add(entry.event_id);
      return "processed";
    },
  };
}
const coreEvent = (over: Record<string, unknown> = {}) => ({
  event_id: "44444444-4444-4444-8444-444444444444",
  event_type: "core.fulfillment.dispatched",
  version: 1,
  producer: "wasla-core",
  occurred_at: new Date().toISOString(),
  correlation_id: "c-1",
  causation_id: null,
  entity_type: "fulfillment",
  entity_id: "f-1",
  payload: { fulfillment_id: "f-1", organization_id: ORG, order_reference: "o-1", job_reference: "j-1", dispatched_at: new Date().toISOString() },
  ...over,
});

describe("CoreWebhookReceiver", () => {
  it("rejects a short secret", () => {
    expect(() => new CoreWebhookReceiver({ secret: "short", inbox: memoryInbox(), handlers: {} })).toThrow(/32/);
  });
  it("refuses a bad signature without running anything", async () => {
    let ran = 0;
    const r = new CoreWebhookReceiver({ secret: SECRET, inbox: memoryInbox(), handlers: { "core.fulfillment.dispatched.v1": async () => void ran++ } });
    const body = JSON.stringify(coreEvent());
    expect((await r.receive(body, { "x-wasla-signature": signBody("x".repeat(40), body) })).status).toBe(401);
    expect((await r.receive(body, {})).status).toBe(401);
    expect(ran).toBe(0);
  });
  it("processes once and answers duplicate on redelivery", async () => {
    let ran = 0;
    const inbox = memoryInbox();
    const r = new CoreWebhookReceiver({ secret: SECRET, inbox, handlers: { "core.fulfillment.dispatched.v1": async () => void ran++ } });
    const body = JSON.stringify(coreEvent());
    const h = { "x-wasla-signature": signBody(SECRET, body), "x-wasla-event-id": coreEvent().event_id as string };
    expect(await r.receive(body, h)).toMatchObject({ status: 200, outcome: "processed" });
    expect(await r.receive(body, h)).toMatchObject({ status: 200, outcome: "duplicate" });
    expect(ran).toBe(1);
  });
  it("answers 500 and records nothing when the handler fails, so Core retries", async () => {
    let fail = true;
    const inbox = memoryInbox();
    const r = new CoreWebhookReceiver({ secret: SECRET, inbox, handlers: { "core.fulfillment.dispatched.v1": async () => { if (fail) throw new Error("db down"); } } });
    const body = JSON.stringify(coreEvent());
    const h = { "x-wasla-signature": signBody(SECRET, body) };
    expect((await r.receive(body, h)).status).toBe(500);
    expect(inbox.seen.size).toBe(0);
    fail = false;
    expect((await r.receive(body, h)).outcome).toBe("processed");
  });
  it("refuses non-core producers, mismatched ids and unsubscribed types", async () => {
    const r = new CoreWebhookReceiver({ secret: SECRET, inbox: memoryInbox(), handlers: { "core.fulfillment.dispatched.v1": async () => {} } });
    const send = (e: unknown, extra: Record<string, string> = {}) => {
      const b = JSON.stringify(e);
      return r.receive(b, { "x-wasla-signature": signBody(SECRET, b), ...extra });
    };
    expect((await send(coreEvent({ producer: "wasla-move" }))).status).toBe(400);
    expect((await send(coreEvent({ event_type: "move.job.accepted" }))).status).toBe(400);
    expect((await send(coreEvent(), { "x-wasla-event-id": "55555555-5555-4555-8555-555555555555" })).status).toBe(400);
    expect((await send(coreEvent({ event_type: "core.payment.captured" }))).status).toBe(422);
  });
});

describe("CoreEventSink", () => {
  it("submits mapped outbox rows and throws on unmapped ones", async () => {
    const f = fakeFetch([json(202, { event_id: "x", accepted: true, first_delivery: true })]);
    const sink = new CoreEventSink(client(f.fetch), {
      "store_order.placed": (rec) => marketOrderCreated({ order_id: rec.id, organization_id: ORG, requested_service: "delivery" }, { event_id: rec.eventId }),
    });
    const rec = { id: "o-1", eventId: "66666666-6666-4666-8666-666666666666", eventType: "store_order.placed", payload: {}, occurredAt: new Date().toISOString(), traceId: null };
    await sink.deliver(rec);
    expect(JSON.parse(String(f.calls[0]!.init.body)).event_id).toBe(rec.eventId);
    await expect(sink.deliver({ ...rec, eventType: "delivery_task.created" })).rejects.toBeInstanceOf(UnmappedOutboxEventError);
  });
});
