# CLM-0903 — حدودُ مدخلِ البوت: الويب هوك والمساراتُ الداخليّةُ والصحّة

**التاريخ:** 2026-12-30 · **البند:** M1-08 · **الفرع:** `sec/bot-ingress-rate-limit` · **القاعدة:** `fix/channel-edge-path-segment-values` (`bfa7678`)

## ما قيسَ على القاعدة قبلَ التغيير

| الحالة | النتيجة على `bfa7678` |
|---|---|
| ويب هوك بسرٍّ خاطئٍ وجسمٍ مشوَّه | FACT: 400 `CHANNEL_INVALID_UPDATE`، أي أنّ السرَّ يُفحصُ بعدَ التحليل (يخالفُ تعليقَ الشيفرة و§3.2) |
| ويب هوك بجسمٍ فوقَ 1 MiB، بسرٍّ صحيحٍ أو خاطئ | FACT: 503 `CHANNEL_INTERNAL_ERROR`، فتعيدُ القناةُ المحاولة |
| N+1 طلبًا إلى الويب هوك أو `/channel/messages` أو `/health` | FACT: لا 429، فلا حدَّ على هذه الأسطح |

## الدليلُ بعدَ التغيير

| الملف | الحالات | النتيجة |
|---|---|---|
| `packages/bot-runtime/src/__tests__/ingress-rate-limit.test.ts` | 11 (الترتيب، والمفاتيح، وXFF، والإخفاقُ المغلق، و413) | PASSED |
| `bots/driver-bot/src/__tests__/ingress-composition.test.ts` | 5، عبرَ `buildAppWithEdge` بلا حدودٍ من الاختبار | PASSED |
| `bots/customer-bot/src/__tests__/ingress-composition.test.ts` | 5، عبرَ `buildAppWithEdge` | PASSED |
| `bots/partner-bot/src/__tests__/ingress-composition.test.ts` | 5، عبرَ `buildApp` | PASSED |
| `packages/bot-runtime/src/__tests__/json-parse-errors.test.ts` | حالةٌ جديدة: body-too-large ⇒ 413 | PASSED |
| `scripts/checks/lib/gov-cases-edge-wiring.sh` | M1–M28 والضابطُ الموجب | 29/29 PASSED |

**الحزم كاملةً:** bot-runtime 240/240، وdriver-bot 74/74، وcustomer-bot 71/71، وpartner-bot 21/21، وcontracts-channel 44/44، وchannel-edge 42/42. وفحصُ الأنواعِ نظيفٌ في الحزمِ الثماني المعنيّة.

## الطفرات

| الطفرة | النتيجة |
|---|---|
| نزعُ خطّافِ ما بعدَ التحقّق | FAILED: حالةُ مفتاحِ الخدمةِ وحدَها |
| خطّافُ ما قبلَ التحقّقِ يعودُ فورًا | FAILED: الويب هوك والداخليّةُ والصحّة (3 حالات) |
| M26 `ingressRateLimiters: undefined` | الحارسُ يرفضُ بـ`EW-PROT-OPTOUT` |
| M27 الحقلُ اختياريٌّ في `createBotApp` | الحارسُ يرفضُ بـ`EW-PROT-OPTIONAL` |
| M28 المحدِّدُ خارجَ وسائطِ `buildApp` | الحارسُ يرفضُ بـ`EW-PROT-WIRING` |

## تعديلُ حالتين قائمتين (مُعلَن)

- **`json-parse-errors.test.ts`:** كانت `FST_ERR_CTP_BODY_TOO_LARGE` مثالًا على «رمزِ Fastify آخرَ يبقى 503». صارَ المثالُ `FST_ERR_CTP_INVALID_PARSE_TYPE`، وأُضيفت حالةٌ صريحةٌ تشترطُ 413. لم يُحذف أيُّ تحقّق.
- **M17 وM21:** صارَ الجذرانِ `protected`، فالطفرتانِ تُطبَّقانِ على الحالةِ الجديدة. M17 يعيدُ سطحَ الويب هوك `gap` والجذرُ باقٍ `protected`، فيبقى الرمزُ المطلوبُ نفسَه. وM21 ينزعُ كلَّ نسبةٍ إلى `driver-bot/src/edge.ts`.

## ما لا يُدَّعى

- **العدّ:** لكلِّ نسخة، فلا يُثبَتُ حدٌّ مشتركٌ بين النسخ.
- **القيم:** قيمةُ الويب هوك تحت حِملِ Telegram المشروع NOT TESTED، والقيمُ كلُّها قرارُ مالك.
- **خلفَ موزّع:** النظيرُ عنوانُ الموزّع.
- **الجذورُ الأخرى:** جذرُ المكتبة `packages/bot-runtime/src/http/server.ts` يبقى `gap`، لأنّ الحارسَ لا يملكُ صنفَ دليلٍ لجذرِ مكتبة. والجذورُ العشرون الباقيةُ لم تتغيّر.

## تحديثٌ على main `63e1e5b1` (2027-01-01)
- **السبب:** بعدَ دمجِ #177 (CLM-0917) يرفضُ `scripts/checks/validate-no-legacy-hosting.sh` أيَّ ملفٍّ نشطٍ يسمّي منصّةَ الاستضافةِ القديمة، ومنها ملفُّ المصدرِ الذي يضيفُه هذا الطلب: `docs/12-testing/baseline-sources/2026-12-30-baseline-measure-run-52720862910-main-3875d12f.txt`.
- **الإصلاح:** التبديلُ نفسُه المطبَّقُ في CLM-0917: الاسمُ ⇒ LegacyHost، وبادئةُ المتغيّر ⇒ LEGACY_HOST_، بحدودِ كلمة. 12 سطرًا، وقائمةُ السماحِ لم تُعدَّل.
- **الدليل:** الحارسُ بلا مؤشّرٍ خارجَ الموضعين المسموحين، وفحصُه الذاتيّ 33/33 طفرةً و8 ضوابطَ سلبيّة.
