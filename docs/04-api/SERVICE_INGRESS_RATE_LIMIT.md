# حدُّ معدلِ المدخل في عقودِ الخدمات — 429 `RATE_LIMITED` (CLM-0904 · CLM-0920)

**الحالة:** معلنٌ في العقود. الرمزُ والقيمُ **مقترحة**، والقرارُ فيها للمالك: `docs/governance/OWNER_DECISION_R13-01_SERVICE_RATE_LIMITED.md`.
**النطاق:** `audit` · `billing` (الدفعةُ 1أ، CLM-0934) · `identity` · `support` (الدفعةُ 1ب، CLM-0935). الأربعُ هي الدفعةُ الأولى من CLM-0904.
**المرجع:** مراجعةُ #169، النتيجةُ R10-169-01 (MEDIUM): كان 429 يُرجَعُ على كلِّ مسارٍ دونَ أن يُعلَنَ في العقد.

## ما تغيّر في العقد

| الخدمة | العقد | عمليّاتٌ تُعلنُ 429 | شكلُ الجسم |
|---|---|---|---|
| audit | `services/audit/contracts/api.openapi.yml` | 10/10 | `{code, message, trace_id}`، و`code` ∈ `[RATE_LIMITED]` |
| identity | `services/identity/contracts/api.openapi.yml` | 9/9 | `ErrorResponse` (`{code, message, trace_id}`)، والرمزُ في `errors.md` |
| billing | `services/billing/contracts/api.openapi.yml` | 7/7 | `{error: {code, message}}`، و`code` ∈ `[RATE_LIMITED]` |
| support | `services/support/contracts/api.openapi.yml` | 8/8 | `{error: {code, message}}`، و`code` ∈ `[RATE_LIMITED]`، والرمزُ في `errors.md` |

- لكلِّ عقدٍ استجابةٌ مشتركةٌ `components.responses.RateLimited`، ومعها ترويسةُ `Retry-After` (عددٌ صحيحٌ ≥ 1 بالثواني).
- كلُّ عمليّةٍ تحتَ `paths` تُحيلُ إليها بـ`'429'`، ومنها مسارُ الصحّة، لأنّ له دلوًا مستقلًّا.
- أُعيدَ توليدُ الأنواعِ بـ`pnpm run generate` في `packages/contracts/{identity,billing,support}`. لا حزمةَ عقودٍ لـaudit.

## متى يُرجَعُ 429

1. **قبلَ هويّةِ الخدمة:** دلوٌ لكلِّ نظيرِ مقبس (`socket.remoteAddress`). لا وكيلَ موثوقًا، فـ`X-Forwarded-For` لا يُقرأ.
2. **بعدَ هويّةِ الخدمة:** دلوٌ لكلِّ `serviceName` متحقَّقٍ منه.
3. **الصحّة:** دلوٌ لكلِّ نظيرٍ منفصلٌ عن المساراتِ الداخليّة.

القيمُ المقترحة في `SERVICE_INGRESS_RATE_LIMIT_POLICY` (`packages/service-auth/src/ingress-rate-limit.ts`): 300/50، و600/100، و120/20. العدُّ في ذاكرةِ العملية، فمع N نسخةٍ يصيرُ السقفُ حتى N × الحد.

## سلوكُ المنادي المتوقَّع

- 429 قابلٌ لإعادةِ المحاولة. على المنادي احترامُ `Retry-After` وعدمُ الإعادةِ قبلَه، لأنّ الإعادةَ الفوريّةَ تضخّمُ الحمل.
- لا يعني 429 أنّ الطلبَ نُفِّذ. الرفضُ يقعُ قبلَ المعالج، فلا أثرَ جانبيّ.

## الدليل

- اختبارُ عقدٍ في `services/<svc>/src/__tests__/ingress-composition.test.ts`، قسم «عقدُ 429 (R10-169-01)»:
  - كلُّ عمليّةٍ في العقدِ تُعلنُ `'429'` ← `RateLimited`.
  - الطلبُ رقم 301 من نظيرٍ واحدٍ يُرجعُ 429. جسمُه يطابقُ المفاتيحَ المطلوبةَ في العقدِ بلا زيادة، و`code` = `RATE_LIMITED`، و`Retry-After` عددٌ صحيحٌ موجب.
- **الطفرة:** بإرجاعِ ملفّاتِ `contracts/` إلى ما قبلَ CLM-0920، يفشلُ الاختباران الجديدان في الخدماتِ الأربع (2 من 5 لكلِّ خدمة، وفقَ #169). وبعدَ الإصلاحِ تنجحُ 5/5.
