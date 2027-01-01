/**
 * @wasla/service-auth — هويّةُ خدمةٍ إلى خدمة: المِنتاجُ والتحقُّقُ والفرض.
 *
 * عنصرُ العمل: **M1-03** · القراراتُ الحاكمة:
 * ADR-020 (الاختيارُ والحدُّ المعماريُّ) · ADR-021 (منعُ الإعادةِ) ·
 * ADR-022 (دورةُ حياةِ المفتاحِ).
 *
 * موضعُ هذه الحزمةِ بقصدٍ ([ADR-018](../../../docs/15-decisions/ADR-018-unified-principal-model-and-user-service-boundary.md)):
 * `@wasla/auth-sdk` **يُمنع** أن تُصدِر رموزاً أو تتحقَّق من توقيعٍ — فهي شكلُ
 * الهويّةِ وقراراتُ التفويضِ عليها لا وسيلةُ إثباتِها. فكما وُضِع تحقُّقُ
 * `init-data` في `telegram-adapter` (مفرداتُ تلغرام)، وُضِع إثباتُ هويّةِ
 * الخدمةِ هنا — ويُسلَّم المُخرَجُ بالشكلِ الموحَّدِ نفسِه `ServicePrincipal`.
 *
 * ── حدودُ هذه الحزمةِ، وما خرجَ منها ──────────────────────────────────────
 * - **لا تحمل مصفوفةَ «دور → صلاحيّات»** (`M1-05`). و`enforce.ts` يقرأ الصلاحيّةَ
 *   المُعلَنةَ للحدِّ ولا يشتقُّ صلاحيّةً من دورٍ.
 * - **جِذرُها لا يعرفُ إطارَ ويبٍ، والوسيطُ المركزيُّ صارَ موجوداً (`M1-04`).**
 *   كان النصُّ هنا: «لا تعرف إطارَ ويبٍ … ورَبطُه بـFastify في طبقةِ HTTP عندَ
 *   كلِّ خدمةٍ مفروضةٍ حتّى يُوحِّده الوسيطُ المركزيُّ (`M1-04`)». فالحدُّ كان
 *   مؤقَّتاً بنصِّه، وقد وُحِّدَ: [`./fastify.ts`](./fastify.ts) — تصديرٌ فرعيٌّ
 *   `@wasla/service-auth/fastify` **لا يُصدَّرُ من هذا الملفِّ بقصدٍ**.
 *   و`fastify` فيها `peerDependency` اختياريٌّ لا `dependency`، فمن لا يستوردُ
 *   التصديرَ الفرعيَّ لا يحملُها، ويبقى القلبُ (`enforce` · `token` · `keys` ·
 *   `replay`) جاهلاً بـFastify. **والفرضُ نفسُه ما زالَ قراراً يُرَدُّ** لا رَدّاً
 *   يُرسَل: الوسيطُ يربطُ القرارَ بالإطارِ ولا يتّخذُه.
 * - **صارت تمنع الإعادةَ** بعقدِ `ServiceTokenReplayGuard` و`jti` إلزاميٍّ
 *   (ADR-021) — وكان ذلك دَيناً مُعلَناً في ADR-020 §3، فأُغلِق.
 * - **مخزنُ الآثارِ في الذاكرةِ لا يكفي لعمليّاتٍ متعدِّدةٍ**، وهذا مقولٌ في
 *   `replay.ts` ومُسجَّلٌ خطراً (`RISK-0015`) لا مُفترَضٌ مَحلولاً.
 * - **HMAC ليس ثقةً مطلقةً**: كلُّ خدمةٍ تملك السرَّ تستطيع انتحالَ غيرِها،
 *   وحدُّ ذلك مكتوبٌ في ADR-020 §6 (الآنَ: هويّةٌ بـHMAC / لاحقاً: mTLS وهويّةُ
 *   حِمْلِ عملٍ). وليس ملغىً بل مُؤجَّلٌ لغيابِ طبقةِ نشرٍ في المستودع.
 */

export type { ServiceAuthRejection } from "./errors.js";
export { ServiceAuthError } from "./errors.js";

export type {
  ServiceAuthKey,
  ServiceAuthKeyDescription,
  ServiceAuthKeyRegistryOptions,
  ServiceAuthKeyResolution,
  ServiceAuthKeyStatus,
} from "./keys.js";
export {
  keyRegistryFromEnv,
  MIN_SECRET_BYTES,
  SERVICE_AUTH_KEY_STATUSES,
  ServiceAuthKeyError,
  ServiceAuthKeyRegistry,
} from "./keys.js";

