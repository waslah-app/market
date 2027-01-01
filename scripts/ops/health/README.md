# فحصُ صحّةِ الخادمِ المحلّيّ (#108 · CLM-0829 · CLM-0838)

قراءةٌ فقط (GET بلا اعتماد)، بلا أسرار، ولا واجهةَ مزوِّد.

    python3 scripts/ops/health/check-local-health.py [--report FILE] [--timeout S] \
      NAME=BASE_URL[@health=PATH][,ready=PATH|none] ...

أمثلةٌ بمساراتِ الخدماتِ على `main` (`62201af9`):

    delivery=http://127.0.0.1:8081@health=/delivery/health,ready=/delivery/ready
    marketplace=http://127.0.0.1:8082@ready=none     # يعرضُ /health ولا مسارَ جاهزيّة

مساراتُ الخدماتِ كما قُرِئَت من `main` `a6ad4a46` (2026-12-22):

- `billing` لا يعرضُ `/health`؛ حيويّتُه `/billing/health` وحدَه، فيلزمُ `@health=/billing/health,ready=none`.
- `partners`: `@health=/partners/health,ready=/partners/ready`. يجيبُ `/partners/ready` **200** بجسمِ `{"status":"unavailable"}` عندَ الفشل؛ والفاحصُ يحكمُ عليه إخفاقًا.
- `search`: `/search/ready` محميٌّ بنطاقٍ داخليّ، والفاحصُ لا يرسلُ اعتمادًا، فيُقرأ 401/403 إخفاقًا (fail-closed). قياسُ جاهزيّتِه **NOT VERIFIED** بهذا الفاحص.

المنافذُ أعلاه أمثلةٌ لا تعريفٌ للاستضافة.

## الأهدافُ الملتزَمة (CLM-0838)

    python3 scripts/ops/health/check-local-health.py --targets-file infra/compose/health-targets.txt
    # من خارجِ شبكةِ compose: غيّر العنوانَ وحدَه، والمساراتُ تبقى كما التُزِمَت
    python3 scripts/ops/health/check-local-health.py --targets-file infra/compose/health-targets.txt \
      --base delivery=http://127.0.0.1:8081

`infra/compose/health-targets.txt` مشتقٌّ من `infra/compose/compose.yaml` (خدماتُ الملفِّ الافتراضيِّ) ومن مصدرِ كلِّ خدمة، و`test_health_targets.py` يُسقِطُ `verify` إن انحرف. `search` مُعلَنٌ `ready=none` لأنّ `/search/ready` يطلبُ رمزَ خدمة.

## الحكم

- **الحيويّة** (`health`، افتراضيًّا `/health`): HTTP 200 وجسمٌ لا ينفي الصحّة.
- **الجاهزيّة** (`ready`، افتراضيًّا `/ready`): HTTP 200 وجسمٌ لا ينفي الجاهزيّة. `ready=none` يُعلِنُ أنّ الخدمةَ لا تعرضُ جاهزيّة.
- الجسمُ ينفي إن كان: `status` خارجَ `ok`/`ready`/`healthy`/`up`/`pass`؛ أو `database` كلمةَ إخفاق؛ أو عنصرٌ في `checks` بـ`ok: false` أو `detail` كلمةَ إخفاق (`schema_missing`، `unavailable`، `unreachable`…). لذلك `200 {"status":"unavailable"}` و`200 {"status":"degraded"}` إخفاق (RISK-0056).
- `dependencies` معلوماتيّةٌ (`gates_readiness: false` في عقدِ `delivery`) فتُسجَّلُ ولا تُحكَم.
- اتصالٌ مرفوضٌ أو منتهي المهلة إخفاق.
- **الجسمُ يُقرأُ كاملًا حتى 64 KiB ويُحكَمُ كاملًا** (R110-2): فشلٌ متأخّرٌ بعدَ أوّلِ 400 بايت (`checks[].ok=false`) يبقى إخفاقًا. وجسمٌ أكبرُ من الحدّ إخفاقٌ بالسبب `body_too_large` لا نجاح. التقريرُ يحفظُ أوّلَ 400 بايت مقتطفًا فقط مع `body_bytes`.
- **الجاهزيّةُ تتطلّبُ كائنَ JSON** (R110-3): 200 على `ready` بجسمٍ HTML أو JSON مشوّهٍ أو مصفوفةٍ إخفاقٌ (`body_not_json`/`body_not_object`). أمّا الحيويّةُ فـ200 غيرُ JSON يُحكَمُ بسطرِ الحالةِ ويُعلَّمُ `body_not_json`.

## رموزُ الخروج

| الرمز | المعنى |
|---|---|
| 0 | كلُّ هدفٍ حيٌّ وجاهز |
| 1 | هدفٌ واحدٌ على الأقلّ أخفقَ في الحيويّة أو الجاهزيّة |
| 2 | استعمالٌ خاطئ |
| 3 | لا إخفاق، لكن هدفًا أعلنَ `ready=none`: حيٌّ ولا شيءَ قِيسَ يُثبتُ جاهزيّتَه — **ليس نجاحًا** |

## الاختبارات

`python3 -m unittest scripts/ops/health/test_check_local_health.py -v` — مقابسُ HTTP حقيقيّةٌ بأجسامٍ منقولةٍ من عقودِ الخدماتِ، وتُشغَّلُ في CI ضمنَ وظيفةِ `verify` — وهي سياقٌ مطلوبٌ في قاعدةِ حمايةِ `main` (R110-1)؛ لم تكن `repo-structure` مطلوبةً فلم يكن إخفاقُها يمنعُ الدمج.

`test_check_local_health_real.py` — الخدماتُ الثلاثُ الحقيقيّةُ على PostgreSQL حقيقيٍّ في ثلاثِ حالات (سليمة/متوقّفة/قاعدةٌ مفقودة)، في خطوةٍ من وظيفةِ CI `db-integration-shared` (سياقٌ مطلوب). محلّيًّا:

    MARKET_HEALTH_REAL_DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/postgres \
      python3 -m unittest scripts/ops/health/test_check_local_health_real.py -v

بلا المتغيّرِ تُتخطّى صراحةً، ومع `MARKET_HEALTH_REAL_REQUIRE=1` يصيرُ غيابُه إخفاقًا. الدليل: `docs/12-testing/2026-12-22-clm-0838-local-health-real-services.md`.

**NOT VERIFIED:** التشغيلُ داخلَ حزمةِ compose أو على خادمٍ مستضاف.
