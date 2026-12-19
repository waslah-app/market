/**
 * حدُّ التشغيل: الملفُّ **الثاني والأخيرُ** الذي يقرأ البيئةَ (مع `db/migrate-cli.ts`).
 *
 * ولمَ ملفّان لا موزّعاً؟ لأنّ `process.env` المقروءةَ في عشرةِ ملفاتٍ تجعل سؤالَ «ما الذي
 * تحتاجه هذه الخدمةُ لتعمل؟» بلا جوابٍ إلّا بمسحِ المستودع، وتجعل اختباراً يمرّ لأنّ متغيّراً
 * بقي في بيئةِ المُشغّل. وحرسُ `__tests__/purity.test.ts` يُثبت أنّ القائمةَ هي هذان الملفان
 * بالضبط، ويُحدَّث **بالاسم** عند إضافةِ ملفٍّ — لا بتوسيعِ نمطٍ ولا بتعطيلِ حرس.
 *
 * ## `DATABASE_URL` الغائبةُ لا تُسقط العمليّة
 *
 * تُشغَّل الخدمةُ في **وضعِ الذاكرة**: كلُّ عمليّةٍ تُجيب `503 MARKETPLACE_UNAVAILABLE` ويبقى
 * `GET /health` ناطقاً بحالتِه. والبديلُ — سقوطٌ عند الإقلاع — يجعل حاضنةً تُعيد التشغيلَ في
 * حلقةٍ بلا مسارِ صحّةٍ يُقرأ، فيقضي المُشغّلُ وقتَه في السجلّات بدل أن يقرأ سبباً في جواب.
 * (سابقتا خدمةِ السمعةِ والاشتراكات.)
 *
 * ولمَ لا تنفيذَ في الذاكرةِ بديلاً؟ لأنّه كان سيكون أخطرَ من غيابه: اختباراتٌ تمرّ عليه، ثمّ
 * سلوكٌ مختلفٌ في الإنتاج، وتاجرٌ يُسجّل متجراً يُنسى عند إعادةِ التشغيل.
 */

import {
  createServiceRequestSigner,
  keyRegistryFromEnv,
  userAssertionConfigFromEnv,
  type ServiceTokenReplayGuard,
  type UserAssertionMode,
  type UserAssertionPublicKeys,
} from "@wasla/service-auth";
import { createServiceTokenReplayGuardFromEnv } from "@wasla/service-auth/replay-store";

import { MARKETPLACE_SERVICE_PORT } from "../domain/contract-sets.js";
import { MarketplaceCatalogService } from "../app/catalog.js";
import { MarketplaceCustomerReviewService } from "../app/customer-reviews.js";
import {
  parseReviewPartialRefundPolicy,
  parseReviewRevisionWindowHours,
  type PartialRefundPolicy,
} from "../domain/customer-review.js";
import { MarketplaceProductService } from "../app/products.js";
import { systemClock } from "../app/runtime.js";
import { MarketplaceStoreService } from "../app/stores.js";
import { CoreHttpIdentityDirectory } from "./core-identity-directory.js";
import { DeliveryStoreOrderVerifier, MARKETPLACE_DELIVERY_STORE_ORDER_SCOPES } from "./delivery-store-order-verifier.js";
import type { StoreOrderVerifier } from "../app/customer-reviews.js";
import { coreClientFromEnv } from "@wasla/core-client";
import type { MarketplaceServiceDeps } from "../app/context.js";
import { createMarketplaceDb } from "../db/client.js";
import { MarketplaceUnitOfWork } from "../db/unit-of-work.js";
import { createMarketplaceApp, type MarketplaceServices } from "./app.js";
import { registerMetrics, instrumentApp, addMetricsEndpoint, startTracing } from "@wasla/observability";
import { attachDatabaseHealth } from "@wasla/resilience";

/** المنفذُ من `PORT` أوّلاً (Render) ثمَّ `MARKETPLACE_SERVICE_PORT` (= 8094). */
function readPort(): number {
  const raw = process.env.PORT ?? process.env.MARKETPLACE_SERVICE_PORT;
  if (raw === undefined || raw.trim() === "") return MARKETPLACE_SERVICE_PORT;
  const port = Number(raw);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error("PORT / MARKETPLACE_SERVICE_PORT غير صالح");
  }
  return port;
}

