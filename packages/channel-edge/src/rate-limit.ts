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
 */

/**
 * فحصُ عنوانِ IP بلا `node:net` (حارسُ المنادي الخامِ يرصدُ استيرادَهُ):
 * IPv4 رباعيٌّ عشريٌّ صارم، وIPv6 يُتحقَّقُ منهُ بمحلّلِ URL المدمج.
 */
function isIP(value: string): 0 | 4 | 6 {
  if (/^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/.test(value)) {
    return 4;
  }
  if (!value.includes(":") || /[^0-9a-fA-F:.]/.test(value)) return 0;
  try {
    return new URL(`http://[${value}]/`).hostname.length > 2 ? 6 : 0;
  } catch {
    return 0;
  }
}

/** قرارُ فحصِ المعدل. */
export type RateLimitDecision =
  | { readonly allowed: true }
  | { readonly allowed: false; readonly retryAfterSeconds: number };

/** حدٌّ مفتاحيٌّ: دلوُ رموزٍ مستقلٌّ لكلِّ مفتاح. */
export interface KeyedRateLimiter {
  take(key: string): RateLimitDecision;
}

export interface KeyedRateLimiterOptions {
  /** سعةُ الدلوِ لكلِّ مفتاح. */
  readonly capacity: number;
  /** الرموزُ المتجددةُ في الثانية. */
  readonly refillPerSecond: number;
  /**
   * أقصى عددِ مفاتيحَ محفوظةٍ. عند الامتلاءِ يُحذفُ الأقدمُ استعمالًا — فلا
   * تنمو الذاكرةُ بلا سقفٍ بتدويرِ المفاتيح.
   */
  readonly maxKeys: number;
  readonly now?: () => Date;
}

interface Bucket {
  tokens: number;
  updatedAtMs: number;
}

/** سياسةُ مساراتِ الجلسةِ — قيمٌ في موضعٍ واحدٍ تُطابقُ وثيقةَ السياسة. */
export const EDGE_SESSION_RATE_LIMIT_POLICY = {
  /** قبلَ التحقق، لكلِّ عنوانِ عميل: 30 دفعةً، ثم 1 كلَّ ثانيتين. */
  preVerifyPerAddress: { capacity: 30, refillPerSecond: 0.5, maxKeys: 50_000 },
  /** بعدَ التحقق، لكلِّ `telegram_user_id`: 10 دفعةً، ثم 1 كلَّ 6 ثوانٍ. */
  postVerifyPerUser: { capacity: 10, refillPerSecond: 1 / 6, maxKeys: 50_000 },
} as const;

/** مفتاحُ الدلوِ حين يتعذّرُ تحديدُ عنوانِ النظير (مقبسٌ مُغلق). */
export const UNRESOLVED_CLIENT_KEY = "unresolved";

export function createInMemoryKeyedRateLimiter(
  options: KeyedRateLimiterOptions,
): KeyedRateLimiter {
  if (!(options.capacity >= 1) || !(options.refillPerSecond > 0) || !(options.maxKeys >= 1)) {
    throw new Error("EDGE_RATE_LIMIT_INVALID_POLICY: السعةُ والتجددُ والمفاتيحُ يجبُ أن تكونَ موجبة");
  }
  const now = options.now ?? (() => new Date());
  // Map يحفظُ ترتيبَ الإدراج: نعيدُ إدراجَ المفتاحِ عند كلِّ استعمالٍ فيصيرُ
  // أولُ مفتاحٍ هو الأقدمَ استعمالًا.
  const buckets = new Map<string, Bucket>();
  return {
    take(key: string): RateLimitDecision {
      const nowMs = now().getTime();
      let bucket = buckets.get(key);
      if (bucket) {
        buckets.delete(key);
        const elapsed = Math.max(0, (nowMs - bucket.updatedAtMs) / 1000);
        bucket.tokens = Math.min(options.capacity, bucket.tokens + elapsed * options.refillPerSecond);
        bucket.updatedAtMs = nowMs;
      } else {
        bucket = { tokens: options.capacity, updatedAtMs: nowMs };
        if (buckets.size >= options.maxKeys) {
          const oldest = buckets.keys().next().value;
          if (oldest !== undefined) buckets.delete(oldest);
        }
      }
      buckets.set(key, bucket);
      if (bucket.tokens >= 1) {
        bucket.tokens -= 1;
        return { allowed: true };
      }
      const retryAfterSeconds = Math.max(
        1,
        Math.ceil((1 - bucket.tokens) / options.refillPerSecond),
      );
      return { allowed: false, retryAfterSeconds };
    },
  };
}

