/**
 * `edge.ts` — تركيبُ `@wasla/channel-edge` في جذرِ تركيبِ البوتِ (driver-bot).
 *
 * **لماذا ملفٌّ منفصلٌ لا تعديلٌ في `server.ts`؟** جذرُ التركيبِ يحملُ كلَّ
 * الطبقاتِ معًا — وهذا الملفُّ يحملُ الحدَّ وحدهُ. فمراجعُ التركيبِ يقرأُ عقدَ
 * الحدِّ بلا قراءةِ ترتيبِ القناةِ كاملًا.
 *
 * **مُعطَّلٌ افتراضيًّا في الإنتاجِ:** `WASLA_EDGE_ENABLED` غيرُ مسجَّلٍ في
 * `env-registry` ولا يُقرأُ من جسمِ الطلبِ — فالتركيبُ بلا تفويضٍ صريحٍ
 * لا يُسجِّلُ مسارًا حيًّا (fail-closed · ADR-069 §2.6-9).
 */

import { type BotApp, createBotIngressRateLimiters } from "@wasla/bot-runtime";
import {
  createChannelEdge,
  createEdgeSessionRateLimiters,
  parseTrustedProxies,
} from "@wasla/channel-edge";
import { CHANNEL_SESSION_EDGE_SCOPES } from "@wasla/bot-runtime";
import {
  createServiceRequestSigner,
  keyRegistryFromEnv,
  type ServiceRequestSigner,
} from "@wasla/service-auth";

import { fileURLToPath } from "node:url";

import { buildApp, type DriverBotOverrides } from "./server.js";

/**
 * إضافاتُ التركيبِ لحزمةِ الحدِّ — تُمرَّرُ إلى جذرِ التركيبِ `buildApp` لا إلى الشفرةِ.
 * (CLM-0901، كـCLM-0900 في بوتِ العميل) الحدُّ فوقَ جذرِ النطاقِ في `server.ts`.
 */
export interface DriverBotEdgeOverrides extends DriverBotOverrides {
  /** عنوانُ استماعِ identity — لا يُقرأُ من جسمِ الطلبِ. */
  readonly identityServiceUrl?: string;
  /** مفتاحُ التفعيلِ — لا يُقرأُ من جسمِ الطلبِ ولا الترويساتِ. */
  readonly edgeEnabled?: boolean;
}

/**
 * تركيبُ الحدِّ على تطبيقِ البوتِ القائمِ.
 *
 * **لا يُفعِّلُ التركيبُ شيئًا حيًّا:** `WASLA_EDGE_ENABLED` غيرُ مضبوطٍ في
 * الإنتاجِ، وقائمةُ السماحِ الحاليةُ كلُّها `production_open=false` عمدًا
 * (CLM-0521). فالتركيبُ هنا يُسجِّلُ العقدَ لا الفتحَ.
 */
/**
 * خريطةُ عناوينِ وجهاتِ التوجيهِ (D2 · ADR-069 §2.1): عنوانُ كلِّ خدمةٍ من
 * ترتيبِ التركيبِ لا من الطلبِ — وكلُّ المساراتِ الحاليةِ مغلقةٌ.
 */
function driverServiceUrlFor(
  service: string,
  env: Record<string, string | undefined>,
): string {
  const byService: Record<string, string> = {
    drivers: env.DRIVERS_SERVICE_URL ?? "",
    orders: env.ORDERS_SERVICE_URL ?? "",
    dispatch: env.DISPATCH_SERVICE_URL ?? "",
  };
  return byService[service] ?? "";
}

/**
 * مصنعُ موقِّعٍ لكلِّ خدمةٍ (D5 · ADR-069 §2.1): لا تمنحُ مصفوفةُ M1-05
 * دورَ السائقِ اليومَ أيَّ جمهورٍ من خدماتِ التوجيهِ (drivers · orders ·
 * dispatch) — فلا مصنعَ حرفيًّا هنا، وكلُّ مسارٍ يُفتحُ منها يفشلُ تركيبُهُ
 * قبلَ الاستماعِ (فشلٌ مغلقٌ) حتى يصدرَ قرارُ المنحِ.
 */
