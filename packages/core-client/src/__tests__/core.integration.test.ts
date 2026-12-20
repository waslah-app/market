/**
 * Real Market ⇄ Core integration — runs only when a real Core is reachable.
 *
 *   WASLA_CORE_IT_URL             e.g. http://127.0.0.1:18080 (local) — never a production URL
 *   WASLA_CORE_IT_MARKET_TOKEN    Core credential for service `wasla-market`
 *   WASLA_CORE_IT_OPERATOR_TOKEN  Core platform_admin credential (grants memberships)
 *   WASLA_CORE_IT_ORG             organization id created in that Core
 *
 *   WASLA_CORE_IT_REQUIRED=1      set by the `core-e2e` CI job: missing variables FAIL, never skip
 *
 * Core and Market keep separate databases; this test touches Core only via HTTP.
 * Scenarios refer to the directive's Phase-7 list (S1…S22).
 */
import { randomUUID } from "node:crypto";
import { describe, expect, it } from "vitest";
import { CoreClient, CoreSessionVerifier, CoreUnavailableError, marketOrderCreated, marketReviewRated } from "../index.js";

const URL_ = process.env.WASLA_CORE_IT_URL;
const MARKET = process.env.WASLA_CORE_IT_MARKET_TOKEN;
const OPERATOR = process.env.WASLA_CORE_IT_OPERATOR_TOKEN;
const ORG = process.env.WASLA_CORE_IT_ORG;
const enabled = Boolean(URL_ && MARKET && OPERATOR && ORG);
// In the `core-e2e` CI job (CLM-0709) a skip would be a silent pass: that job sets
// WASLA_CORE_IT_REQUIRED=1, and a missing variable then fails the file instead.
if (process.env.WASLA_CORE_IT_REQUIRED === "1" && !enabled) {
  const missing = Object.entries({ WASLA_CORE_IT_URL: URL_, WASLA_CORE_IT_MARKET_TOKEN: MARKET, WASLA_CORE_IT_OPERATOR_TOKEN: OPERATOR, WASLA_CORE_IT_ORG: ORG })
    .filter(([, v]) => !v)
    .map(([k]) => k);
  throw new Error(`WASLA_CORE_IT_REQUIRED=1 but the real-CORE environment is incomplete (missing: ${missing.join(", ")}) — refusing to skip`);
}

const mk = (token: string) => new CoreClient({ baseUrl: URL_!, serviceToken: token, allowInsecureHttp: true, retryBaseDelayMs: 10 });

