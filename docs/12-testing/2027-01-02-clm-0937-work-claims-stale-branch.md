# CLM-0937 — فحصُ حجوزاتِ العملِ يقيسُ تغييراتِ الفرعِ من merge-base (R14-04)

**التاريخ:** 2027-01-02 · **البند:** M0-19 · **الفرع:** `fix/r14-04-work-claims-merge-base` · **المرجع:** توجيهُ الجولة 14 الدورة 21 §4 · الملاحظة R14-04 (LOW).

## السبب (FACT)

- `scripts/checks/validate-work-claims.sh:255` كان يحسب `git diff --name-only "$OLD_REF" "$NEW_REF"` بنقطتين. وعلى فرعٍ متأخّرٍ عن `main`، يُدرج الفرقُ ما دخل `main` بعد الشوكة لا ما غيّره الفرع.
- الشاهد: `market#148` على الرأس `19bf7c23…`، أظهر الفحص 41 ملفًا والطلب غيّر 8 ملفات فقط، كلها داخل `CLM-0876`. والتشغيل `53141415368` رفض الطلب بسبب ذلك (فعله المراجع في توجيه الدورة 21 §3).
- والفحصُ نفسُه يستعمل `$OLD_REF $NEW_REF` في قراءة الصفوف المُقفَلة ضمن النطاق (`CLOSED_IN_RANGE`، السطر ~302).

## التغيير

- `BASE_REF="$(git merge-base "$OLD_REF" "$NEW_REF")"`، وإن تعذّر فالرجوع إلى `$OLD_REF` (لا فشل مفتوح). ثم `git diff --name-only "$BASE_REF" "$NEW_REF"` في `CHANGED` و`CLOSED_IN_RANGE`.
- لم تتغيّر قواعدُ الحجز، ولا أسماءُ الفحوص المطلوبة، ولا المرشّحُ `MEANINGFUL`.
- اختباران جديدان في `scripts/checks/test-governance.sh` القسم [ج]:

| الحالة | المتوقَّع | قبل الإصلاح | بعد الإصلاح |
|---|---|---|---|
| فرع متأخّر عن main لم يعدّل إلا ما في حجزه | pass | fail (يرى ملفًا من main) | pass |
| فرع متأخّر عن main عدّل ملفًا خارج حجزه | fail | fail | fail |
| فرع محدَّث (الحالتان القائمتان: داخل الحجز/خارجه) | كما اليوم | pass/fail | pass/fail |

## جردُ فحوص `scripts/checks/` التي تقارن بمرجعين (FACT)

| الفحص | الصيغة | ملاحظة |
|---|---|---|
| `validate-work-claims.sh` | صار `merge-base` | هذا الطلب |
| `validate-migrations.sh:319` | `git diff --name-only "$OLD_REF" "$NEW_REF"` (نقطتان) | لم يُلمس؛ خارج نطاق R14-04 |
| `require-doc-update.sh:32,82` | `git diff "${OLD}..${NEW}"` (نقطتان) | لم يُلمس |
| `lib/state_sync.py:45,50,153` | `git diff "f"{old}..{new}"` (نقطتان) | لم يُلمس |
| `validate-mr-target.sh:119` | `merge-base --is-ancestor` | ليس مقارنةَ نطاق |
| `validate-baseline.sh:345` | `merge-base --is-ancestor` | ليس مقارنةَ نطاق |

## ما لا يُدَّعى

- لا تُعدَّل الفحوصُ الأربعةُ الأخرى؛ ذكرُها هنا للجرد الذي طلبه المراجع فقط.
- الطلبُ لا يلمس `market#148` ولا يُدمج فيه؛ التحديثُ هناك علاجٌ منفصل.
