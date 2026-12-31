/**
 * Phase 14 Exit Gate — Partners / Enterprise
 *
 * Five gates that unit tests cannot ask:
 *
 *   1. **Tenant isolation** — Store A staff cannot read or revoke Store B credentials.
 *   2. **Audit trail** — Every credential operation is recorded in the audit log.
 *
 * CLM-0896: the actor is the signed `obo` of a real service token (no free header);
 * API-key issuance is disabled until a production key-auth path exists (403), so
 * credentials are seeded through the store and the gates exercise read/revoke.
 *   3. **SLA proof** — API responses complete within declared SLA tier limits.
 *   4. **Lifecycle enforcement** — Suspended tenant state is visible.
 *   5. **Usage counter** — API usage is tracked per tenant.
 *
 * Skips without DATABASE_URL — `describe.skipIf`.
 *
 * Related Docs: docs/12-testing/PHASE14_EXIT_GATE_E2E.md
 */
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import pg from "pg";
import { createPartnersApp } from "@wasla/partners-service";
import { PgCredentialStore } from "@wasla/partners-service/infrastructure/credential-store";
import { PgWebhookStore } from "@wasla/partners-service/infrastructure/webhook-store";
import { PgUsageStore } from "@wasla/partners-service/infrastructure/usage-store";
import { PgAuditStore } from "@wasla/partners-service/infrastructure/audit-store";
import { PgLifecycleStore } from "@wasla/partners-service/infrastructure/lifecycle-store";
import { PgStoreStaffPort } from "@wasla/partners-service/infrastructure/store-staff-port";
import type { FastifyInstance } from "fastify";
import { InMemoryServiceTokenReplayGuard, ServiceAuthKeyRegistry, serviceAuthHeaders } from "@wasla/service-auth";

const keys = new ServiceAuthKeyRegistry({
  activeKid: "e2e",
  keys: [{ kid: "e2e", secret: "partners-e2e-secret-0123456789abcdef", status: "active" }],
});

function as(who: string, method: string, url: string, scope: string): Record<string, string> {
  return serviceAuthHeaders({
    serviceName: "wasla-admin-portal",
    audience: "partners",
    method,
    path: url,
    scopes: [scope],
    keys,
    now: new Date(),
    onBehalfOfPublicId: who,
  });
}

const PG_ENABLED = !!process.env.DATABASE_URL;

const pool = new pg.Pool({
  connectionString: process.env.DATABASE_URL || "postgres://localhost/partners_e2e",
});

let app: FastifyInstance;

const STORE_A_ID = "aaaaaaaa-0000-4000-8000-000000000001";
const STORE_B_ID = "bbbbbbbb-0000-4000-8000-000000000001";
const STORE_A_STAFF = "store-a-staff-1";
const STORE_B_STAFF = "store-b-staff-1";

async function applySchema() {
  const fs = await import("node:fs");
  const path = await import("node:path");
  const { fileURLToPath } = await import("node:url");
  const schemaPath = path.resolve(
    path.dirname(fileURLToPath(import.meta.url)),
    "../../../../services/partners/contracts/schema.sql",
  );
  const schema = fs.readFileSync(schemaPath, "utf-8");
  await pool.query(schema);
  // Create marketplace_store_staff table for PgStoreStaffPort
  await pool.query(`
    CREATE TABLE IF NOT EXISTS marketplace_store_staff (
      member_public_id TEXT NOT NULL,
      store_id UUID NOT NULL,
      store_slug TEXT NOT NULL,
      role TEXT NOT NULL DEFAULT 'staff',
      state TEXT NOT NULL DEFAULT 'active',
      PRIMARY KEY (store_id, member_public_id)
    );
  `);
}

async function seedStaff(storeId: string, memberPublicId: string, role: string = "owner", state: string = "active") {
  await pool.query(
    "INSERT INTO marketplace_store_staff (store_id, member_public_id, store_slug, role, state) VALUES ($1, $2, $3, $4, $5)",
    [storeId, memberPublicId, `store-${storeId.slice(0, 8)}`, role, state],
  );
}

