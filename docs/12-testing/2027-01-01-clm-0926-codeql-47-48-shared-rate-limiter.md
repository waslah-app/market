# CLM-0926 — CodeQL #47/#48: محدِّدُ معدّلٍ مشتركٌ في `@wasla/service-auth`

**التاريخ:** 2027-01-01 · **البند:** M1-03 · **الفرع:** `sec/codeql-47-48-shared-rate-limiter` · **المرجع:** توجيهُ المالكِ التنفيذيُّ لإصلاحِ #47 و#48 في مسارٍ مستقلٍّ عن market#169، ومعاييرُ D-R13-02.

## الإنذاران (FACT، من واجهة code-scanning قبلَ الإصلاح)

| الإنذار | القاعدة | الموضع على main (`a462b93a`) | الحالة |
|---|---|---|---|
| [#47](https://github.com/waslah-app/market/security/code-scanning/47) | `js/missing-rate-limiting` (high) | `packages/service-auth/src/fastify.ts:243` — خطّافُ `onRequest` الذي يتحقّقُ من هويّةِ الخدمة | open |
| [#48](https://github.com/waslah-app/market/security/code-scanning/48) | `js/missing-rate-limiting` (high) | `services/negotiations/src/http/app.ts:358` — `POST /negotiations/:threadId/messages` | open |

## السببُ الجذريّ

- **FACT:** لا محدِّدَ معدّلٍ في `@wasla/service-auth` ولا في أيِّ حدِّ خدمة. المحدِّدُ الوحيدُ (`KeyedRateLimiter`) كانَ داخلَ `packages/channel-edge` لحدِّ القناة.
- **FACT:** #47 و#48 يتقاسمانِ المكوّن: كلُّ طلبٍ إلى #48 يمرُّ أوّلًا بخطّافِ #47 (تحقُّقُ HMAC + حارسُ الإعادة)، ثمَّ يكتبُ صفًّا. فالعلاجُ واحد: محدِّدٌ مشتركٌ في `service-auth` يُركَّبُ حولَ خطّافِ الهويّةِ وعلى مسارِ الكتابة.

## الإصلاح

1. `packages/service-auth/src/keyed-rate-limit.ts` — `KeyedRateLimiter` نفسُه منقولٌ (مطابقٌ لنسخةِ #169 حرفًا لتقليلِ التعارض)، و`channel-edge/src/rate-limit.ts` يعيدُ تصديرَه فلا يتغيّرُ سلوكُ القناة.
2. `ingress-rate-limit.ts` (#47) — دلوُ **النظيرِ** (`request.socket.remoteAddress`، لا `X-Forwarded-For`) **قبلَ** التحقّق، ودلوُ **`serviceName` الموقَّع** **بعدَه**. `/health` في دلوٍ مستقلّ.
3. `fastify.ts` — حقلٌ اختياريٌّ `ingressRateLimit`:
   - غيابُه لا يغيّرُ شيئًا (العقدُ العامُّ محفوظ).
   - وجودُه بلا قيمة ⇒ `SERVICE_INGRESS_RATE_LIMITER_REQUIRED` عندَ الإقلاع.
   - ترتيبُ `onRoute`/`onRequest` المغلقُ افتراضيًّا لم يتغيّر؛ المسارُ غيرُ المصنَّفِ يرمي عندَ التسجيلِ كما كان.
4. `route-rate-limit.ts` (#48) — `registerServiceRouteRateLimit`: كلُّ مسارٍ يعلنُ `config.rateLimit` يُحدُّ **بعدَ** الهويّةِ وقبلَ الجسمِ والمعالج.
   - المفتاح: `endUser` المتحقَّقُ منه ← `obo` ← `serviceName` ← النظير.
   - فئةٌ بلا دلوٍ ⇒ `SERVICE_ROUTE_RATE_LIMITER_REQUIRED`، وقيمةٌ غيرُ نصّيّة ⇒ `SERVICE_ROUTE_RATE_LIMIT_INVALID`.
5. negotiations:
   - `createNegotiationApp` يركّبُ الاثنين، والمسارُ يعلنُ `rateLimit: "negotiations.message-write"`.
   - معالجُ المسارِ لم يتغيّر: الهويّةُ ← `assertRequestIdLength` ← `requireIdempotencyKey` ← `assertThreadMembership`/`assertAuthorRole` داخلَ `postMessage`، بالترتيبِ نفسِه.
6. العقد:
   - `NEGOTIATION_RATE_LIMITED` وفئةُ `rate_limited: 429` في `@wasla/contracts-negotiation` (و`api-types.ts` مولَّدٌ).
   - `429` + `Retry-After` في `api.openapi.yml` على العمليّاتِ الـ13، وصفّانِ في `errors.md`.

**السياسة (قيمٌ مقترحةٌ، وقرارُها للمالك):**
- المدخل: `SERVICE_INGRESS_RATE_LIMIT_POLICY` (نسخةُ #169).
- كتابةُ الرسائل لكلِّ مستخدم: 20 دفعةً ثمَّ 0.5/ث.
- كتابةُ الرسائل لمنادٍ بلا مستخدم: 600 ثمَّ 100/ث.

## الاختبارات (PASS محلّيًّا)

`services/negotiations/src/__tests__/rate-limit.test.ts` (17، عبرَ المركِّبِ الإنتاجيِّ `createNegotiationApp` وطلباتٍ موقَّعة):

| المعيار | الحالة |
|---|---|
| منعُ تجاوزِ الحدّ | بعدَ الحدِّ: 429 + `Retry-After` + `NEGOTIATION_RATE_LIMITED`، **ولا صفَّ رسالةٍ جديد** (عدُّ الصفوف) |
| الطلباتُ المكرّرة | المفتاحُ نفسُه ضمنَ الحدِّ ⇒ 200 replay بلا صفٍّ ثانٍ · عندَ الحدِّ ⇒ 429 بلا كتابة، وبعدَ `Retry-After` ⇒ 200 المحفوظ |
| التزامن | طلباتٌ متوازيةٌ فوقَ السعةِ تُنشئُ السعةَ بالضبط |
| عزلُ المفاتيح | مستخدمٌ مستنفَدٌ لا يحجبُ آخرَ ولا المساراتِ الأخرى · `serviceName` مستقلّ · XFF المزوَّرُ لا يمنحُ دلوًا |
| الفشلُ والتراجعُ الآمن | دلوٌ يرمي ⇒ لا تمريرَ ولا كتابة · بلا توقيعٍ يبقى 401 · صلاحيّةٌ ناقصةٌ 403 · Idempotency-Key المفقودُ 400 · حدودٌ ناقصةٌ ⇒ الإقلاعُ يسقط |
| لا مسارَ بديل | الشرطةُ الأخيرةُ والتركيبُ الافتراضيُّ مقيَّدان · المسارُ المجهولُ يبقى 401 |

`packages/service-auth/src/__tests__/rate-limit-integration.test.ts` (11) يغطّي:
- حاجزَ الإقلاع؛
- غيابَ المفتاحِ بلا تغييرٍ في السلوك؛
- 401 ثمَّ 429 قبلَ التحقّق؛
- أنَّ الرفضَ لا يستهلكُ دلوَ `serviceName`؛
- تقدُّمَ `endUser` على `obo`؛
- أنَّ المفتاحَ على المسارِ المفتوحِ هو النظير.

| الحزمة | النتيجة |
|---|---|
| `@wasla/service-auth` | 241/241 · tsc نظيف |
| `services/negotiations` | 277/277 (غيرُ التكامل) · tsc نظيف |
| `@wasla/contracts-negotiation` | 71/71 · tsc نظيف |
| `@wasla/channel-edge` | 42/42 · tsc نظيف |

## ما لا يُدَّعى

- **NOT VERIFIED:** إغلاقُ #47/#48. نجاحُ الاختباراتِ المحلّيّةِ ليس دليلًا على زوالِ الإنذارين، والحكمُ لتحليلِ CodeQL على main وحدَه.
- **INFERENCE:**
  - نموذجُ `MissingRateLimiting.qll` يعرفُ `express-rate-limit` و`express-brute` و`express-limiter` و`rate-limiter-flexible` و`@fastify/rate-limit`، و`config.rateLimit` على مساراتِ Fastify المختصرة.
  - فالأرجحُ أن يُعرَفَ #48 بإعلانِ `config.rateLimit`، وألّا يُعرَفَ #47 لأنّهُ خطّافُ `addHook`.
  - إن بقيَ أحدُهما مفتوحًا بعدَ الدمج: لا Dismiss ولا قبولَ خطر، ويُرفعُ للمالكِ بدليلِ الربط (D-R13-02).
- الدلاءُ في الذاكرة، لكلِّ نسخة. تعدُّدُ النسخِ يضاعفُ السعة، وهذا خارجَ النطاق.
- لا نشرَ ولا تغييرَ إنتاجيّ، و#169 لم يُمَسّ.

## النتيجةُ بعدَ الدمج (CLM-0928، 2027-01-01)

- **FACT:** #184 دُمجَ في `a4516c6f`، وتحليلُ CodeQL على `main` لهذا الـcommit اكتملَ للفئاتِ الثلاث (`javascript-typescript` و`python` و`actions`).
- **FACT — #48 `fixed`:** أغلقَه CodeQL نفسُه (`fixed_at` 2027-01-01T15:51:00Z). لم يُستعمَلْ Dismiss.
- **FACT — #47 `open`:** `most_recent_instance` على `a4516c6f`، `packages/service-auth/src/fastify.ts:261-323`، الرسالة: «This route handler performs authorization, but is not rate-limited».
- **السببُ (FACT، من `MissingRateLimiting.qll` في github/codeql):**
  - `FastifyPerRouteRateLimit` يستثني صراحةً `route` و`addHook`، ويتطلّبُ ثلاثةَ معاملات.
  - ولا يُعرَفُ محدِّدٌ لـFastify إلّا باستيرادِ `fastify-rate-limit` أو `@fastify/rate-limit`.
  - فالمحدِّدُ المشتركُ الذي يُسجَّلُ خطّافَ `onRequest` قبلَ خطّافِ الهويّة لا يراهُ النموذج، مع أنَّ الحدَّ مطبَّقٌ فعلًا ومُختبَر.
- **القرار:** لا Dismiss ولا قبولَ خطر (D-R13-02). #47 مرفوعٌ للمالك لقرارٍ جديد. الخياراتُ التقنيّة، وكلٌّ منها قرارُ مالك:
  - أ. اعتمادُ `@fastify/rate-limit` تبعيّةً جديدةً في `@wasla/service-auth`. هذا تغييرُ تبعيّةٍ وتصميم، ويُستبدَلُ به المحدِّدُ الحاليّ أو يُضافُ إليه.
  - ب. نموذجُ CodeQL مخصَّصٌ (extension pack) يعرّفُ المحدِّدَ المشترك.
  - ج. إغلاقٌ موثَّقٌ بسطرٍ في السجلّ وموافقتِك.
