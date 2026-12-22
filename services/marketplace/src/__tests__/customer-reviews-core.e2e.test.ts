/**
 * Customer store reviews ⇄ a real WASLA CORE, over real HTTP on both sides
 * (ADR-078 · CLM-0760 · owner directive §4.2 / §10.4).
 *
 * `customer-reviews.integration.test.ts` proves the review rules against
 * PostgreSQL with an in-process CORE sender, and `core.integration.test.ts`
 * proves CORE accepts a hand-built `market.review.rated`. Neither proves the
 * chain a deployment runs. This file does, end to end, with nothing doubled:
 *
 *   1. MARKET's Fastify boundary listens on a real loopback socket and every
 *      call is a signed `fetch` (service token + ADR-060 user assertion);
 *   2. the store is linked to its CORE owner through `PUT /stores/:slug/core-owner`,
 *      which asks the real CORE (`GET /v1/identities/{id}`) whether the
 *      identity is live;
 *   3. the self-service window is read with the production parser from the
 *      text "72" — the owner-approved value (directive §4.2);
 *   4. signals leave MARKET only through the shipped `review-relay` CLI,
 *      started as a child process with the deployment's environment variables;
 *   5. CORE's own relay folds them, and the derived standing is read back from
 *      `GET /v1/reputation/identity/{id}` with an operator credential.
 *
 * Proven here: submit → rated; amend inside 72 h → retraction of the old
 * reference + rating under the new one (the average follows the latest
 * revision only); a redelivered event changes nothing in CORE; a reviewer
 * amendment after 72 h is refused and writes no signal, while the
 * administrative path (moderate scope + locked reason code) still reaches
 * CORE; retraction removes the rating from the standing; the review text
 * never crosses to CORE.
 *
 * Environment — produced by `scripts/ci/core-e2e/up.sh`:
 *   WASLA_CORE_E2E_URL · WASLA_CORE_E2E_ORG · WASLA_CORE_E2E_MARKET_TOKEN ·
 *   WASLA_CORE_E2E_OPERATOR_TOKEN · DATABASE_URL (an empty marketplace database:
 *   `WASLA_CORE_E2E_MARKETPLACE_IT_DATABASE_URL`).
 *   WASLA_CORE_E2E_REQUIRED=1 (the `core-e2e` job) turns a missing variable
 *   into a failure, never a skip.
 *
 * Limit, stated: CORE here is a throw-away local instance (loopback, minted
 * credentials). This is integration evidence, not a production run.
 *
 * Second limit, stated (CLM-0765): every submission now carries an
 * `order_public_id` that MARKET verifies against the delivery service before
 * it writes. Delivery is **not** part of this CORE chain, so it is a loopback
 * HTTP stub answering `GET /store-orders/{id}` with a delivered, captured
 * order — read through the shipped `DeliveryStoreOrderVerifier` adapter. The
 * purchase rules themselves are proven in `customer-reviews.integration.test.ts`.
 */
import { execFile } from "node:child_process";
import { createServer, type Server } from "node:http";
import { generateKeyPairSync, randomUUID } from "node:crypto";
import type { AddressInfo } from "node:net";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

import type { FastifyInstance } from "fastify";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { CoreClient, type ReputationStanding } from "@wasla/core-client";
import {
  InMemoryServiceTokenReplayGuard,
  USER_ASSERTION_HEADER,
  userAssertionPublicKeysFromEnv,
} from "@wasla/service-auth";
import { mintUserAssertion, userAssertionSigningKey, type UserAssertionSigningKey } from "@wasla/service-auth/user-assertion";

import { MarketplaceCatalogService } from "../app/catalog.js";
import { MarketplaceCustomerReviewService } from "../app/customer-reviews.js";
import { MarketplaceProductService } from "../app/products.js";
import { MarketplaceStoreService } from "../app/stores.js";
import { MarketplaceUnitOfWork } from "../db/unit-of-work.js";
import { parseReviewRevisionWindowHours } from "../domain/customer-review.js";
import type { Clock } from "../domain/time.js";
import { createMarketplaceApp } from "../http/app.js";
import { CoreHttpIdentityDirectory } from "../http/core-identity-directory.js";
import { DeliveryStoreOrderVerifier } from "../http/delivery-store-order-verifier.js";
import { ALL_MARKETPLACE_SCOPES, createTestKeyRegistry, signFor } from "./service-identity-support.js";
import { DATABASE_URL, MODERATOR, OTHER_OWNER, OWNER, resetData, seedLeafCategory, setupPostgres, type PgFixture } from "./pg-harness.js";