/**
 * هويّةُ الخدمةِ من البيئةِ — **بلا قيمةٍ افتراضيّةٍ** (`M1-04` · المراجعةُ 29/N).
 *
 * `keyRegistryFromEnv` تقرأُ `WASLA_SERVICE_AUTH_KEYS` وتُلقي عندَ غيابِها أو
 * فسادِها، **فالإقلاعُ يسقطُ هنا** قبلَ أن يستمعَ الحدُّ على منفذٍ. وهذا خلافُ
 * `DATABASE_URL` أعلاهُ عن قصدٍ، والفرقُ ليسَ تناقضاً:
 *
 * - قاعدةٌ غائبةٌ تُنتِجُ خدمةً **تقولُ** `503` صادقةً، والمُشغِّلُ يقرأُ السببَ
 *   في جوابٍ.
 * - مفاتيحُ هويّةٍ غائبةٌ تُنتِجُ حدّاً **مفتوحاً** يُصدِّقُ كلَّ منادٍ بهدوءٍ،
 *   ولا أحدَ يقرأُ شيئاً حتّى يقعَ ما يقعُ. **والصمتُ هنا هوَ العطبُ**، فيُفضَّلُ
 *   وعاءٌ لا يقومُ على حدٍّ يقومُ بلا بوّابٍ (`ADR-020` · `ADR-022`).
 *
 * ومخزنُ آثارِ الإعادةِ **مشترَكٌ بينَ النسخِ** (ADR-035 · إغلاقُ
 * `RISK-0015`): يُبنى من البيئةِ فوقَ Postgres في
 * `createServiceTokenReplayGuardFromEnv`، ولا هبوطَ إلى الذاكرةِ بالسكوتِ —
 * نمطُ الذاكرةِ يُطلَبُ صراحةً ويُرفَضُ في `NODE_ENV=production`.
 */
function serviceIdentityFromEnv(): {
  keys: ReturnType<typeof keyRegistryFromEnv>;
  replayGuard: ServiceTokenReplayGuard;
  userAssertion?: { mode: UserAssertionMode; publicKeys: UserAssertionPublicKeys; skewSeconds?: number };
} {
  // ADR-060 P2 (CLM-0443): `undefined` in `off` mode (the production default) — behaviour unchanged.
  const userAssertion = userAssertionConfigFromEnv(process.env);
  return {
    keys: keyRegistryFromEnv(process.env),
    replayGuard: createServiceTokenReplayGuardFromEnv(process.env),
    ...(userAssertion === undefined ? {} : { userAssertion }),
  };
}

const UUID_TEXT = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * إعداداتُ تقييماتِ العملاء (ADR-078 · CLM-0765) — كلُّها **يُسقط الإقلاعَ** إن حضر فاسداً:
 * مدّةٌ مكتوبةٌ خطأً كانت ستُفهَم شيئاً آخرَ بصمت، ومستأجرٌ مكتوبٌ خطأً كان سيُميت كلَّ إشارة.
 * - `MARKETPLACE_REVIEW_REVISION_WINDOW_HOURS`: غيابُه = 72 (قرارُ المالك، التوجيه §5.2).
 * - `MARKETPLACE_REVIEW_ALLOW_PARTIAL_REFUND`: مهجورٌ بقرارِ المالك 2026-12-20؛ يُقبلُ للتوافقِ لكنّ الاستردادَ الجزئيَّ مرفوضٌ دائماً حتّى يتوفّرَ قياسٌ موثوقٌ للمبلغِ المتبقّي.
 * - `WASLA_CORE_ORGANIZATION_ID`: غيابُه = لا إشاراتِ سمعةٍ جديدةً إلى CORE.
 */
function customerReviewConfigFromEnv(): {
  reviewRevisionWindowHours: number;
  reviewPartialRefundPolicy: PartialRefundPolicy;
  coreOrganizationId?: string;
} {
  const windowHours = parseReviewRevisionWindowHours(process.env.MARKETPLACE_REVIEW_REVISION_WINDOW_HOURS);
  const partialRefund = parseReviewPartialRefundPolicy(process.env.MARKETPLACE_REVIEW_ALLOW_PARTIAL_REFUND);
  const rawOrganization = process.env.WASLA_CORE_ORGANIZATION_ID;
  let coreOrganizationId: string | undefined;
  if (rawOrganization !== undefined && rawOrganization.trim() !== "") {
    if (!UUID_TEXT.test(rawOrganization.trim())) throw new Error("WASLA_CORE_ORGANIZATION_ID must be a UUID");
    coreOrganizationId = rawOrganization.trim().toLowerCase();
  }
  return {
    reviewRevisionWindowHours: windowHours,
    reviewPartialRefundPolicy: partialRefund,
    ...(coreOrganizationId === undefined ? {} : { coreOrganizationId }),
  };
}

/**
 * مُتحقِّقُ الشراءِ (CLM-0765): يُبنى حين يُضبط `DELIVERY_SERVICE_URL`. وغيابُه لا يُسقط الإقلاع —
 * الخدمةُ تخدم المتاجرَ والكتالوجَ والتعديلَ والسحب — لكنّ كلَّ تقييمٍ **جديدٍ** يُجاب
 * `503 MARKETPLACE_UNAVAILABLE`: لا تقييمَ بلا شراءٍ مُتحقَّقٍ منه، ولا تخمين.
 */
