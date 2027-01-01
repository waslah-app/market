/**
 * CLM-0896 — حدُّ الشركاء: الفاعلُ من مصدرٍ موقَّع، والسلطةُ قبلَ التعليق، والإصدارُ معطَّلٌ
 * حتى يوجدَ مسارُ مصادقةٍ بالمفتاح، والإعدادُ الجزئيُّ لهويّةِ الخدمةِ يُرفَضُ عندَ التركيب.
 *
 * كلُّ حالةٍ هنا تُثبتُ سلوكًا عبرَ `createPartnersApp` بتوقيعِ خدمةٍ حقيقيٍّ — لا قراءةَ شيفرة.
 * الحالاتُ المعلَّمةُ «قبلَ الإصلاحِ تفشل» فشلت فعلًا على الرأسِ السابقِ (انظر دليلَ الاختبار).
 */
import { describe, expect, it } from "vitest";

import {
  InMemoryServiceTokenReplayGuard,
  ServiceAuthKeyRegistry,
  serviceAuthHeaders,
} from "@wasla/service-auth";

import { createPartnersApp, type PartnerAppOptions } from "../http/app.js";
import { PARTNERS_SCOPES } from "../http/service-identity.js";
import type { ApiCredential, AuditEntry, LifecycleState } from "../domain/lifecycle.js";
import type { PartnerLifecycleEntry } from "../ports.js";

const STORE_A = "store-a";
const STORE_B = "store-b";
const OWNER_A = "CUS-OWNER-A";
const MANAGER_A = "CUS-MANAGER-A";
const OUTSIDER = "CUS-OUTSIDER";
const MODERATOR = "ADM-MODERATOR";
const CRED_B = "cred-of-store-b";
const CLAIM = "marketplace:store:review:decide";

const keys = new ServiceAuthKeyRegistry({
  activeKid: "k1",
  keys: [{ kid: "k1", secret: "partners-boundary-secret-0123456789abcdef", status: "active" }],
});

function signed(method: string, path: string, scopes: readonly string[], obo?: string): Record<string, string> {
  return serviceAuthHeaders({
    serviceName: "wasla-admin-portal",
    audience: "partners",
    method,
    path,
    scopes,
    keys,
    now: new Date(),
    ...(obo === undefined ? {} : { onBehalfOfPublicId: obo }),
  });
}

/** obo موقَّعٌ + الترويسةُ القديمةُ بالقيمةِ نفسِها: كي لا يُرفَضَ الطلبُ على الرأسِ السابقِ لسببٍ آخر. */
function asActor(method: string, path: string, scopes: readonly string[], who: string): Record<string, string> {
  return { "x-wasla-principal": who, ...signed(method, path, scopes, who) };
}

function entry(storeId: string, state: LifecycleState): PartnerLifecycleEntry {
  return {
    tenantStoreId: storeId,
    state,
    slaTier: "standard",
    suspendedReason: null,
    suspendedAt: null,
    offboardedAt: null,
    createdAt: "2026-01-01T00:00:00.000Z",
    updatedAt: "2026-01-01T00:00:00.000Z",
  };
}

function cred(id: string, storeId: string): ApiCredential {
  return {
    credentialId: id,
    tenantStoreId: storeId,
    issuedByPublicId: "x",
    keyPrefix: "wsk_",
    scopes: [],
    state: "active",
    createdAt: "2026-01-01T00:00:00.000Z",
    revokedAt: null,
  } as ApiCredential;
}

interface Rig {
  app: ReturnType<typeof createPartnersApp>;
  audit: Array<Omit<AuditEntry, "createdAt">>;
  revoked: string[];
  created: number;
  transitions: Array<{ storeId: string; to: string }>;
  authorityAsked: Array<{ publicId: string; claim: string }>;
  lifecycle: Map<string, PartnerLifecycleEntry>;
  options: PartnerAppOptions;
}

