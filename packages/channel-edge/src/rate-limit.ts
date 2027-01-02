/**
 * `rate-limit.ts` — حدودُ المعدلِ على مساراتِ الجلسةِ في الحدِّ.
 *
 * طبقتان مستقلتان:
 *
 * 1. **حدٌّ قبلَ التحقق** مفتاحُهُ عنوانُ العميلِ المُحَلُّ (`resolveClientAddress`).
 *    يُطبَّقُ قبلَ أيِّ تحققٍ مُكلِفٍ (HMAC لـ`initData`، أو نداءِ سحبِ الجلسة)،
 *    فلا يُستهلكُ التحققُ بطلباتٍ مشوَّهةٍ بلا سقف.
 * 2. **حدٌّ بعدَ التحقق** مفتاحُهُ `telegram_user_id` (واجهةُ `EdgeRateLimiter`
 *    القائمةُ في `create-channel-edge.ts`).
 *
 * **مصدرُ العنوان:** لا يُقرأُ `X-Forwarded-For` إلا إذا كان نظيرُ المقبسِ
 * (`socket.remoteAddress`) وكيلًا مُصرَّحًا بهِ صراحةً في `trustedProxies`.
 * ولا يُعتمدُ على `request.ip` لأنَّ قيمتَهُ تتبعُ إعدادَ `trustProxy` في Fastify
 * لا هذه الوحدة.
 *
 * **حدودُ الضمان (مُعلنةٌ لا مُخفاة):** العدادُ في ذاكرةِ العمليةِ. مع N نسخةٍ
 * خلفَ موزِّعٍ يصيرُ السقفُ الفعليُّ حتى N × الحد. العدُّ المشتركُ بين النسخِ
 * خارجَ نطاقِ هذا التغييرِ (انظر سياسةَ حمايةِ نقاطِ الدخول).
 *
 * **CLM-0904:** الدلوُ وحلُّ العنوانِ انتقلا كما هما إلى
 * `@wasla/service-auth/keyed-rate-limit` كي تستعملَهما حدودُ مدخلِ الخدمات بلا حلقةِ
 * اعتماد؛ هنا إعادةُ تصديرٍ فقط، وسياسةُ الجلسةِ باقيةٌ في موضعها.
 */

export {
  createInMemoryKeyedRateLimiter,
  parseTrustedProxies,
  resolveClientAddress,
  UNRESOLVED_CLIENT_KEY,
  type ClientAddressSource,
  type KeyedRateLimiter,
  type KeyedRateLimiterOptions,
  type RateLimitDecision,
} from "@wasla/service-auth/keyed-rate-limit";

/** سياسةُ مساراتِ الجلسةِ — قيمٌ في موضعٍ واحدٍ تُطابقُ وثيقةَ السياسة. */
export const EDGE_SESSION_RATE_LIMIT_POLICY = {
  /** قبلَ التحقق، لكلِّ عنوانِ عميل: 30 دفعةً، ثم 1 كلَّ ثانيتين. */
  preVerifyPerAddress: { capacity: 30, refillPerSecond: 0.5, maxKeys: 50_000 },
  /** بعدَ التحقق، لكلِّ `telegram_user_id`: 10 دفعةً، ثم 1 كلَّ 6 ثوانٍ. */
  postVerifyPerUser: { capacity: 10, refillPerSecond: 1 / 6, maxKeys: 50_000 },
} as const;