function storeOrderVerifierFromEnv(): StoreOrderVerifier | undefined {
  const raw = process.env.DELIVERY_SERVICE_URL;
  if (raw === undefined || raw.trim() === "") return undefined;
  const baseUrl = raw.trim();
  if (!/^https?:\/\/[^\s]+$/u.test(baseUrl)) throw new Error("DELIVERY_SERVICE_URL must be an http(s) URL");
  return new DeliveryStoreOrderVerifier({
    baseUrl,
    signRequest: createServiceRequestSigner({
      serviceName: "marketplace",
      audience: "delivery",
      keys: keyRegistryFromEnv(process.env),
      scopes: MARKETPLACE_DELIVERY_STORE_ORDER_SCOPES,
    }),
  });
}

export async function startMarketplaceServer(): Promise<void> {
  const databaseUrl = process.env.DATABASE_URL;
  const port = readPort();
  const customerReviewConfig = customerReviewConfigFromEnv();
  const host = process.env.MARKETPLACE_SERVICE_HOST ?? "0.0.0.0";

  // M2-08b: Start observability tracing (no-op without OTEL_EXPORTER_OTLP_ENDPOINT)
  const stopTracing = startTracing("marketplace");

  if (databaseUrl === undefined || databaseUrl.trim() === "") {
  const app = createMarketplaceApp({
      mode: "memory",
      logger: true,
      serviceIdentity: serviceIdentityFromEnv(),
    });

  // M2-08b: Wire observability — metrics middleware + /metrics endpoint
  const metrics = registerMetrics("marketplace");
  instrumentApp(app, metrics);
  addMetricsEndpoint(app, metrics);
    for (const signal of ["SIGTERM", "SIGINT"] as const) {
      process.once(signal, () => {
        stopTracing();
        void app.close().then(() => process.exit(0));
      });
    }
    // RISK-0058 · ADR-059: health answers 503 with the real database state when a pool is down.
    attachDatabaseHealth(app, { paths: ["/health"], service: "marketplace" });
    await app.listen({ port, host });
    return;
  }

  const { pool, db } = createMarketplaceDb({ connectionString: databaseUrl });
  // وحدةُ عملٍ بلا `probe`: الخطّافُ أداةُ اختبارٍ تُوقف المعاملةَ بين الدفترِ وإسقاطِه،
  // ومسارُ إنتاجٍ يقبلها كان سيقبل ما يُبطئ معاملةً أو يُفشلها.
  const uow = new MarketplaceUnitOfWork(db);
  // ساعةٌ واحدةٌ تُحقن في الخدماتِ الثلاث: زمنُ القرارِ في الدفترِ وزمنُ فرقِ المخزونِ
  // يُقاسان بنفسِ المصدر، وساعتان مستقلّتان كانتا ستُنتجان فرقاً لا يُفسَّر في سجلّ.
  // D-STORE-IDENTITY: linking a store to its CORE owner requires CORE. Without
  // the Core client the service still runs and still serves stores; it simply
  // refuses to write an owner link it cannot verify (fail closed, never guess).
  const identityDirectory =
    databaseUrl && process.env.WASLA_CORE_URL && process.env.WASLA_CORE_SERVICE_TOKEN
      ? new CoreHttpIdentityDirectory(coreClientFromEnv())
      : undefined;
  const storeOrders = storeOrderVerifierFromEnv();
  const baseDeps = { uow, clock: systemClock };
  const deps: MarketplaceServiceDeps =
    identityDirectory === undefined ? baseDeps : { ...baseDeps, coreIdentities: identityDirectory };
  const services: MarketplaceServices = {
    stores: new MarketplaceStoreService(deps),
    products: new MarketplaceProductService(deps),
    catalog: new MarketplaceCatalogService(deps),
    customerReviews: new MarketplaceCustomerReviewService({
      ...deps,
      ...customerReviewConfig,
      ...(storeOrders === undefined ? {} : { storeOrders }),
    }),
  };
  const app = createMarketplaceApp({
    services,
    mode: "postgres",
    logger: true,
    serviceIdentity: serviceIdentityFromEnv(),
  });

  // M2-08b: Wire observability — metrics middleware + /metrics endpoint
  const metrics = registerMetrics("marketplace");
  instrumentApp(app, metrics);
  addMetricsEndpoint(app, metrics);

  // إغلاقٌ مُرتَّب: الحاضنةُ تُرسل `SIGTERM` ثمّ تقتل. وإسقاطُ العمليّةِ فوراً يقطع معاملةً
  // مفتوحةً في منتصفها — والقاعدةُ تتراجع عنها، لكنّ المُنادي يستلم انقطاعاً بلا رمزٍ يقرؤه.
  app.addHook("onClose", async () => {
    stopTracing();
    await pool.end();
  });
  for (const signal of ["SIGTERM", "SIGINT"] as const) {
    process.once(signal, () => {
      void app.close().then(() => process.exit(0));
    });
  }

  try {
    // RISK-0058 · ADR-059: health answers 503 with the real database state when a pool is down.
    attachDatabaseHealth(app, { paths: ["/health"], service: "marketplace" });
    await app.listen({ port, host });
  } catch (error) {
    app.log.error(error);
    await app.close();
    process.exit(1);
  }
}

await startMarketplaceServer();
