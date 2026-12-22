# CLM-0835 — تثبيتُ صورةِ `postgres:17` بالبصمةِ في أوامرِ docker (#5 · #25)

**الحارس:** `scripts/checks/validate-container-image-pins.py` · **الاختبارات:** `scripts/checks/test_validate_container_image_pins.py` · **التشغيل:** وظيفةُ `verify` المطلوبة في `.github/workflows/ci.yml`.

## السبب (FACT)

- التشغيل [49899259476](https://github.com/waslah-app/market/actions/runs/49899259476) (`db-backup.yml`، 2026-12-16): نجح التفريغ والتشفير وفكّ التشفير (`BACKUP PASS stage=artifact-decrypt`)، ثمّ فشل `docker pull postgres:17` بـ`unauthorized: incorrect username or password` (exit 125)، فلم يجرِ تحقّقُ الاستعادة.
- الوسمُ متغيّر، فقد تتغيّرُ الصورةُ التي تتحقّقُ من النسخةِ تحتَ الاسمِ نفسِه. حاوياتُ الخدمةِ (`image:`) كانت مثبّتةً بالبصمةِ ومحروسةً بـ`tools/doc-gate/action-pins.mjs`، لكنّ أوامرَ `docker run|pull` داخلَ السكربتات لم تكن محروسة.

## التغيير

البصمةُ المعتمدةُ هي نفسُها المستعمَلةُ في حاوياتِ CI وفي `infra/local/compose.yaml`: `postgres:17@sha256:97fb53376be3e4fb1a8a61421daa69dcc3bf2fa39bda3259f5245f9a455af1a9`. ثُبِّتت في ثمانيةِ مواضع:

| الملف | السطر |
|---|---|
| `scripts/ops/dr-drill/restore-drill.sh` | 71 |
| `scripts/ops/risk-0056/verify-backup.sh` (يستدعيه `backup.sh`) | 66 |
| `.github/workflows/dr-restore-drill.yml` | 65 |
| `.github/workflows/dr-isolated-restore-proof.yml` | 87 · 92 |
| `.github/workflows/dr-replacement-restore.yml` | 93 |
| `.github/workflows/risk-0067-l1-isolated-load.yml` | 66 |
| `.github/workflows/risk-0067-dr-calibration.yml` | 93 |

## قواعدُ الحارس

1. في كلِّ سطرٍ منطقيٍّ (تُضَمُّ الأسطرُ المكمَّلةُ بـ`\`، وتُحذَفُ التعليقات) يشغّلُ `docker run|pull|create`، يجبُ أن يحملَ اسمُ صورةِ postgres البصمةَ `@sha256:<64 hex>`. يفشلُ `postgres` المجرّد (أي `latest`)، ويفشلُ `postgres:<tag>`.
2. لكلِّ وسمٍ بصمةٌ واحدةٌ في كلِّ الملفّاتِ المفحوصةِ وفي `infra/local/compose.yaml` (لا انجرافَ صامت).

**خارجَ النطاق (معلَن):** الصورةُ الممرَّرةُ عبرَ متغيّر (`docker run "$IMAGE"`)، والصورُ داخلَ شيفرةٍ بلغاتٍ أخرى.

## القياس

| القياس | النتيجة |
|---|---|
| الحارسُ على `main` `fe4e4039` قبلَ التغيير (محلّيًّا، Python 3.14.8) | `8 violation(s)`: المواضعُ الثمانيةُ أعلاه بالضبط، ولا إنذارَ زائف |
| الحارسُ بعدَ التغيير | `PASS · 16 pinned postgres reference(s) · tags 17, 17.12-alpine` |
| الاختبارات | 17 ناجحة: 7 سالبة (وسم، `latest` مجرّد، بادئة `library/`، سطرٌ مكمَّل، اقتباس، `container create`، وسم alpine)، و6 مسموحة، و3 للانجراف، و1 على الشجرةِ الحيّة |
| CI على رأسِ الطلب | يُسجَّلُ في وصفِ الطلب |
| الاستعادةُ الاصطناعيّةُ بالصورةِ المثبّتة (`dr-isolated-restore-proof.yml` على الفرع) | يُسجَّلُ في وصفِ الطلب |

## ما لا يُثبِتُه (NOT VERIFIED)

- نجاحَ `db-backup.yml` أو `dr-restore-drill.yml` المجدولَين بالصورةِ المثبّتة. كلاهما يعتمدُ على أسرارٍ ووجهةٍ لم يحسمها المالك، ولم يُشغَّلا يدويًّا هنا.
- أيَّ استعادةٍ من موقعٍ مستقلّ. #5 و#25 تبقيانِ مفتوحتَين.
- تجدّدَ البصمة: تحديثُها قرارٌ بطلبٍ مراجَع، ولا يحدثُ تلقائيًّا.
