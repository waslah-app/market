/**
 * ADR-060 · CLM-0823: the declared forwarder on `GET /store-orders/:orderPublicId`.
 *
 * `via` in a user assertion is the service that minted it from `identity` — one of
 * `customer-bot`, `driver-bot`, `partner-bot` (`ASSERTION_ACTOR_BY_CALLER`). A
 * service reading another party's flow presents that assertion unchanged, so its
 * own service name cannot equal `via`. Without a declared forwarder the read is
 * refused with `via_not_allowed` → 403 `AUTHZ_USER_ASSERTION_MISMATCH`, which is
 * what `marketplace` hit when verifying a completed purchase in `enforce`.
 *
 * These tests hold the boundary to the three outcomes that matter, in `enforce`:
 * - the declared forwarder, presenting the customer's own assertion, is accepted;
 * - the same caller presenting another customer's assertion still gets 404 — the
 *   forwarder widens who may present, not whose data may be read;
 * - a service that is not declared is refused with 403, so the entry is a named
 *   permission and not an open door.
 */

import { describe, expect, it } from "vitest";
import { generateKeyPairSync } from "node:crypto";
import type { InjectOptions } from "fastify";

import {
  InMemoryServiceTokenReplayGuard,
  ServiceAuthKeyRegistry,
  serviceAuthHeaders,
  userAssertionPublicKeysFromEnv,
  USER_ASSERTION_HEADER,
  type UserAssertionPublicKeys,
} from "@wasla/service-auth";
import {
  userAssertionSigningKey,
  mintUserAssertion,
  type UserAssertionSigningKey,
} from "@wasla/service-auth/user-assertion";

import { buildDeliveryHttpApp, type DeliveryHttpDeps } from "../http/app.js";
import { DELIVERY_SCOPES, DELIVERY_SERVICE_AUDIENCE } from "../http/service-identity.js";
import {
  CUSTOMER_REF,
  FakeCatalog,
  FakeReadinessProbe,
  FakeReservationPort,
  FakeReservationStore,
  FakeStoreOrderStore,
  PRODUCT_A,
  STORE_SLUG,
  uuidSequence,
} from "./store-order-fakes.js";

const TEST_SERVICE_SECRET = "delivery-test-secret-0123456789abc";
const TEST_ACTIVE_KID = "test-active";
const ALL_SCOPES = Object.values(DELIVERY_SCOPES);
const OTHER_CUSTOMER = "WS-0000000099" as typeof CUSTOMER_REF;
const NOW = "2026-10-05T18:00:00.000Z";

let idempotencyCounter = 0;
function idempotencyKey(): string {
  idempotencyCounter += 1;
  return `forwarding-test-key-${String(idempotencyCounter).padStart(6, "0")}`;
}

function createTestKeyRegistry(): ServiceAuthKeyRegistry {
  return new ServiceAuthKeyRegistry({
    keys: [{ kid: TEST_ACTIVE_KID, secret: TEST_SERVICE_SECRET, status: "active" }],
    activeKid: TEST_ACTIVE_KID,
  });
}

function generateTestKeys(): { signingKey: UserAssertionSigningKey; publicKeys: UserAssertionPublicKeys } {
  const { privateKey, publicKey } = generateKeyPairSync("ed25519");
  const signingKey = userAssertionSigningKey("ua-test", privateKey);
  const spki = publicKey.export({ type: "spki", format: "der" }).toString("base64");
  const publicKeys = userAssertionPublicKeysFromEnv({
    WASLA_USER_ASSERTION_PUBLIC_KEYS: JSON.stringify({ "ua-test": spki }),
  });
  return { signingKey, publicKeys };
}

function buildDeps(): Omit<DeliveryHttpDeps, "serviceIdentity" | "userAssertion"> {
  const store = new FakeStoreOrderStore();
  return {
    readPort: store,
    writePort: store,
    catalogPort: new FakeCatalog(),
    reservationPort: new FakeReservationPort(),
    reservationStore: new FakeReservationStore(),
    readinessPort: new FakeReadinessProbe([]),
    newUuid: uuidSequence(),
    now: () => NOW,
  };
}

interface ForwardingHarness {
  readonly app: ReturnType<typeof buildDeliveryHttpApp>;
  readonly keys: ServiceAuthKeyRegistry;
  readonly signingKey: UserAssertionSigningKey;
}

function buildApp(mode: "off" | "observe" | "enforce"): ForwardingHarness {
  const keys = createTestKeyRegistry();
  const replayGuard = new InMemoryServiceTokenReplayGuard();
  const { signingKey, publicKeys } = generateTestKeys();
  const app = buildDeliveryHttpApp({
    ...buildDeps(),
    serviceIdentity: { keys, replayGuard },
    userAssertion: { mode, publicKeys },
  });
  return { app, keys, signingKey };
}