export type {
  MintServiceTokenOptions,
  VerifiedServiceToken,
  VerifiedServiceTokenTrace,
  VerifyServiceTokenOptions,
} from "./token.js";
export {
  canonicalRequestBinding,
  DEFAULT_CLOCK_SKEW_SECONDS,
  DEFAULT_SERVICE_TOKEN_TTL_SECONDS,
  MAX_SERVICE_TOKEN_TTL_SECONDS,
  mintServiceToken,
  SERVICE_TOKEN_SCHEME,
  SUPERSEDED_TOKEN_SCHEMES,
  verifyServiceToken,
  verifyServiceTokenDetailed,
} from "./token.js";

export {
  authenticateServiceRequest,
  authenticateServiceRequestDetailed,
  requireServiceCaller,
  SERVICE_AUTH_HEADER,
  serviceAuthHeaders,
} from "./http.js";

export type {
  InMemoryReplayGuardOptions,
  ServiceTokenReplayDecision,
  ServiceTokenReplayGuard,
  ServiceTokenReplayRecord,
} from "./replay.js";
export {
  DEFAULT_MAX_REPLAY_ENTRIES,
  InMemoryServiceTokenReplayGuard,
  ServiceTokenReplayStoreUnavailableError,
} from "./replay.js";

/**
 * المخزنُ المشترَكُ فوقَ PostgreSQL (ADR-035 · إغلاقُ `RISK-0015`). يُصدَّرُ من
 * الجذرِ لأنَّهُ **بلا تبعيّةِ قاعدةِ بياناتٍ**: منفذُ `ReplaySqlExecutor` وحدَهُ.
 * وأمّا بناؤهُ من البيئةِ فيحتاجُ `pg` فيعيشُ في التصديرِ الفرعيِّ
 * `@wasla/service-auth/replay-store` ولا يُصدَّرُ هنا بقصدٍ — كما فُعِلَ بـFastify.
 */
export type {
  PostgresReplayGuardOptions,
  ReplaySqlExecutor,
} from "./replay-postgres.js";
export {
  DEFAULT_REPLAY_SWEEP_INTERVAL_MS,
  ensureServiceTokenReplaySchema,
  PostgresServiceTokenReplayGuard,
  SERVICE_TOKEN_REPLAY_DDL,
  SERVICE_TOKEN_REPLAY_PROBE,
  SERVICE_TOKEN_REPLAY_TABLE,
} from "./replay-postgres.js";

export type {
  ServiceRequestSigner,
  ServiceRequestSignerOptions,
} from "./outbound.js";
export {
  createServiceRequestSigner,
  refusingServiceRequestSigner,
} from "./outbound.js";

export type {
  EnforcedRequest,
  ServiceIdentityDecision,
  ServiceIdentityEnforcementOptions,
} from "./enforce.js";
export {
  enforceServiceIdentity,
  REPLAY_STORE_UNAVAILABLE_CODE,
} from "./enforce.js";

export type {
  AuditEvent,
  AuditEventSink,
  AuditEventType,
  EdgeControlsOptions,
  RateLimitOptions,
  RateLimitVerdict,
} from "./edge-controls.js";
export {
  EdgeRateLimiter,
  InMemoryAuditSink,
  RATE_LIMIT_DEFAULTS,
  redactErrorBody,
  recordSecurityDenial,
  registerEdgeControls,
} from "./edge-controls.js";

// ADR-060 · CLM-0440 — تأكيدُ المستخدمِ النهائيِّ (Ed25519). التحقُّقُ والتمريرُ متاحانِ هنا؛
// والصكُّ (`mintUserAssertion`) يُستورَدُ من `@wasla/service-auth/user-assertion` في `identity` وحدَها.
export {
  USER_ASSERTION_HEADER,
  USER_ASSERTION_MODE_ENV,
  USER_ASSERTION_PUBLIC_KEYS_ENV,
  userAssertionFromHeaders,
  userAssertionHeaders,
  userAssertionModeFromEnv,
  userAssertionConfigFromEnv,
  userAssertionPublicKeysFromEnv,
  verifyUserAssertion,
} from "./user-assertion.js";
export type {
  UserAssertionActor,
  UserAssertionFailure,
  UserAssertionMode,
  UserAssertionPublicKeys,
  UserAssertionVerdict,
  UserDelegation,
} from "./user-assertion.js";

export { stripTrailingSlashes } from "./trailing-slash.js";
