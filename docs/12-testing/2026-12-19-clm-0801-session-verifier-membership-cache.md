# CLM-0801 — ذاكرةُ `CoreSessionVerifier` لا تخدمُ قرارًا يحملُ عضويّة

- **الأساس:** `main` عندَ `221d658f`. **البيئة:** Node 26.15.1 · pnpm 9.15.9 · PostgreSQL 18 محلّيّ (CI يستعملُ 17).
- **السبب:** CORE B-42 (waslah-app/core#178) يجعلُ كلَّ قرارِ تفويضٍ يقرأُ الجلسةَ الحاليّةَ والعضويّةَ من مخزنِها
  الموثوق، فيسري إبطالُ العضويّةِ أو تغييرُ دورِها فورًا. والذاكرةُ الموجبةُ الاختياريّةُ في MARKET (`maxCacheMs`،
  حتّى 30 ث) كانت تُعيدُ `principal` كاملًا من الذاكرة، ومعه `organization_ids` و`roles` و`permissions`؛ و`requirePermission`
  كانَ يمرُّ بها قبلَ `/v1/access/check`.

## الإصلاح

- `requirePermission` يتجاوزُ الذاكرةَ دائمًا: `/v1/sessions/current` ثمّ `/v1/access/check` في كلِّ نداء.
- إصابةُ الذاكرةِ في `verify` تُعيدُ `principal` بلا ادّعاءاتِ عضويّة (القوائمُ الثلاثُ فارغة)، فلا تُقرأُ عضويّةٌ بائتةٌ منها.
- الافتراضيُّ يبقى `maxCacheMs = 0`؛ ولا مستدعيَ إنتاجيًّا اليومَ يضبطُه (`rg maxCacheMs`: الاختباراتُ وحدَها).

## القياس

| التشغيل | النتيجة |
| --- | --- |
| `client.test.ts` بـ`session-verifier.ts` من `main` (`git stash`) | 31/33 — يفشلُ الاختبارانِ الجديدان |
| `client.test.ts` على الفرع | 33/33 |
| `core.integration.test.ts` (`WASLA_CORE_IT_REQUIRED=1`، `up.sh`) أمامَ CORE `27b6d0a0` (التثبيتُ الحاليّ) | 17/17 |
| الملفُّ نفسُه أمامَ CORE `350d0b2` (رأسُ core#178، B-42) | 17/17 |

## غيرُ المقيس

- `core-e2e` على مُشغِّلِ GitHub.
- مع `maxCacheMs > 0` تبقى جلسةٌ مُبطَلةٌ مقبولةً في `verify` المجرّدِ حتّى `maxCacheMs` (مقصودٌ وموثَّق؛ لا مستدعيَ يضبطُه).
