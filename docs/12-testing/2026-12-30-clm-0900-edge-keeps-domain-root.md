# CLM-0900 — الحدُّ يُركَّبُ فوقَ جذرِ النطاقِ في بوتِ العميل

**التاريخ:** 2026-12-30 · **البند:** M1-08 · **الفرع:** `fix/customer-bot-edge-keeps-domain-root` (مكدَّسٌ على `gates/edge-protection-ledger`)

**العيب (FACT، بالقراءةِ والاختبار):** `bots/customer-bot/src/main.ts` يُطلقُ `buildAppWithEdge`، و`edge.ts` كانَ يبني بـ`buildBotApp(BOT, overrides)` المجرّد لا بـ`buildApp` من `server.ts`. فلا يُستدعى `buildCustomerFlows` أصلًا، ولا تُسجَّلُ أوامرُ النطاقِ ولا `onConversation` في العمليةِ الحيّة — معطَّلًا كانَ الحدُّ أو مُمكَّنًا. وتعليقُ `main.ts` يقولُ «identical behavior to `buildApp`» وهو غيرُ صحيحٍ قبلَ الإصلاح.

**السيناريو:** نشرُ بوتِ العميلِ بـ`CUSTOMER_DATABASE_URL` مضبوطٍ: الـwebhook يجيبُ و`/health` 200، لكنّ أوامرَ النطاقِ تُرفضُ `CHANNEL_UNSUPPORTED_COMMAND` (HYPOTHESIS للأثرِ الحيّ؛ NOT TESTED على بيئةٍ منشورة). اختبارُ `main-entry-wiring.test.ts` القائمُ لم يكشفْهُ لأنّه يقيسُ مسارَ الـwebhook لا جذرَ النطاق.

**الإصلاح:** `buildAppWithEdge` يبني بـ`buildApp(overrides)`، و`CustomerBotEdgeOverrides` يمتدُّ من `CustomerBotOverrides`.

**الدليل:** `bots/customer-bot/src/__tests__/edge-keeps-domain-root.test.ts` يعدُّ استدعاءاتِ `buildCustomerFlows`:

| الحالة | قبلَ الإصلاح | بعدَه |
|---|---|---|
| ضابط: `buildApp` | PASSED | PASSED |
| `buildAppWithEdge`، الحدُّ معطَّل | FAILED (`[]`) | PASSED |
| `buildAppWithEdge`، الحدُّ مُمكَّن | FAILED (`[]`) | PASSED |

الحزمةُ 66/66 بعدَ الإصلاح. **ما لا يُدَّعى:** لم يُقَس الأثرُ على بيئةٍ منشورة؛ وبوتُ السائقِ لا يُطلقُ `buildAppWithEdge` على هذا الرأسِ فلا يتأثّر (يُعالَجُ في CLM-0901).

## دليلُ 429 في `edge-composition.test.ts` أدقّ

**ما كان (FACT، مقيس):** `CUSTOMER_BOT_TOKEN: "token-value"` أقصرُ من `MIN_BOT_TOKEN_LENGTH = 20` في `verifyTelegramInitData`، فيرمي `TypeError` (خطأُ تهيئةٍ مقصود) ويُرَدُّ الطلبُ 503 `CHANNEL_INTERNAL_ERROR`. فطلباتُ ما قبلَ الحدِّ في الاختبارِ كانت 503 لا 401، والاختبارُ يقيسُ «ليس 429» فقط. الـ429 نفسُهُ حقيقيٌّ (المحدِّدُ قبلَ التحقّق)، لكنّ مسارَ الرفضِ الدلاليِّ لم يُقَس.

**ما صار:** رمزٌ اختباريٌّ بطولٍ مقبول؛ كلُّ طلبٍ قبلَ الحدِّ يجبُ أن يكونَ 401، والطلبُ N+1 هو 429 برمزِ `EDGE_RATE_LIMITED`. ولا عيبَ في الإنتاجِ هنا: الرمزُ القصيرُ يُرفَضُ بفشلٍ مغلقٍ كما صُمِّم.
