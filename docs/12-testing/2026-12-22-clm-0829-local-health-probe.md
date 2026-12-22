# CLM-0829 / CLM-0831 — اختباراتُ فحصِ صحّةِ الخادمِ المحلّيّ (#108)

**الفاحص:** `scripts/ops/health/check-local-health.py` · **الاختبارات:** `scripts/ops/health/test_check_local_health.py` · **الاستعمال:** `scripts/ops/health/README.md`.

## ما قِيسَ قبلَ التصميم (FACT على `main` `62201af9`)

| الخدمة | الحيويّة | الجاهزيّة | جسمٌ يُضلِّلُ بسطرِ الحالةِ وحدَه |
|---|---|---|---|
| `delivery` | `/delivery/health` (و`/health`) | `/delivery/ready` → 200/503 | 503 `{"status":"unavailable","checks":[{"name":"database","ok":false,"detail":"schema_missing"}]}` (`services/delivery/src/http/readiness.ts`) |
| `marketplace` | `/health` | لا مسار | 200 `{"status":"unavailable","mode":…}` (`services/marketplace/src/http/app.ts`) |
| `customers` | `/health` | لا مسار | 200 `{"status":"degraded"}` (`services/customers/src/http/app.ts`) |
| `audit` · `identity` · `dispatch` · `drivers` · `geography` | `/health` | لا مسار | — |

فالفاحصُ الأوّلُ (`47d24663`) كان يطلبُ `/ready` ثابتًا (فيُسقِطُ كلَّ خدمةٍ بلا جاهزيّةٍ بـ404)، ويقرأُ `database`/`status` العلويّين بكلماتٍ محدّدةٍ فقط (فيُمرِّرُ `customers` 200 `degraded`).

## الاختبارات (25، مقابسُ HTTP حقيقيّةٌ على 127.0.0.1)

| الحالة | المتوقَّع |
|---|---|
| سليم بالمساراتِ الافتراضيّة · سليم بمساراتِ `delivery` | `ready` |
| تبعيّةٌ معلوماتيّةٌ `ok:false` مع `gates_readiness:false` | `ready` (لا تحجب) |
| 503 بجسمِ `delivery` و`schema_missing` | `fail`، الحيويّةُ تبقى `ok`، السببُ يسمّي `http_503` و`schema_missing` |
| 200 `{"database":"schema_missing"}` · 200 مع `checks[].ok=false` · 200 مع `detail:"unreachable"` | `fail` |
| `marketplace` 200 `unavailable` · `customers` 200 `degraded` | `fail` على الحيويّة |
| مسارُ جاهزيّةٍ غائبٌ (404) دونَ `ready=none` | `fail` لا تخطٍّ |
| جسمٌ غيرُ JSON بـ200 على **الحيويّة** | يُحكَمُ بسطرِ الحالةِ ويُعلَّمُ `body_not_json` |
| R110-3: `ready` 200 بـHTML · JSON مشوّه · مصفوفة JSON | `fail` (`body_not_json` / `body_not_object`) |
| R110-3: `ready` 200 بـJSON صحيح | `ready` |
| R110-2: `ready` 200 بجسمٍ أطولَ من 400 بايت و`checks[].ok=false` متأخّر · `health` 200 بـ`status=unavailable` بعدَ 600 بايت | `fail`؛ المقتطفُ 400 بايت و`body_bytes` الطولُ الكامل |
| R110-2: جسمٌ أكبرُ من 64 KiB على `ready` (200 و503) وعلى `health` | `fail` بـ`body_too_large` |
| R110-2: جسمٌ بطولِ 64 KiB تمامًا | يُحكَمُ (`ready`) — الحدُّ شاملٌ |
| خادمٌ متوقّف | `fail`، `status=null`، `connection_failed` |
| `ready=none` | `live_only` |
| أخطاءُ الاستعمال (6 صيغ) · رموزُ الخروج 0/3/1 والتقرير | كما في `README.md` |

**محليًّا (ليس CI):** 15 ناجحة. وطفراتٌ يدويّةٌ على الفاحص أسقطت الاختبارات: إسقاطُ حكمِ `checks[].ok` · إسقاطُ قاعدةِ `status` الإيجابيّة · الرمز 3→0 · اتصالٌ مرفوضٌ يُعدُّ نجاحًا · `!= 200`→`>= 500`. وحذفُ `degraded` من كلماتِ الإخفاقِ لم يُسقِطها لأنَّ قاعدةَ `status` تلتقطُه؛ وهذا تكرارٌ دفاعيٌّ لا ثغرة.

**جولةُ المراجعة R110 (2026-12-22):** محليًّا (Python 3.14.8، ليس CI) 25 ناجحة. وطفراتٌ يدويّةٌ أسقطتها كلَّها: `body_denial` يعيدُ دائمًا (False, None) → 8 إخفاقات · القراءةُ 400 بايت → 6 · إلغاءُ حدِّ 64 KiB → 3 · إلغاءُ شرطِ JSON للجاهزيّة → 3.

**الحكمُ الحاسم:** خطوةُ CI ضمنَ وظيفةِ `verify` (سياقٌ مطلوبٌ في قاعدةِ `main`) على الرأسِ المدفوع، لا `repo-structure` غيرُ المطلوبة (R110-1). لم تُغيَّرْ قاعدةُ الحمايةِ ولا قائمةُ الفحوصِ المطلوبة.

## NOT VERIFIED

- التشغيلُ على خدمةٍ فعليّةٍ من Market (خدمةٌ سليمة · متوقّفة · قاعدةٌ أو مخطّطٌ غيرُ متاح). الأهدافُ الحقيقيّةُ تأتي من حزمةِ الاستضافةِ المحلّيّة (#85) بعدَ #75.