describe.skipIf(!enabled)("Market ⇄ real WASLA CORE", () => {
  const market = enabled ? mk(MARKET!) : (null as unknown as CoreClient);
  const operator = enabled ? mk(OPERATOR!) : (null as unknown as CoreClient);
  const verifier = enabled ? new CoreSessionVerifier(market) : (null as unknown as CoreSessionVerifier);
  const tg = () => String(100000 + Math.floor(Math.random() * 1e9));

  async function login(externalId: string) {
    const id = await market.resolveIdentity({ channel_type: "telegram", external_id: externalId });
    const s = await market.issueSession({ principal_id: id.principal_id, channel_type: "telegram" });
    return { id, s };
  }

  it("boot: the Market credential is the wasla-market service", async () => {
    const me = await market.whoAmI();
    expect(me.service_name).toBe("wasla-market");
    expect(me.roles).toContain("service");
  });

  it("S1: creates then recognizes the same user (idempotent, no duplicate)", async () => {
    const ext = tg();
    const a = await market.resolveIdentity({ channel_type: "telegram", external_id: ext });
    const b = await market.resolveIdentity({ channel_type: "telegram", external_id: ext });
    expect(a.created).toBe(true);
    expect(b.created).toBe(false);
    expect(b.principal_id).toBe(a.principal_id);
  });

  it("S2: login issues a Core session that Market verifies with Core", async () => {
    const { id, s } = await login(tg());
    const v = await verifier.verify(`Bearer ${s.access_token}`);
    expect(v.ok).toBe(true);
    if (v.ok) expect(v.principal.principal_id).toBe(id.principal_id);
  });

  it("S3: a revoked session is refused on the very next request", async () => {
    const { s } = await login(tg());
    expect((await verifier.verify(`Bearer ${s.access_token}`)).ok).toBe(true);
    await market.revokeSession(s.access_token, s.session_id);
    expect(await verifier.verify(`Bearer ${s.access_token}`)).toEqual({ ok: false, reason: "unauthenticated" });
  });

  it("S3b: an invented token is refused", async () => {
    expect(await verifier.verify(`Bearer ${"x".repeat(40)}`)).toEqual({ ok: false, reason: "unauthenticated" });
  });

  it("S4/S7: a normal user may not act on an organization; Core decides", async () => {
    const { s } = await login(tg());
    expect(await verifier.requirePermission(`Bearer ${s.access_token}`, "organization.write", ORG!)).toEqual({ ok: false, reason: "forbidden" });
  });

  it("S5/S6: a merchant granted org_admin by Core may manage its org; staff (org_member) may read only", async () => {
    const admin = await login(tg());
    const staff = await login(tg());
    await operator.http.request({ method: "POST", path: "/v1/memberships", token: OPERATOR!, idempotent: false, body: { principal_id: admin.id.principal_id, organization_id: ORG, roles: ["org_admin"] } });
    await operator.http.request({ method: "POST", path: "/v1/memberships", token: OPERATOR!, idempotent: false, body: { principal_id: staff.id.principal_id, organization_id: ORG, roles: ["org_member"] } });
    expect((await verifier.requirePermission(`Bearer ${admin.s.access_token}`, "organization.write", ORG!)).ok).toBe(true);
    expect((await verifier.requirePermission(`Bearer ${staff.s.access_token}`, "organization.read", ORG!)).ok).toBe(true);
    expect(await verifier.requirePermission(`Bearer ${staff.s.access_token}`, "organization.write", ORG!)).toEqual({ ok: false, reason: "forbidden" });
  });

  it("S7b: the Market service credential cannot impersonate an end user", async () => {
    expect(await verifier.verify(`Bearer ${MARKET}`)).toEqual({ ok: false, reason: "forbidden" });
  });

  it("S10/S16: market.order.created is accepted durably and a redelivery is a no-op", async () => {
    const env = marketOrderCreated({ order_id: `WSL-IT-${randomUUID()}`, organization_id: ORG!, requested_service: "delivery" });
    const first = await market.submitEvent(env);
    const again = await market.submitEvent(env);
    expect(first).toMatchObject({ accepted: true, first_delivery: true });
    expect(again).toMatchObject({ accepted: true, first_delivery: false });
  });

  it("S14: review rating is a signal to Core; review text never leaves Market", async () => {
    const env = marketReviewRated({ review_reference: `rev-${randomUUID()}`, organization_id: ORG!, subject_type: "organization", subject_id: ORG!, rating: 5, rated_at: new Date().toISOString() });
    expect(Object.keys(env.payload)).not.toContain("text");
    expect((await market.submitEvent(env)).accepted).toBe(true);
  });

  it("S21: Market cannot submit move.* or core.* events (Core refuses by credential)", async () => {
    const env = { ...marketOrderCreated({ order_id: "o", organization_id: ORG!, requested_service: "delivery" }), event_type: "move.job.accepted" };
    await expect(market.submitEvent(env)).rejects.toMatchObject({ status: 403 });
  });

  it("S15: Core unreachable ⇒ Market fails closed (503), never allows", async () => {
    const dead = new CoreClient({ baseUrl: "http://127.0.0.1:1", serviceToken: "t", allowInsecureHttp: true, retries: 1, retryBaseDelayMs: 1 });
    const v = new CoreSessionVerifier(dead);
    expect(await v.verify(`Bearer ${"y".repeat(40)}`)).toEqual({ ok: false, reason: "unavailable" });
    await expect(dead.whoAmI()).rejects.toBeInstanceOf(CoreUnavailableError);
  });

  // D-STORE-IDENTITY (Market #34): the store-owner link is verified with this read.
  it("S23: the Market service reads a live CORE identity by id (identity.read on role `service`)", async () => {
    const { id } = await login(tg());
    const identity = await market.getIdentity(id.identity_id);
    expect(identity).not.toBeNull();
    expect(identity!.identity_id).toBe(id.identity_id);
    expect(identity!.status).toBe("active");
    // No channel address crosses this read: the external id stays in CORE's link table.
    expect(JSON.stringify(identity)).not.toMatch(/external_id|telegram/);
  });

  it("S24: an unknown identity is null; a malformed id and a bad credential throw — never null", async () => {
    expect(await market.getIdentity(randomUUID())).toBeNull();
    await expect(market.getIdentity("not-a-uuid")).rejects.toBeTruthy();
    const forged = mk("z".repeat(48));
    const { id } = await login(tg());
    await expect(forged.getIdentity(id.identity_id)).rejects.toBeTruthy();
  });

  it("S25: CORE unreachable on an identity read throws CoreUnavailableError (fail closed)", async () => {
    const dead = new CoreClient({ baseUrl: "http://127.0.0.1:1", serviceToken: "t", allowInsecureHttp: true, retries: 1, retryBaseDelayMs: 1 });
    await expect(dead.getIdentity(randomUUID())).rejects.toBeInstanceOf(CoreUnavailableError);
  });

  it("S18: concurrent first contact for the same identity yields one principal", async () => {
    const ext = tg();
    const results = await Promise.all(Array.from({ length: 8 }, () => market.resolveIdentity({ channel_type: "telegram", external_id: ext })));
    expect(new Set(results.map((r) => r.principal_id)).size).toBe(1);
    expect(results.filter((r) => r.created).length).toBe(1);
  });

  // CLM-0783: the client above retries an idempotent 5xx, so S18 alone stayed green on a
  // CORE that answered the race with 500 (measured locally against CORE 86833d2c: 18/20
  // runs green, while 138 of 240 raw responses were 500). This reads the wire: every one
  // concurrent first contact must succeed on its first attempt, with one creation.
  it("S18b: concurrent first contact never answers 5xx on the wire (no retry masks the race)", async () => {
    // Three rounds of 12 (36 writes, inside CORE's 120 writes/min budget per credential).
    for (let round = 0; round < 3; round++) {
      const ext = tg();
      const raw = await Promise.all(
        Array.from({ length: 12 }, async () => {
          const r = await fetch(`${URL_}/v1/identities`, {
            method: "POST",
            headers: { authorization: `Bearer ${MARKET}`, "content-type": "application/json" },
            body: JSON.stringify({ channel_type: "telegram", external_id: ext }),
          });
          return { status: r.status, body: (await r.json()) as { principal_id?: string; created?: boolean } };
        }),
      );
      expect(raw.map((r) => r.status).filter((s) => s >= 300)).toEqual([]);
      expect(new Set(raw.map((r) => r.body.principal_id)).size).toBe(1);
      expect(raw.filter((r) => r.body.created === true).length).toBe(1);
    }
  });
});