function rig(opts: { moderators?: readonly string[] } = {}): Rig {
  const r: Omit<Rig, "app" | "options"> = {
    audit: [],
    revoked: [],
    created: 0,
    transitions: [],
    authorityAsked: [],
    lifecycle: new Map([
      [STORE_A, entry(STORE_A, "active")],
      [STORE_B, entry(STORE_B, "active")],
    ]),
  };
  const creds = new Map([[CRED_B, cred(CRED_B, STORE_B)]]);
  const staff = new Map([
    [`${STORE_A}:${OWNER_A}`, "owner"],
    [`${STORE_A}:${MANAGER_A}`, "manager"],
  ]);
  const options = {
    logger: false,
    staffPort: {
      async isStoreStaff(storeId: string, memberPublicId: string) {
        const role = staff.get(`${storeId}:${memberPublicId}`);
        return role ? { storeId, memberPublicId, role, state: "active" } : null;
      },
    },
    credentialStore: {
      async create(input: { tenantStoreId: string }) {
        r.created += 1;
        return cred("new", input.tenantStoreId);
      },
      async listByTenant(storeId: string) {
        return [...creds.values()].filter((c) => c.tenantStoreId === storeId);
      },
      // التوقيعُ الجديدُ والقديمُ معًا: الثالثُ إن وُجدَ هو المتجرُ المقيِّد.
      async revoke(id: string, a: string, b?: string) {
        const tenant = b === undefined ? undefined : a;
        const c = creds.get(id);
        if (!c || (tenant !== undefined && c.tenantStoreId !== tenant)) return null;
        r.revoked.push(id);
        return c;
      },
      async findByHash() {
        return null;
      },
    },
    webhookStore: {
      async create() { throw new Error("x"); },
      async listByTenant() { return []; },
      async delete() { return null; },
      async pause() { return null; },
    },
    usageStore: {
      async incrementApiCalls() { throw new Error("x"); },
      async incrementWebhookDeliveries() { throw new Error("x"); },
      async get() { return null; },
    },
    auditStore: {
      async append(e: Omit<AuditEntry, "createdAt">) {
        r.audit.push(e);
        return { ...e, createdAt: "t" };
      },
      async listByTenant() { return []; },
    },
    lifecycleStore: {
      async get(storeId: string) { return r.lifecycle.get(storeId) ?? null; },
      async create() { throw new Error("x"); },
      async transition(storeId: string, to: LifecycleState) {
        r.transitions.push({ storeId, to });
        const next = { ...entry(storeId, to) };
        r.lifecycle.set(storeId, next);
        return next;
      },
    },
    serviceIdentity: { keys, replayGuard: new InMemoryServiceTokenReplayGuard() },
    ...(opts.moderators === undefined
      ? {}
      : {
          moderationAuthority: {
            async holdsClaim(publicId: string, claim: string) {
              r.authorityAsked.push({ publicId, claim });
              return opts.moderators!.includes(publicId);
            },
          },
        }),
  } as unknown as PartnerAppOptions;
  return { ...r, options, app: createPartnersApp(options) } as Rig;
}

describe("CLM-0896 · الفاعلُ من obo الموقَّعِ لا من ترويسةٍ حرّة", () => {
  it("ترويسةٌ مُلفَّقةٌ برمزٍ صالحٍ بلا obo لا تُنتجُ فاعلًا: 403 ولا إبطال (قبلَ الإصلاحِ: 204)", async () => {
    const r = rig();
    const path = `/partners/credentials/${CRED_B}`;
    const res = await r.app.inject({
      method: "DELETE",
      url: path,
      headers: { "x-wasla-principal": OWNER_A, ...signed("DELETE", path, [PARTNERS_SCOPES.credentialRevoke]) },
      payload: { storeId: STORE_A },
    });
    expect(res.statusCode).toBe(403);
    expect(r.revoked).toEqual([]);
    expect(r.audit).toEqual([]);
  });

  it("الفاعلُ في التدقيقِ هو obo الموقَّعُ ولو حملت الترويسةُ غيرَه (قبلَ الإصلاحِ: الترويسة)", async () => {
    const r = rig({ moderators: [MODERATOR] });
    const res = await r.app.inject({
      method: "POST",
      url: "/partners/lifecycle/suspend",
      headers: {
        "x-wasla-principal": OWNER_A,
        ...signed("POST", "/partners/lifecycle/suspend", [PARTNERS_SCOPES.lifecycleSuspend], MODERATOR),
      },
      payload: { storeId: STORE_A, reason: "سببٌ" },
    });
    expect(res.statusCode).toBe(200);
    expect(r.audit[0]?.actorPublicId).toBe(MODERATOR);
  });
});

describe("CLM-0896 · الإبطالُ مقيَّدٌ بمتجرِ الفاعل", () => {
  it("مديرُ المتجرِ A لا يُبطلُ مفتاحَ المتجرِ B بإرسالِ storeId=A (قبلَ الإصلاحِ: 204 وأُبطِل)", async () => {
    const r = rig();
    const path = `/partners/credentials/${CRED_B}`;
    const res = await r.app.inject({
      method: "DELETE",
      url: path,
      headers: asActor("DELETE", path, [PARTNERS_SCOPES.credentialRevoke], MANAGER_A),
      payload: { storeId: STORE_A },
    });
    expect(res.statusCode).not.toBe(204);
    expect(r.revoked).toEqual([]);
    expect(r.audit).toEqual([]);
  });
});

