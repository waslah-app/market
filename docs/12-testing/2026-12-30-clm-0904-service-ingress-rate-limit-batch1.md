# CLM-0904 — حدودُ مدخلِ الخدمات: الدفعةُ الأولى

- **Work Item:** M1-08 · **Branch:** `sec/service-ingress-rate-limit-batch1` · **القاعدة:** `efbb641` (#168)
- **الجذورُ التي انتقلت إلى `protected` (4):** `services/audit`، و`services/billing`، و`services/identity`، و`services/support` (`src/http/server.ts`).
- **الباقي `gap` (16):** 13 خدمة، وهي customers وdelivery وdispatch وdrivers وgeography وmarketplace وmatching وnegotiations وorders وpartners وreputation وsearch وsubscriptions. ومعها `services/delivery/src/core-bridge/main.ts` و`services/observability/src/index.ts` و`packages/bot-runtime/src/http/server.ts`. وصارَ `GAP_CEILING` 20⇒16.

## المعيارُ الرباعيّ (§1 من توجيهِ الجولة 09)

| الشرط | الدليل |
|---|---|
| اختبارٌ على دالّةِ الإطلاق | `services/<s>/src/__tests__/ingress-composition.test.ts` يستوردُ `create*App` من `src/http/app.ts`، وهي الدالّةُ التي ينادِيها `server.ts`، ولا يمرّرُ حدودًا. ويُطابقُهُ الحارس 29 (`EW-PROT-EVIDENCE-LINK`). |
| إثباتُ 429 | 300 طلبٍ بلا رمزٍ تُردُّ 401، والطلبُ 301 يُردُّ 429 مع `Retry-After`. و600 طلبٍ موقَّعٍ من 200 نظيرٍ تُردُّ 400 (422 في الفوترة)، والطلبُ 601 يُردُّ 429. و120 طلبًا للصحّة تُردُّ 200، والطلبُ 121 يُردُّ 429. |
| المهاجمُ لا يختارُ مفتاحَه | `X-Forwarded-For` متغيّرٌ في كلِّ طلبٍ، ومع ذلك يقعُ 429 عندَ 301، لأنّ المفتاحَ نظيرُ المقبسِ بلا وكيلٍ موثوق. وبعدَ الهويّةِ المفتاحُ `serviceName` من رمزٍ موقَّع: خدمةٌ واحدةٌ عبرَ 200 نظيرٍ دلوٌ واحد، وخدمةٌ أخرى لا تتأثّر. |
| طفرةٌ تُثبتُ الاكتشاف | الجدولُ أدناه. |

## الطفرات (على الشجرةِ المحليّةِ، تُعادُ بعدَ كلِّ واحدة)

| # | الطفرة | النتيجة في كلٍّ من audit وidentity وbilling وsupport |
|---|---|---|
| M1 | خطّافُ ما قبلَ الهويّةِ لا يرفضُ أبدًا | 2 من 3 تفشل |
| M2 | مفتاحُ ما بعدَ الهويّةِ النظيرُ بدلَ `serviceName` | 1 من 3 تفشل |
| M3 | مفتاحُ ما قبلَ الهويّةِ يقرأُ `X-Forwarded-For` | 1 من 3 تفشل |
| M4 | الصحّةُ تتشاركُ دلوَ المساراتِ الداخليّة | 1 من 3 تفشل |
| M29 (الحارس) | حدُّ الخدمةِ قبلَ الهويّةِ في التدقيق | `[EW-PROT-ORDER]` |
| M30 (الحارس) | حدُّ النظيرِ غيرُ موصولٍ في الفوترة | `[EW-PROT-WIRING]` |
| M31 (الحارس) | وكيلٌ موثوقٌ في حدِّ مدخلِ الخدمة | `[EW-PROT-OPTIONAL]` |
| M32 (الحارس) | جذرُ الهويّةِ يعودُ `gap` | `[EW-PROT-GAP-GROWTH]` (17 > 16) |

## ما لم يتغيّر وما لم يُفحص

- **لا يُعلنُ 429 في العقود:** لا يذكرُ `contracts/api.openapi.yml` ولا `errors.md` في هذه الخدماتِ 429 ولا `RATE_LIMITED`. وإعلانُهُ إضافةٌ إلى العقدِ هي قرارُ مالك (**BLOCKED_BY_OWNER**). والرمزُ موجودٌ في `packages/service-auth/src/edge-controls.ts`، ولم يُخترع رمز.
- **القيم:** مقترحةٌ وتطابقُ قيمَ البوتات، والقرارُ فيها للمالك (**BLOCKED_BY_OWNER**). وسلوكُها تحتَ الحِملِ الحقيقيِّ بين الخدمات **NOT TESTED**.
- **العدّ:** لكلِّ نسخة. وخلفَ موزّعٍ يصيرُ النظيرُ عنوانَ الموزّع.
- **التفويض:** على مستوى المورد، أي المنادي مقابلَ المورد في كلِّ مسار: **NOT REVIEWED**.
- **`/metrics`:** في دلوِ المساراتِ الداخليّةِ لكلِّ نظير، لا في دلوِ الصحّة.
- **سببُ اختيارِ الدفعة:** تشابهُ البنية، إذ تتبعُ الخدماتُ الأربعُ نمطَ `denialBody` نفسَه، فهي الأسهل. وليس الاختيارُ مبنيًّا على مبرّرٍ أمنيّ: لا تمرُّ أيٌّ منها عبرَ وكيلِ الحدِّ في قوائمِ `packages/channel-edge/allowlist/*.json`.
- **الدفعةُ التالية:** `customers` و`drivers`، ولكلٍّ منهما 9 مساراتٍ في قوائمِ الوكيل، وهي الأكثر. ثم dispatch (5).

## CLM-0920 — إصلاحُ R10-169-01 (2027-01-01)

- **FACT قبلَ الإصلاح:** `grep -rlE '429|RATE_LIMITED' services/{audit,identity,billing,support}/contracts` يُرجعُ 0 ملفّات.
- **التغيير:** تُعلنُ العقودُ الأربعةُ `components.responses.RateLimited` مع `Retry-After`، ويُحيلُ إليها كلُّ مسار: 10 في audit، و9 في identity، و7 في billing، و8 في support. وأُضيفَ `RATE_LIMITED` إلى `errors.md` في identity وsupport، وأُعيدَ توليدُ `api-types.ts` لثلاثِ حزمِ عقود. الوثيقة: `docs/04-api/SERVICE_INGRESS_RATE_LIMIT.md`.
- **اختبارُ العقد (لكلِّ خدمة):** قسمُ «عقدُ 429 (R10-169-01)» في `ingress-composition.test.ts`:
  - كلُّ عمليّةٍ تُعلنُ 429.
  - جسمُ 429 الحيُّ يطابقُ المفاتيحَ المطلوبةَ في العقد، و`Retry-After` عددٌ صحيحٌ موجب.
- **PASSED:** 5/5 في audit وidentity وbilling وsupport.
- **الطفرة:** بإعادةِ `contracts/` إلى حالِها قبلَ الإصلاح، تصيرُ النتيجةُ 3/5 في كلِّ خدمة، ويفشلُ الاختباران الجديدان.
- **R10-169-02 (INFO):** لم يُعدَّلْ ملفُّ `baseline-sources/…-0f6c4872.txt`، لأنّه دليلٌ ملتزَمٌ كما هو (as-is)، وتعديلُه يكسرُ نسبتَه إلى التشغيل 52728912765. وأيُّ مصدرٍ جديدٍ يُلتزَمُ بعدَ نزعِ رموزِ ANSI.
- **BLOCKED_BY_OWNER:** الرمزُ والقيم، وملفُّ القرار: `docs/governance/OWNER_DECISION_R13-01_SERVICE_RATE_LIMITED.md`.