/** OS variables the relay child process needs to start; not configuration. */
const INHERITED_OS_ENV = new Set(["PATH", "HOME"]);
const CORE_URL = process.env.WASLA_CORE_E2E_URL;
const CORE_ORG = process.env.WASLA_CORE_E2E_ORG;
const MARKET_TOKEN = process.env.WASLA_CORE_E2E_MARKET_TOKEN;
const OPERATOR_TOKEN = process.env.WASLA_CORE_E2E_OPERATOR_TOKEN;
const ENABLED = Boolean(CORE_URL && CORE_ORG && MARKET_TOKEN && OPERATOR_TOKEN && DATABASE_URL);

if (process.env.WASLA_CORE_E2E_REQUIRED === "1" && !ENABLED) {
  const missing = Object.entries({
    WASLA_CORE_E2E_URL: CORE_URL,
    WASLA_CORE_E2E_ORG: CORE_ORG,
    WASLA_CORE_E2E_MARKET_TOKEN: MARKET_TOKEN,
    WASLA_CORE_E2E_OPERATOR_TOKEN: OPERATOR_TOKEN,
    DATABASE_URL,
  })
    .filter(([, v]) => !v)
    .map(([k]) => k);
  throw new Error(`WASLA_CORE_E2E_REQUIRED=1 but the real-CORE environment is incomplete (missing: ${missing.join(", ")}) — refusing to skip`);
}

const run = promisify(execFile);
const SERVICE_DIR = fileURLToPath(new URL("../..", import.meta.url));
const CATEGORY = "electronics-phones";
const CUSTOMER = "WS-2000000101";
const CUSTOMER_LATE = "WS-2000000102";
const ADMIN = "WS-9000000109";
const HOUR = 3_600_000;
/** The owner-approved self-service window (directive §4.2), read as the deployment reads it. */
const WINDOW_TEXT = "72";

class MovableClock implements Clock {
  constructor(private current: string) {}
  now(): string {
    return this.current;
  }
  set(iso: string): void {
    this.current = iso;
  }
}

let keySeed = 0;
const idemKey = () => `idem-crcore-${randomUUID()}-${++keySeed}`;

/** Delivery stand-in (CLM-0765): a loopback HTTP server holding completed store orders. */
const storeOrders = new Map<string, Record<string, unknown>>();
let orderSeed = 0;
function completedOrder(customer: string, storeSlug: string): string {
  const publicId = `WS-5${String(++orderSeed).padStart(9, "0")}`;
  storeOrders.set(publicId, {
    public_id: publicId,
    customer_ref: customer,
    store_slug: storeSlug,
    fulfillment_state: "delivered",
    payment_state: "captured",
  });
  return publicId;
}

