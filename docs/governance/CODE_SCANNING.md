# فحص الشيفرة بـCodeQL — `waslah-app/market`

**المصدر:** توجيه المالك 2026-12-26، البند الرابع (CodeQL في PR منفصل).
**سير العمل:** `.github/workflows/codeql.yml`.

## ما يُفحص

| اللغة (CodeQL) | وضع البناء | السبب |
| --- | --- | --- |
| `actions` | `none` | موجودة فعليًا في المستودع (`GET /repos/waslah-app/market/code-scanning/default-setup` → `languages`، مقروء 2026-12-26) |
| `javascript-typescript` | `none` | موجودة فعليًا في المستودع (`GET /repos/waslah-app/market/code-scanning/default-setup` → `languages`، مقروء 2026-12-26) |
| `python` | `none` | موجودة فعليًا في المستودع (`GET /repos/waslah-app/market/code-scanning/default-setup` → `languages`، مقروء 2026-12-26) |

مجموعة الاستعلامات: `security-extended`. لا يُستبعد أي مسار ولا تُخفى أي نتيجة في سير العمل. فرز النتائج يتم في
GitHub Security (`/security/code-scanning`) وكل إغلاق لتنبيه يُوثَّق بسببه هناك.

## ما لا يُفحص ولماذا

- لا لغات أخرى يدعمها CodeQL في هذا المستودع غير المذكورة أعلاه (قائمة GitHub نفسها).

## التشغيل والصلاحيات

- يعمل على كل PR إلى `main`، وعلى كل دفع إلى `main`، وأسبوعيًا (الاثنين 03:17 UTC) لالتقاط الاستعلامات الجديدة.
- `permissions: {}` على مستوى سير العمل. مهمة التحليل وحدها تأخذ `contents: read` و`security-events: write`
  (لرفع SARIF). لا `checks: write` ولا `statuses: write` ولا أسرار.
- الأفعال مثبتة على SHA كامل: `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1` (v7.0.1)
  و`github/codeql-action/{init,analyze}@536ab0cf61cdc964bbc218ac93b5274e7c297b2c` (v4.39.7).
- `persist-credentials: false` في الاستنساخ.

## ما لا يثبته وجود هذا الملف

وجود سير العمل ليس دليلًا على أن الفحص يعمل. الدليل هو تحليل فعلي ظاهر في
`GET /repos/waslah-app/market/code-scanning/analyses` لكل لغة أعلاه، على `refs/heads/main` بعد الدمج.
CodeQL ليس فحصًا مطلوبًا (Required Check) في الـruleset. إضافته إلى الفحوص المطلوبة قرار منفصل.

## إصلاحات النتائج

- **CLM-0855 (2026-12-26):** `js/incomplete-sanitization` (#40) و`js/indirect-command-line-injection` (#81) في
  `scripts/m2-06-backup-restore-drill.mjs:67`: `psql` كانَ يُستدعى بسطرِ shell مبنيٍّ من `POOLER_URL` والـSQL. صارَ كلُّ استدعاءٍ
  `execFileSync` بمصفوفةِ وسائطَ بلا shell. الدليل: حقنُ `$(…)` نُفِّذَ قبلَ التغييرِ ولم يُنفَّذ بعدَه، والتمرينُ 13/13 على PostgreSQL محلّيٍّ في الحالتين.
  الإنذاران يُغلقانِ آليًا في تحليل `main` بعد الدمج؛ لم يُرفض أي إنذار.
- **CLM-0854 (2026-12-26):** `actions/cache-poisoning/poisonable-step` (17) و`actions/untrusted-checkout/medium` (3) في `ci.yml`
  جذرها واحد: `actions/checkout` باسم فرع متحرك (`github.head_ref || github.ref_name`). صار السحب بـSHA الحدث
  (`github.event.pull_request.head.sha || github.sha`)، ثم تسمّي `scripts/ci/checkout-branch-identity.sh` الفرع المحلي على
  الالتزام نفسه (حراس الحوكمة يقرؤون `git rev-parse --abbrev-ref HEAD`). يمنع `scripts/checks/validate-checkout-ref.py`
  عودة النمط في أي سير عمل، وحالاته CK1–CK13 في `test-governance.sh`. الإنذارات تُغلق آليًا في تحليل `main` بعد الدمج؛ لم يُرفض أي إنذار.
- **CLM-0867 (2026-12-26):** `js/remote-property-injection` (#74 `bot-runtime/src/http/app.ts`، #75 `channel-core/src/domain/deep-link.ts`).
  فكُّ الرابطِ العميقِ يرفضُ أسماءَ `__proto__` و`constructor` و`prototype` بعدَ فكِّ ترميزِ النسبة، والترميزُ يرفضُها، و`readStringMap`
  يبني بـ`Object.fromEntries`. الإنذارانِ يُغلقانِ آليًّا بعدَ الدمجِ أو يبقيانِ مفتوحَين ويُقرأُ سببُهما؛ لم يُرفض أيُّ إنذار.

## إصلاح py/redos #1 (2026-12-26 · CLM-0857)

- `scripts/checks/lib/app_api_routes.py:57` — `LITERAL` صارَ `([\"'`])((?:\\.|(?!\1|\\).)*)\1`؛ الشرطةُ المائلةُ لا تُطابَقُ إلّا بادئةَ هروب.
- الدليل: النمطُ القديمُ لم يُنهِ `services/delivery/src/__tests__/schema-drift.test.ts` في 30 ث؛ الجديدُ خطّيٌّ ومطابقٌ للقديمِ على `apps/*/src`، وخرجُ `validate-app-api-routes.sh` متطابق.
- الاختبار: `scripts/checks/test_app_api_routes_redos.py` (4) في الفحص 24b من `verify-governance.sh`. يُغلَقُ آليًّا بتحليلِ main التالي؛ لا رفضَ لتنبيه.
- **المراجعةُ الثانية:** على `d141f788` نبّهَ CodeQL على البديلِ ذي النظرِ السلبيّ (#87) وعلى النمطِ القديمِ في الاختبار (#88). الآنَ لكلِّ تنصيصٍ بديلٌ بفرعَين منفصلَين بلا نظرٍ ولا مرجعٍ خلفيّ، خلفَ الغلافِ `_Literal`. والاختبارُ يقارنُ بماسحٍ مرجعيٍّ بلا تعابيرَ نمطيّة. NOT VERIFIED حتّى يعملَ CodeQL على الرأسِ الجديد.

## فرزُ الجولة 13 وإصلاح #80 (2027-01-01 · CLM-0923)

- السجلّ: [`CODEQL_TRIAGE_2027-01-01.md`](CODEQL_TRIAGE_2027-01-01.md)، حكمٌ لكلِّ إنذارٍ مفتوحٍ (40)، ويحلُّ محلَّ سجلِّ 2026-12-26 المقترَح في #131.
- #80 `js/indirect-command-line-injection` في `scripts/check-roadmap.mjs`: `execFileSync("git", args)` بدلَ `execSync` بسلسلة. حالةُ الارتداد [و0] في `test-governance.sh` تفشلُ على main (العلامةُ تُنشأ) وتمرُّ بعدَ الإصلاح.
- الرفضُ عبرَ الواجهة للإيجابيّ الكاذب (13) والاختباريّ (1) فقط، بتعليقٍ يحيلُ إلى السجلّ. الصحيحُ لا يُرفَض.