/** يُطبِّعُ عنوانًا: يُزيلُ بادئةَ IPv4 المُضمَّنةَ في IPv6 (`::ffff:`). */
function normalizeAddress(value: string | undefined): string | undefined {
  if (!value) return undefined;
  const trimmed = value.trim();
  const unmapped = trimmed.toLowerCase().startsWith("::ffff:") && isIP(trimmed.slice(7)) === 4
    ? trimmed.slice(7)
    : trimmed;
  return isIP(unmapped) ? unmapped : undefined;
}

/** الحدُّ الأدنى المطلوبُ من الطلبِ — لا يُربَطُ بنوعِ Fastify كاملًا. */
export interface ClientAddressSource {
  readonly socket: { readonly remoteAddress?: string | undefined };
  readonly headers: Record<string, string | string[] | undefined>;
}

/**
 * يُحِلُّ عنوانَ العميل:
 * - النظيرُ غيرُ مُصرَّحٍ بهِ وكيلًا ⇒ عنوانُ النظيرِ نفسُهُ (الترويساتُ مُهمَلة).
 * - النظيرُ وكيلٌ مُصرَّحٌ بهِ ⇒ يُقرأُ `X-Forwarded-For` من اليمين، وتُتخطّى
 *   العناوينُ الموثوقة، ويُعادُ أولُ عنوانٍ غيرِ موثوق. والقيمُ غيرُ الصالحةِ
 *   توقفُ القراءةَ وتُعيدُ آخرَ عنوانٍ موثوقٍ بلغناه (لا تُقبلُ قيمةٌ مزوَّرة).
 * - تعذّرُ تحديدِ النظير ⇒ `UNRESOLVED_CLIENT_KEY`.
 *
 * المطابقةُ حرفيةٌ للعناوين (لا نطاقاتِ CIDR).
 */
export function resolveClientAddress(
  request: ClientAddressSource,
  trustedProxies: ReadonlySet<string>,
): string {
  const peer = normalizeAddress(request.socket.remoteAddress);
  if (!peer) return UNRESOLVED_CLIENT_KEY;
  if (!trustedProxies.has(peer)) return peer;
  const raw = request.headers["x-forwarded-for"];
  const header = Array.isArray(raw) ? raw.join(",") : raw;
  if (!header) return peer;
  const hops = header.split(",");
  let candidate = peer;
  for (let i = hops.length - 1; i >= 0; i -= 1) {
    const hop = normalizeAddress(hops[i]);
    if (!hop) return candidate;
    candidate = hop;
    if (!trustedProxies.has(hop)) return hop;
  }
  return candidate;
}

/** يقرأُ قائمةَ الوكلاءِ الموثوقين (CSV) ويرفضُ أيَّ قيمةٍ ليست عنوانًا صالحًا. */
export function parseTrustedProxies(csv: string | undefined): ReadonlySet<string> {
  const result = new Set<string>();
  if (!csv) return result;
  for (const part of csv.split(",")) {
    const trimmed = part.trim();
    if (!trimmed) continue;
    const address = normalizeAddress(trimmed);
    if (!address) {
      throw new Error(`EDGE_TRUSTED_PROXY_INVALID: «${trimmed}» ليس عنوانَ IP صالحًا`);
    }
    result.add(address);
  }
  return result;
}