function driverRequestSignerFor(
  service: string,
  _env: Record<string, string | undefined>,
): ServiceRequestSigner {
  throw new Error(
    `EDGE_SIGNER_UNGRANTED: لا منحَ في M1-05 لـdriver-bot على ${service} — قرارُ المنحِ للمالكِ`,
  );
}

export function buildAppWithEdge(overrides?: DriverBotEdgeOverrides): BotApp {
  // CLM-0903 (§3.2/§3.3/§3.5): حدودُ المدخلِ على الويب هوك والمساراتِ الداخليّةِ والصحّة —
  // صريحةٌ هنا في التركيبِ الموصولِ بالعمليّةِ الحيّة، بمفتاحِ نظيرِ المقبس (لا XFF).
  const app = buildApp({
    ...overrides,
    ingressRateLimiters: overrides?.ingressRateLimiters ?? createBotIngressRateLimiters(),
  });
  const env = (overrides?.env ?? process.env) as Record<string, string | undefined>;
  const identityUrl = overrides?.identityServiceUrl ?? env.IDENTITY_SERVICE_URL;
  const edgeEnabled = overrides?.edgeEnabled ?? env.WASLA_EDGE_ENABLED === "true";
  if (!edgeEnabled || !identityUrl) {
    // معطَّلٌ افتراضيًّا — ولا مسارَ يُسجَّلُ أصلاً (fail-closed).
    return app;
  }
  const keys = keyRegistryFromEnv({
    WASLA_SERVICE_AUTH_KEYS: env.WASLA_SERVICE_AUTH_KEYS,
    WASLA_SERVICE_AUTH_ACTIVE_KID: env.WASLA_SERVICE_AUTH_ACTIVE_KID,
  });
  const edge = createChannelEdge({
    // §4.2 (E-01): حدّا المعدلِ إلزاميّان — قبلَ التحققِ بالعنوانِ وبعدَهُ بالمستخدم.
    // العنوانُ يُحَلُّ من نظيرِ المقبس، ولا يُقرأُ X-Forwarded-For إلا من وكيلٍ
    // مُصرَّحٍ بهِ في WASLA_EDGE_TRUSTED_PROXIES (فارغٌ افتراضيًّا).
    ...createEdgeSessionRateLimiters(),
    trustedProxies: parseTrustedProxies(env.WASLA_EDGE_TRUSTED_PROXIES),
    surface: {
      actorType: "driver",
      botToken: env.DRIVER_BOT_TOKEN ?? "",
      requestSigner: createServiceRequestSigner({
        serviceName: "driver-bot",
        audience: "identity",
        keys,
        scopes: CHANNEL_SESSION_EDGE_SCOPES,
      }),
      waslaPublicIdOf: async () => "",
    },
    issueSession: async () => {
      throw new Error("لا يُستدعى في هذا التركيبِ");
    },
    exchangeSession: async () => {
      throw new Error("لا يُستدعى في هذا التركيبِ");
    },
    revokeSession: async () => {
      throw new Error("لا يُستدعى في هذا التركيبِ");
    },
    // D2: خريطةُ الوجهاتِ تُغلقُ على `env` التركيبِ لا على `process.env`.
    serviceUrlFor: (service: string) => driverServiceUrlFor(service, env),
    requestSignerFor: (service: string) => driverRequestSignerFor(service, env),
    // مسارُ القائمةِ يُحَلُّ من موقعِ الوحدةِ لا من `cwd` — كتركيبِ بوتِ العميلِ.
    allowlistUrl: fileURLToPath(
      new URL("../../../packages/channel-edge/allowlist/driver-mini-app.json", import.meta.url),
    ),
    enabled: true,
    allowedOrigins: [],
  });
  edge.apply(app.app);
  return app;
}