async function seedLifecycle(storeId: string, state: string) {
  // Set suspended_at/offboarded_at to satisfy check constraints
  const suspendedAt = state === "suspended" ? "NOW()" : "NULL";
  const offboardedAt = state === "offboarded" ? "NOW()" : "NULL";
  await pool.query(
    `INSERT INTO partner_lifecycle (tenant_store_id, state, sla_tier, suspended_at, offboarded_at, created_at, updated_at)
     VALUES ($1, $2, $3, ${suspendedAt}, ${offboardedAt}, NOW(), NOW())
     ON CONFLICT (tenant_store_id) DO UPDATE SET state = EXCLUDED.state, suspended_at = EXCLUDED.suspended_at, offboarded_at = EXCLUDED.offboarded_at, updated_at = NOW()`,
    [storeId, state, "standard"],
  );
}

describe.skipIf(!PG_ENABLED)("Phase 14 Exit Gate — Partners", () => {
  beforeAll(async () => {
    await applySchema();
    await seedStaff(STORE_A_ID, STORE_A_STAFF, "owner", "active");
    await seedStaff(STORE_B_ID, STORE_B_STAFF, "owner", "active");
    await seedLifecycle(STORE_A_ID, "approved");
    await seedLifecycle(STORE_B_ID, "approved");

    const staffPort = new PgStoreStaffPort(pool);
    const credentialStore = new PgCredentialStore(pool);
    const webhookStore = new PgWebhookStore(pool);
    const usageStore = new PgUsageStore(pool);
    const auditStore = new PgAuditStore(pool);
    const lifecycleStore = new PgLifecycleStore(pool);

    app = createPartnersApp({
      staffPort,
      credentialStore,
      webhookStore,
      usageStore,
      auditStore,
      lifecycleStore,
      logger: false,
      serviceIdentity: { keys, replayGuard: new InMemoryServiceTokenReplayGuard() },
    });
    await app.ready();
  });

  afterAll(async () => {
    if (app) await app.close();
    await pool.end();
  });

  describe("Gate 1: Tenant isolation", () => {
    const credA = "cccccccc-0000-4000-8000-00000000000a";
    beforeAll(async () => {
      await new PgCredentialStore(pool).create({
        credentialId: credA,
        tenantStoreId: STORE_A_ID,
        issuedByPublicId: STORE_A_STAFF,
        keyPrefix: "wsk_e2ea",
        keyHash: "sha256:" + "e".repeat(64),
        scopes: [],
        state: "active",
      });
    });

    it("issuance is disabled until a key-auth path exists (403, no key)", async () => {
      const url = "/partners/credentials";
      const res = await app.inject({
        method: "POST",
        url,
        headers: as(STORE_A_STAFF, "POST", url, "partners:credential:issue"),
        payload: { storeId: STORE_A_ID, scopes: ["partners:read"] },
      });
      expect(res.statusCode).toBe(403);
      expect(res.body).not.toContain("wsk_");
    });

    it("Store A staff lists Store A credentials", async () => {
      const url = `/partners/credentials?storeId=${STORE_A_ID}`;
      const res = await app.inject({ method: "GET", url, headers: as(STORE_A_STAFF, "GET", url, "partners:credential:read") });
      expect(res.statusCode).toBe(200);
      expect(JSON.parse(res.body).credentials.map((c: { credentialId: string }) => c.credentialId)).toContain(credA);
    });

    it("Store B staff cannot list Store A credentials (403, not an empty list)", async () => {
      const url = `/partners/credentials?storeId=${STORE_A_ID}`;
      const res = await app.inject({ method: "GET", url, headers: as(STORE_B_STAFF, "GET", url, "partners:credential:read") });
      expect(res.statusCode).toBe(403);
      expect(res.body).not.toContain(credA);
    });

    it("Store B owner cannot revoke Store A credential by naming its own store", async () => {
      const url = `/partners/credentials/${credA}`;
      const res = await app.inject({
        method: "DELETE",
        url,
        headers: as(STORE_B_STAFF, "DELETE", url, "partners:credential:revoke"),
        payload: { storeId: STORE_B_ID },
      });
      expect(res.statusCode).not.toBe(204);
      const row = await pool.query("SELECT state FROM partner_api_credentials WHERE credential_id = $1", [credA]);
      expect(row.rows[0].state).toBe("active");
    });
  });

  describe("Gate 2: Audit trail", () => {
    it("records credential revocation in audit log", async () => {
      const credId = "cccccccc-0000-4000-8000-00000000000b";
      await new PgCredentialStore(pool).create({
        credentialId: credId,
        tenantStoreId: STORE_A_ID,
        issuedByPublicId: STORE_A_STAFF,
        keyPrefix: "wsk_e2eb",
        keyHash: "sha256:" + "f".repeat(64),
        scopes: [],
        state: "active",
      });
      const url = `/partners/credentials/${credId}`;
      const revokeRes = await app.inject({
        method: "DELETE",
        url,
        headers: as(STORE_A_STAFF, "DELETE", url, "partners:credential:revoke"),
        payload: { storeId: STORE_A_ID },
      });
      expect(revokeRes.statusCode).toBe(204);

      const auditUrl = `/partners/audit?storeId=${STORE_A_ID}`;
      const auditRes = await app.inject({ method: "GET", url: auditUrl, headers: as(STORE_A_STAFF, "GET", auditUrl, "partners:audit:read") });
      expect(auditRes.statusCode).toBe(200);
      const auditBody = JSON.parse(auditRes.body);
      const entry = auditBody.entries.find((e: { action: string }) => e.action === "credential.revoked");
      expect(entry).toBeDefined();
      expect(entry.tenantStoreId).toBe(STORE_A_ID);
      expect(entry.actorPublicId).toBe(STORE_A_STAFF);
    });
  });

  describe("Gate 3: SLA proof", () => {
    it("GET /partners/health responds within 100ms", async () => {
      const start = Date.now();
      const res = await app.inject({
        method: "GET",
        url: "/partners/health",
      });
      const elapsed = Date.now() - start;
      expect(res.statusCode).toBe(200);
      expect(elapsed).toBeLessThan(100);
    });

    it("GET /partners/credentials responds within 500ms (standard SLA)", async () => {
      const start = Date.now();
      const res = await app.inject({
        method: "GET",
        url: `/partners/credentials?storeId=${STORE_A_ID}`,
        headers: as(STORE_A_STAFF, "GET", `/partners/credentials?storeId=${STORE_A_ID}`, "partners:credential:read"),
      });
      const elapsed = Date.now() - start;
      expect(res.statusCode).toBe(200);
      expect(elapsed).toBeLessThan(500);
    });
  });

  describe("Gate 4: Lifecycle enforcement", () => {
    it("suspended tenant lifecycle is visible", async () => {
      await seedLifecycle(STORE_B_ID, "suspended");
      const res = await app.inject({
        method: "GET",
        url: `/partners/lifecycle?storeId=${STORE_B_ID}`,
        headers: as(STORE_B_STAFF, "GET", `/partners/lifecycle?storeId=${STORE_B_ID}`, "partners:lifecycle:read"),
      });
      expect(res.statusCode).toBe(200);
      const body = JSON.parse(res.body);
      expect(body.state).toBe("suspended");
    });
  });

  describe("Gate 5: Usage counter", () => {
    it("tracks API call usage for Store A", async () => {
      const res = await app.inject({
        method: "GET",
        url: `/partners/usage?storeId=${STORE_A_ID}`,
        headers: as(STORE_A_STAFF, "GET", `/partners/usage?storeId=${STORE_A_ID}`, "partners:usage:read"),
      });
      expect(res.statusCode).toBe(200);
      const body = JSON.parse(res.body);
      expect(body).toHaveProperty("apiCalls");
      expect(body).toHaveProperty("windowStart");
    });
  });
});