function signedRequest(
  harness: ForwardingHarness,
  callerService: string,
  method: string,
  url: string,
  options: { obo?: string; assertion?: string; body?: unknown; idempotencyKey?: string } = {},
): InjectOptions {
  const headers = serviceAuthHeaders({
    serviceName: callerService,
    audience: DELIVERY_SERVICE_AUDIENCE,
    method: method.toUpperCase(),
    path: url,
    keys: harness.keys,
    now: new Date(),
    scopes: ALL_SCOPES,
    ...(options.obo !== undefined ? { onBehalfOfPublicId: options.obo } : {}),
  });

  const result: InjectOptions = {
    method: method as InjectOptions["method"],
    url,
    headers: {
      ...headers,
      ...(options.idempotencyKey ? { "idempotency-key": options.idempotencyKey } : {}),
      ...(options.assertion ? { [USER_ASSERTION_HEADER]: options.assertion } : {}),
      ...(options.body !== undefined ? { "content-type": "application/json" } : {}),
    },
  };
  if (options.body !== undefined) {
    result.payload = typeof options.body === "string" ? options.body : JSON.stringify(options.body);
  }
  return result;
}

/** An assertion as the edge mints it: `via` is the bot, never the forwarding service. */
function mintEdgeAssertion(harness: ForwardingHarness, publicId: string): string {
  return mintUserAssertion({
    key: harness.signingKey,
    sub: publicId,
    act: "customer",
    chn: "telegram",
    via: "customer-bot",
    aud: ["delivery"],
    now: new Date(),
  }).assertion;
}

function placementBody(customerRef: string = CUSTOMER_REF): Record<string, unknown> {
  return {
    customer_ref: customerRef,
    store_slug: STORE_SLUG,
    items: [{ product_id: PRODUCT_A, quantity: 1 }],
    delivery_fee_minor_units: 500,
  };
}

async function placeOrder(harness: ForwardingHarness): Promise<string> {
  const res = await harness.app.fastify.inject(
    signedRequest(harness, "customer-bot", "POST", "/store-orders", {
      body: placementBody(),
      obo: CUSTOMER_REF,
      assertion: mintEdgeAssertion(harness, CUSTOMER_REF),
      idempotencyKey: idempotencyKey(),
    }),
  );
  expect(res.statusCode).toBe(201);
  return res.json().public_id as string;
}