describe("CLM-0896 · التعليقُ وإعادةُ التنشيطِ يتطلّبانِ marketplace:store:review:decide", () => {
  for (const [route, from] of [
    ["/partners/lifecycle/suspend", "active"],
    ["/partners/lifecycle/reinstate", "suspended"],
  ] as const) {
    const scope = route.endsWith("suspend") ? PARTNERS_SCOPES.lifecycleSuspend : PARTNERS_SCOPES.lifecycleReinstate;

    it(`${route}: مالكُ المتجرِ نفسُهُ مرفوضٌ 403 بلا انتقال (قبلَ الإصلاحِ: 200)`, async () => {
      const r = rig({ moderators: [MODERATOR] });
      r.lifecycle.set(STORE_A, entry(STORE_A, from));
      const res = await r.app.inject({
        method: "POST",
        url: route,
        headers: asActor("POST", route, [scope], OWNER_A),
        payload: { storeId: STORE_A, reason: "سبب" },
      });
      expect(res.statusCode).toBe(403);
      expect((res.json() as { error: { code: string } }).error.code).toBe("AUTHZ_FORBIDDEN");
      expect(r.transitions).toEqual([]);
      expect(r.authorityAsked).toEqual([{ publicId: OWNER_A, claim: CLAIM }]);
    });

    it(`${route}: بلا منفذِ سلطةٍ مركَّبٍ (الإنتاجُ اليوم) يُرفَضُ الجميعُ 403 — فشلٌ مغلق`, async () => {
      const r = rig();
      r.lifecycle.set(STORE_A, entry(STORE_A, from));
      const res = await r.app.inject({
        method: "POST",
        url: route,
        headers: asActor("POST", route, [scope], MODERATOR),
        payload: { storeId: STORE_A, reason: "سبب" },
      });
      expect(res.statusCode).toBe(403);
      expect(r.transitions).toEqual([]);
    });

    it(`${route}: من يحملُ المطالبةَ ينجح (ضابطٌ موجب)`, async () => {
      const r = rig({ moderators: [MODERATOR] });
      r.lifecycle.set(STORE_A, entry(STORE_A, from));
      const res = await r.app.inject({
        method: "POST",
        url: route,
        headers: asActor("POST", route, [scope], MODERATOR),
        payload: { storeId: STORE_A, reason: "سبب" },
      });
      expect(res.statusCode).toBe(200);
      expect(r.transitions).toHaveLength(1);
    });
  }
});

describe("CLM-0896 · إصدارُ مفاتيحِ API معطَّلٌ حتى يوجدَ مسارُ مصادقةٍ بالمفتاح", () => {
  it("مالكٌ موقَّعٌ بصلاحيّةِ الإصدار: 403 ولا مفتاحَ يُنشأ (قبلَ الإصلاحِ: 201 ومفتاحٌ لا يعملُ في أيِّ مسار)", async () => {
    const r = rig();
    const res = await r.app.inject({
      method: "POST",
      url: "/partners/credentials",
      headers: asActor("POST", "/partners/credentials", [PARTNERS_SCOPES.credentialIssue], OWNER_A),
      payload: { storeId: STORE_A, scopes: [] },
    });
    expect(res.statusCode).toBe(403);
    expect(r.created).toBe(0);
    expect(res.body).not.toContain("wsk_");
  });
});

describe("CLM-0896 · قراءةُ المفاتيحِ لعضوِ المتجرِ وحدَه", () => {
  it("بلا obo: 403 بحالةِ HTTP لا 200 بجسمٍ يقولُ 401 (قبلَ الإصلاحِ: 200)", async () => {
    const r = rig();
    const url = `/partners/credentials?storeId=${STORE_B}`;
    const res = await r.app.inject({ method: "GET", url, headers: { "x-wasla-principal": OUTSIDER, ...signed("GET", url, [PARTNERS_SCOPES.credentialRead]) } });
    expect(res.statusCode).toBe(403);
    expect(res.body).not.toContain(CRED_B);
  });

  it("غيرُ عضوٍ موقَّعٌ لا يرى مفاتيحَ متجرٍ آخر: 403 (قبلَ الإصلاحِ: 200 والقائمة)", async () => {
    const r = rig();
    const url = `/partners/credentials?storeId=${STORE_B}`;
    const res = await r.app.inject({ method: "GET", url, headers: asActor("GET", url, [PARTNERS_SCOPES.credentialRead], OUTSIDER) });
    expect(res.statusCode).toBe(403);
    expect(res.body).not.toContain(CRED_B);
  });
});

describe("CLM-0896 · هويّةُ الخدمةِ لا تُعطَّلُ صامتةً بإعدادٍ جزئيّ", () => {
  it("keys بلا replayGuard يرمي عندَ التركيبِ (قبلَ الإصلاحِ: تطبيقٌ بلا هويّةِ خدمة)", () => {
    expect(() =>
      createPartnersApp({
        ...rig().options,
        serviceIdentity: { keys },
      } as unknown as PartnerAppOptions),
    ).toThrow();
  });
});
