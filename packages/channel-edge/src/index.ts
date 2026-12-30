/**
 * `index.ts` — التركيبُ العامُّ لحزمةِ `@wasla/channel-edge`.
 *
 * ملفٌّ **تصديرٍ فقط**: لا منطقَ تنفيذيَّ هنا. فالحدُّ وحدةٌ قابلةٌ للتركيبِ
 * (ADR-069 §3) لا وحدةَ تشغيلٍ — ولا يجوزُ أن يبدأَ ترتيبَ الاستيرادِ هذا
 * عمليةً ولا مُصغيًّا.
 */

export * from "./types.js";
export { createChannelEdge, type ChannelEdgeOptions, type EdgeRateLimiter } from "./create-channel-edge.js";
export {
  createInMemoryKeyedRateLimiter,
  EDGE_SESSION_RATE_LIMIT_POLICY,
  parseTrustedProxies,
  resolveClientAddress,
  UNRESOLVED_CLIENT_KEY,
  type ClientAddressSource,
  type KeyedRateLimiter,
  type KeyedRateLimiterOptions,
  type RateLimitDecision,
} from "./rate-limit.js";
export { createEdgeSessionRateLimiters, createUserRateLimiter } from "./user-rate-limit.js";