describe("Delivery ADR-060 · CLM-0823: declared forwarder on store-order read", () => {
  it("enforce: the declared forwarder presenting the customer's own assertion reads the order", async () => {
    const h = buildApp("enforce");
    const orderPublicId = await placeOrder(h);

    const res = await h.app.fastify.inject(
      signedRequest(h, "marketplace", "GET", `/store-orders/${orderPublicId}`, {
        obo: CUSTOMER_REF,
        assertion: mintEdgeAssertion(h, CUSTOMER_REF),
      }),
    );

    expect(res.statusCode).toBe(200);
    expect(res.json().public_id).toBe(orderPublicId);
    await h.app.close();
  });

  it("enforce: the same caller presenting another customer's assertion still gets 404", async () => {
    const h = buildApp("enforce");
    const orderPublicId = await placeOrder(h);

    const res = await h.app.fastify.inject(
      signedRequest(h, "marketplace", "GET", `/store-orders/${orderPublicId}`, {
        obo: OTHER_CUSTOMER,
        assertion: mintEdgeAssertion(h, OTHER_CUSTOMER),
      }),
    );

    // Ownership is compared to the verified end user, so forwarding widens who may
    // present an assertion — never whose order may be read.
    expect(res.statusCode).toBe(404);
    expect(res.json().error_code).toBe("DELIVERY_ORDER_NOT_FOUND");
    await h.app.close();
  });

  it("enforce: a service that is not a declared forwarder is refused with 403", async () => {
    const h = buildApp("enforce");
    const orderPublicId = await placeOrder(h);

    const res = await h.app.fastify.inject(
      signedRequest(h, "orders", "GET", `/store-orders/${orderPublicId}`, {
        obo: CUSTOMER_REF,
        assertion: mintEdgeAssertion(h, CUSTOMER_REF),
      }),
    );

    expect(res.statusCode).toBe(403);
    expect(res.json().error.code).toBe("AUTHZ_USER_ASSERTION_MISMATCH");
    await h.app.close();
  });

  it("enforce: the declaration is route-scoped — the same forwarder is refused on another asserted route", async () => {
    // `POST /store-orders/:id/cancellation` is `asserted(...)` with no `forwarders`
    // entry. A route-scoped permission means the marketplace name buys nothing here:
    // this is also the proof that removing the declaration yields 403, not a pass.
    const h = buildApp("enforce");
    const orderPublicId = await placeOrder(h);

    const res = await h.app.fastify.inject(
      signedRequest(h, "marketplace", "POST", `/store-orders/${orderPublicId}/cancellation`, {
        obo: CUSTOMER_REF,
        assertion: mintEdgeAssertion(h, CUSTOMER_REF),
        body: {},
        idempotencyKey: idempotencyKey(),
      }),
    );

    expect(res.statusCode).toBe(403);
    expect(res.json().error.code).toBe("AUTHZ_USER_ASSERTION_MISMATCH");
    await h.app.close();
  });

  it("enforce: a forwarder cannot swap the subject — an assertion for another user is 403", async () => {
    // The caller can present an assertion, not edit one: `obo` and `sub` must agree,
    // and a mismatch is a 403 before any order is read.
    const h = buildApp("enforce");
    const orderPublicId = await placeOrder(h);

    const res = await h.app.fastify.inject(
      signedRequest(h, "marketplace", "GET", `/store-orders/${orderPublicId}`, {
        obo: CUSTOMER_REF,
        assertion: mintEdgeAssertion(h, OTHER_CUSTOMER),
      }),
    );

    expect(res.statusCode).toBe(403);
    expect(res.json().error.code).toBe("AUTHZ_USER_ASSERTION_MISMATCH");
    await h.app.close();
  });

  it("enforce: a forwarder cannot swap the audience — an assertion for another service is 403", async () => {
    // `via` may be a bot, but `aud` must name delivery. Retargeting the audience to
    // reach a different service is refused here, so the forwarded token cannot be
    // replayed across boundaries.
    const h = buildApp("enforce");
    const orderPublicId = await placeOrder(h);
    const retargeted = mintUserAssertion({
      key: h.signingKey,
      sub: CUSTOMER_REF,
      act: "customer",
      chn: "telegram",
      via: "customer-bot",
      aud: ["orders"],
      now: new Date(),
    }).assertion;

    const res = await h.app.fastify.inject(
      signedRequest(h, "marketplace", "GET", `/store-orders/${orderPublicId}`, {
        obo: CUSTOMER_REF,
        assertion: retargeted,
      }),
    );

    expect(res.statusCode).toBe(403);
    expect(res.json().error.code).toBe("AUTHZ_USER_ASSERTION_MISMATCH");
    await h.app.close();
  });

  it("enforce: a forwarder cannot swap the actor — a non-customer actor is 403", async () => {
    const h = buildApp("enforce");
    const orderPublicId = await placeOrder(h);
    const wrongActor = mintUserAssertion({
      key: h.signingKey,
      sub: CUSTOMER_REF,
      act: "driver",
      chn: "telegram",
      via: "customer-bot",
      aud: ["delivery"],
      now: new Date(),
    }).assertion;

    const res = await h.app.fastify.inject(
      signedRequest(h, "marketplace", "GET", `/store-orders/${orderPublicId}`, {
        obo: CUSTOMER_REF,
        assertion: wrongActor,
      }),
    );

    expect(res.statusCode).toBe(403);
    expect(res.json().error.code).toBe("AUTHZ_USER_ASSERTION_MISMATCH");
    await h.app.close();
  });

  it("enforce: a forwarder cannot forge the signature — a foreign key is 401", async () => {
    // The forwarder holds no signing key. An assertion signed by another key fails
    // verification before any claim is read, so forwarding cannot mint identity.
    const h = buildApp("enforce");
    const orderPublicId = await placeOrder(h);
    const foreign = generateTestKeys().signingKey;
    const forged = mintUserAssertion({
      key: foreign,
      sub: CUSTOMER_REF,
      act: "customer",
      chn: "telegram",
      via: "customer-bot",
      aud: ["delivery"],
      now: new Date(),
    }).assertion;

    const res = await h.app.fastify.inject(
      signedRequest(h, "marketplace", "GET", `/store-orders/${orderPublicId}`, {
        obo: CUSTOMER_REF,
        assertion: forged,
      }),
    );

    expect(res.statusCode).toBe(401);
    expect(res.json().error.code).toBe("AUTHN_USER_ASSERTION_INVALID");
    await h.app.close();
  });

  it("off: the route still answers without an assertion (compatibility unchanged)", async () => {
    const h = buildApp("off");
    const orderPublicId = await placeOrder(h);

    const res = await h.app.fastify.inject(
      signedRequest(h, "marketplace", "GET", `/store-orders/${orderPublicId}`),
    );

    expect(res.statusCode).toBe(200);
    await h.app.close();
  });
});