describe.skipIf(!ENABLED)("ADR-078 · customer reviews ⇄ real WASLA CORE over HTTP", () => {
  let pg: PgFixture;
  let app: FastifyInstance;
  let base: string;
  let keys: ReturnType<typeof createTestKeyRegistry>;
  let signingKey: UserAssertionSigningKey;
  let clock: MovableClock;
  let delivery: Server;
  const core = ENABLED ? new CoreClient({ baseUrl: CORE_URL!, serviceToken: MARKET_TOKEN!, allowInsecureHttp: true, retryBaseDelayMs: 10 }) : (null as unknown as CoreClient);

  beforeAll(async () => {
    pg = await setupPostgres();
    await resetData(pg.pool);
    await seedLeafCategory(pg.stores, CATEGORY);
    clock = new MovableClock(new Date().toISOString());
    const deps = { uow: new MarketplaceUnitOfWork(pg.db), clock, coreIdentities: new CoreHttpIdentityDirectory(core) };
    keys = createTestKeyRegistry();
    const { privateKey, publicKey } = generateKeyPairSync("ed25519");
    signingKey = userAssertionSigningKey("ua-core-e2e", privateKey);
    const publicKeys = userAssertionPublicKeysFromEnv({
      WASLA_USER_ASSERTION_PUBLIC_KEYS: JSON.stringify({ "ua-core-e2e": publicKey.export({ type: "spki", format: "der" }).toString("base64") }),
    });
    delivery = createServer((req, res) => {
      const order = storeOrders.get(decodeURIComponent((req.url ?? "").replace(/^\/store-orders\//u, "")));
      res.writeHead(order === undefined ? 404 : 200, { "content-type": "application/json" });
      res.end(JSON.stringify(order ?? { code: "DELIVERY_STORE_ORDER_NOT_FOUND" }));
    });
    await new Promise<void>((resolve) => delivery.listen(0, "127.0.0.1", resolve));
    const deliveryBase = `http://127.0.0.1:${(delivery.address() as AddressInfo).port}`;
    app = createMarketplaceApp({
      mode: "postgres",
      services: {
        stores: new MarketplaceStoreService(deps),
        products: new MarketplaceProductService(deps),
        catalog: new MarketplaceCatalogService(deps),
        customerReviews: new MarketplaceCustomerReviewService({
          ...deps,
          reviewRevisionWindowHours: parseReviewRevisionWindowHours(WINDOW_TEXT)!,
          coreOrganizationId: CORE_ORG!,
          storeOrders: new DeliveryStoreOrderVerifier({ baseUrl: deliveryBase, signRequest: () => ({}) }),
        }),
      },
      serviceIdentity: { keys, replayGuard: new InMemoryServiceTokenReplayGuard(), userAssertion: { mode: "enforce", publicKeys } },
    });
    await app.listen({ host: "127.0.0.1", port: 0 });
    base = `http://127.0.0.1:${(app.server.address() as AddressInfo).port}`;
  }, 60_000);

  afterAll(async () => {
    await app?.close();
    await new Promise<void>((resolve) => (delivery === undefined ? resolve() : delivery.close(() => resolve())));
    await pg?.close();
  });

  async function call(
    method: "GET" | "POST" | "PUT",
    path: string,
    opts: { obo?: string; body?: unknown; assertionFor?: string; scopes?: readonly string[] } = {},
  ): Promise<{ status: number; json: any }> {
    const headers: Record<string, string> = {
      ...signFor(method, path, {
        keys,
        serviceName: "partner-bot",
        scopes: opts.scopes ?? ALL_MARKETPLACE_SCOPES,
        ...(opts.obo === undefined ? {} : { onBehalfOfPublicId: opts.obo }),
      }),
      ...(opts.assertionFor === undefined
        ? {}
        : {
            [USER_ASSERTION_HEADER]: mintUserAssertion({
              key: signingKey,
              sub: opts.assertionFor,
              act: "store_staff",
              chn: "telegram",
              via: "partner-bot",
              aud: ["marketplace"],
              now: new Date(),
            }).assertion,
          }),
      ...(method === "GET" ? {} : { "idempotency-key": idemKey(), "content-type": "application/json" }),
    };
    const res = await fetch(`${base}${path}`, {
      method,
      headers,
      ...(opts.body === undefined ? {} : { body: JSON.stringify(opts.body) }),
    });
    const text = await res.text();
    return { status: res.status, json: text === "" ? undefined : JSON.parse(text) };
  }

  /** A CORE identity created by CORE itself (Telegram channel resolve), never invented here. */
  async function coreIdentity(): Promise<string> {
    const resolved = await core.resolveIdentity({ channel_type: "telegram", external_id: String(100000 + Math.floor(Math.random() * 1e9)) });
    return resolved.identity_id;
  }

  /** One active store per owner is a MARKET rule, so each scenario brings its own MARKET owner. */
  async function approvedStoreLinkedTo(slug: string, coreOwner: string, marketOwner: string): Promise<void> {
    const registered = await call("POST", "/stores", {
      obo: marketOwner,
      assertionFor: marketOwner,
      body: { owner_public_id: marketOwner, store_slug: slug, title_ar: "متجر تكامل", category_slug: CATEGORY },
    });
    expect(registered.status, JSON.stringify(registered.json)).toBe(201);
    const linked = await call("PUT", `/stores/${slug}/core-owner`, { obo: marketOwner, assertionFor: marketOwner, body: { core_owner_identity_id: coreOwner } });
    expect(linked.status, JSON.stringify(linked.json)).toBe(200);
    const requested = await call("POST", `/stores/${slug}/review-requests`, { obo: marketOwner, assertionFor: marketOwner, body: { requested_by_public_id: marketOwner } });
    expect(requested.status, JSON.stringify(requested.json)).toBe(201);
    const decided = await call("POST", `/stores/${slug}/decisions`, {
      body: { decision: "approved", actor_type: "moderator", actor_public_id: MODERATOR },
    });
    expect(decided.status, JSON.stringify(decided.json)).toBe(201);
  }

  /** The shipped relay command, in its own process, configured only by environment. */
  async function relayOnce(): Promise<string> {
    const { stdout } = await run("node", ["--import", "tsx", "src/http/review-relay-cli.ts"], {
      cwd: SERVICE_DIR,
      env: {
        // Only the OS basics are inherited (as idempotency-sweep-cli does with the whole
        // environment); everything the relay reads is named below.
        ...Object.fromEntries(Object.entries(process.env).filter(([key]) => INHERITED_OS_ENV.has(key))),
        NODE_ENV: "test",
        DATABASE_URL: DATABASE_URL!,
        WASLA_CORE_URL: CORE_URL!,
        WASLA_CORE_SERVICE_TOKEN: MARKET_TOKEN!,
        WASLA_CORE_ALLOW_INSECURE_HTTP: "1",
      },
      timeout: 60_000,
    });
    return stdout.trim();
  }

  async function standing(subject: string): Promise<ReputationStanding> {
    return await core.getReputation(OPERATOR_TOKEN!, { subject_type: "identity", subject_id: subject, organization_id: CORE_ORG! });
  }

  /** CORE folds inbound events on its relay's cadence; wait for the expected shape, bounded. */
  async function standingUntil(subject: string, expected: Partial<ReputationStanding>): Promise<ReputationStanding> {
    const deadline = Date.now() + 30_000;
    let last: ReputationStanding | undefined;
    while (Date.now() < deadline) {
      last = await standing(subject);
      if (Object.entries(expected).every(([k, v]) => (last as unknown as Record<string, unknown>)[k] === v)) return last;
      await new Promise((r) => setTimeout(r, 200));
    }
    throw new Error(`CORE standing did not reach ${JSON.stringify(expected)}; last: ${JSON.stringify(last)}`);
  }

  async function localSignals(reviewId: string) {
    const { rows } = await pg.pool.query<{ event_type: string; review_reference: string; status: string; attempts: number }>(
      `SELECT event_type, review_reference, status, attempts FROM customer_review_core_signals WHERE review_id = $1 ORDER BY signal_sequence`,
      [reviewId],
    );
    return rows;
  }

  it("submit → amend (inside 72 h) → redelivery → retract: CORE's standing follows MARKET exactly", async () => {
    const owner = await coreIdentity();
    const slug = `core-e2e-${randomUUID().slice(0, 8)}`;
    await approvedStoreLinkedTo(slug, owner, OWNER);
    expect(await standing(owner)).toMatchObject({ signal_count: 0, rating_count: 0, average_rating_milli: null });

    // MARKET's clock is moved back, never forward: the relay runs on the system
    // clock, so a signal stamped in the future would (rightly) not yet be due.
    clock.set(new Date(Date.now() - 71 * HOUR).toISOString());
    const secretText = `نصٌّ خاصٌّ بالسوق ${randomUUID()}`;
    const submitted = await call("POST", `/stores/${slug}/customer-reviews`, { obo: CUSTOMER, body: { order_public_id: completedOrder(CUSTOMER, slug), rating: 4, body: secretText } });
    expect(submitted.status, JSON.stringify(submitted.json)).toBe(201);
    const reviewId: string = submitted.json.review_id;

    expect(await relayOnce()).toBe("review relay · claimed=1 submitted=1 retried=0 dead_lettered=0");
    expect(await standingUntil(owner, { rating_count: 1 })).toMatchObject({ signal_count: 1, rating_count: 1, rating_sum: 4, retracted_count: 0, average_rating_milli: 4000 });

    // Now = 71 h after the first submission: still inside the owner-approved window.
    clock.set(new Date().toISOString());
    const amended = await call("POST", `/stores/${slug}/customer-reviews/${reviewId}/amend`, { obo: CUSTOMER, body: { expected_revision: 1, rating: 2 } });
    expect(amended.status, JSON.stringify(amended.json)).toBe(200);
    expect(await relayOnce()).toBe("review relay · claimed=2 submitted=2 retried=0 dead_lettered=0");
    expect(await standingUntil(owner, { retracted_count: 1, rating_sum: 2 })).toMatchObject({
      signal_count: 2,
      retracted_count: 1,
      rating_count: 1,
      rating_sum: 2,
      average_rating_milli: 2000,
    });

    // Redelivery: the same event ids sent again must change nothing in CORE.
    await pg.pool.query(`UPDATE customer_review_core_signals SET status = 'pending', submitted_at = NULL WHERE review_id = $1`, [reviewId]);
    expect(await relayOnce()).toBe("review relay · claimed=3 submitted=3 retried=0 dead_lettered=0");
    await new Promise((r) => setTimeout(r, 1500));
    expect(await standing(owner)).toMatchObject({ signal_count: 2, retracted_count: 1, rating_count: 1, rating_sum: 2 });

    const retracted = await call("POST", `/stores/${slug}/customer-reviews/${reviewId}/retract`, { obo: CUSTOMER, body: { expected_revision: 2 } });
    expect(retracted.status, JSON.stringify(retracted.json)).toBe(200);
    expect(await relayOnce()).toBe("review relay · claimed=1 submitted=1 retried=0 dead_lettered=0");
    expect(await standingUntil(owner, { retracted_count: 2 })).toMatchObject({ signal_count: 2, retracted_count: 2, rating_count: 0, rating_sum: 0, average_rating_milli: null });

    expect((await localSignals(reviewId)).map((s) => [s.event_type, s.review_reference, s.status])).toEqual([
      ["market.review.rated", `${reviewId}:1`, "submitted"],
      ["market.review.retracted", `${reviewId}:1`, "submitted"],
      ["market.review.rated", `${reviewId}:2`, "submitted"],
      ["market.review.retracted", `${reviewId}:2`, "submitted"],
    ]);

    // The review text is MARKET's: it is nowhere in what CORE holds.
    const signals = await fetch(`${CORE_URL}/v1/reputation/identity/${owner}/signals?organization_id=${CORE_ORG}`, {
      headers: { authorization: `Bearer ${OPERATOR_TOKEN}` },
    });
    expect(signals.status).toBe(200);
    const signalsText = await signals.text();
    expect(signalsText).toContain(`${reviewId}:1`);
    expect(signalsText).not.toContain(secretText);
  }, 60_000);

  it("after 72 h the reviewer is refused and nothing reaches CORE; the administrative path still does", async () => {
    const owner = await coreIdentity();
    const slug = `core-e2e-${randomUUID().slice(0, 8)}`;
    await approvedStoreLinkedTo(slug, owner, OTHER_OWNER);

    clock.set(new Date(Date.now() - 73 * HOUR).toISOString());
    const submitted = await call("POST", `/stores/${slug}/customer-reviews`, { obo: CUSTOMER_LATE, body: { order_public_id: completedOrder(CUSTOMER_LATE, slug), rating: 5 } });
    expect(submitted.status, JSON.stringify(submitted.json)).toBe(201);
    const reviewId: string = submitted.json.review_id;
    expect(await relayOnce()).toBe("review relay · claimed=1 submitted=1 retried=0 dead_lettered=0");
    await standingUntil(owner, { rating_count: 1, rating_sum: 5 });

    clock.set(new Date().toISOString());
    const late = await call("POST", `/stores/${slug}/customer-reviews/${reviewId}/amend`, { obo: CUSTOMER_LATE, body: { expected_revision: 1, rating: 1 } });
    expect(late.status, JSON.stringify(late.json)).toBe(422);
    expect(late.json.error.code).toBe("CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED");
    expect(late.json.error.details).toMatchObject({
      window_hours: 72,
      window_closed_at: new Date(Date.parse(submitted.json.submitted_at) + 72 * HOUR).toISOString(),
    });
    const lateRetract = await call("POST", `/stores/${slug}/customer-reviews/${reviewId}/retract`, { obo: CUSTOMER_LATE, body: { expected_revision: 1 } });
    expect(lateRetract.status).toBe(422);
    expect(lateRetract.json.error.code).toBe("CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED");
    expect(await localSignals(reviewId)).toHaveLength(1);
    expect(await relayOnce()).toBe("review relay · claimed=0 submitted=0 retried=0 dead_lettered=0");

    // Without the moderate scope the administrative route is closed.
    const noScope = await call("POST", `/stores/${slug}/customer-reviews/${reviewId}/admin-revisions`, {
      obo: ADMIN,
      scopes: ALL_MARKETPLACE_SCOPES.filter((s) => s !== "marketplace:customer-review:moderate"),
      body: { action: "amended", expected_revision: 1, reason_code: "reviewer_request_after_window", rating: 1 },
    });
    expect(noScope.status).toBe(403);

    const admin = await call("POST", `/stores/${slug}/customer-reviews/${reviewId}/admin-revisions`, {
      obo: ADMIN,
      body: { action: "amended", expected_revision: 1, reason_code: "reviewer_request_after_window", rating: 1 },
    });
    expect(admin.status, JSON.stringify(admin.json)).toBe(200);
    expect(await relayOnce()).toBe("review relay · claimed=2 submitted=2 retried=0 dead_lettered=0");
    expect(await standingUntil(owner, { retracted_count: 1, rating_sum: 1 })).toMatchObject({ signal_count: 2, retracted_count: 1, rating_count: 1, rating_sum: 1 });

    const trail = await call("GET", `/stores/${slug}/customer-reviews/${reviewId}/revisions`);
    expect(trail.status).toBe(200);
    expect(trail.json.revisions).toEqual([
      expect.objectContaining({ revision: 2, action: "amended", actor_type: "admin", actor_public_id: ADMIN, admin_reason_code: "reviewer_request_after_window", previous_rating: 5, new_rating: 1 }),
    ]);
  }, 60_000);
});
