# CLM-0823 — اختباراتُ التمريرِ المُسمّى في `delivery` (2026-12-20)

**النطاق:** `services/delivery/src/__tests__/user-assertion-forwarding.test.ts` (9 اختبارات) مقابل المسارِ `GET /store-orders/:orderPublicId` والتغييرِ في `services/delivery/src/http/app.ts`. الأساسُ السلوكيُّ في [ADR-060](../15-decisions/ADR-060-end-user-assertion-propagation.md) (تعديلُ CLM-0823)، والتصنيفُ في [مصفوفةِ سياسةِ التفويض](../07-security/AUTHORIZATION_POLICY_MATRIX.md).

## لماذا اختباراتٌ لا قراءةُ شيفرة

الإعلانُ `assertedForwardedBy(["marketplace"], DELIVERY_SCOPES.storeOrderRead)` جملةٌ واحدة؛ ما يهمُّ ليس وجودَها بل أنَّ الغيابَ **يرفض** والحضورَ **لا يوسّعُ**. لذلك كلُّ اختبارٍ هنا يُشغِّلُ تطبيقَ `delivery` الحقيقيَّ عبر `fastify.inject` ويقرأُ رمزَ الحالةِ و`error_code`، ولا يقرأَ التهيئةَ مباشرةً. لا stub ولا `skip`: كلُّها تمريرٌ فعليٌّ لمنطقِ المصادقةِ والتفويضِ والملكيّة.

## الحالاتُ المقبولة (2)

1. **المُمرِّرُ المُعلَنُ يقرأُ طلبَ المستخدمِ نفسِهِ:** `marketplace` + تأكيدٌ صادرٌ عن `customer-bot` لـ`CUSTOMER_REF` → **200** والجسمُ يحملُ `public_id` المطلوب. هذا يُثبتُ أنَّ الرفضَ السابقَ (`via_not_allowed`) زالَ بسببِ الإعلانِ وحدَهُ.
2. **وضعُ `off` لا يتغيّر:** الطلبُ نفسُهُ بلا تأكيدٍ → **200**. الإعلانُ لا يُشترَطُ في وضعٍ غيرِ مُنفَّذٍ، فلا كسرَ توافقيّ.

## حالاتُ الرفض (7) — كلُّها اختباراتُ سلبيّةٌ صريحة

| الخصيصةُ الأمنيّة | المدخل | المتوقَّع |
| --- | --- | --- |
| الملكيّةُ تبقى داخلَ `delivery` | `marketplace` + تأكيدٌ صحيحٌ لكن لـ`OTHER_CUSTOMER` على طلبِ `CUSTOMER_REF` | **404** `DELIVERY_ORDER_NOT_FOUND` |
| الإعلانُ مُقيَّدٌ بالمسارِ | `marketplace` على `POST /store-orders/:id/cancellation` (مسارٌ `asserted` بلا مُمرِّر) | **403** `AUTHZ_USER_ASSERTION_MISMATCH` |
| لا استبدالَ لـ`sub` | تأكيدٌ لـ`OTHER_CUSTOMER` مع `obo` = `CUSTOMER_REF` | **403** `AUTHZ_USER_ASSERTION_MISMATCH` |
| لا استبدالَ لـ`aud` | تأكيدٌ بـ`aud: ["orders"]` | **403** `AUTHZ_USER_ASSERTION_MISMATCH` |
| لا استبدالَ لـ`act` | تأكيدٌ بـ`act: "driver"` | **403** `AUTHZ_USER_ASSERTION_MISMATCH` |
| لا تزويرَ للتوقيع | تأكيدٌ موقَّعٌ بمفتاحٍ أجنبيٍّ | **401** `AUTHN_USER_ASSERTION_INVALID` |
| خدمةٌ غيرُ مُعلَنة | `orders` بدلَ `marketplace` | **403** `AUTHZ_USER_ASSERTION_MISMATCH` |

**الإجمالي: 9 حالات** — حالتا قبولٍ (`200` في `enforce` و`200` في `off`) وسبعُ حالاتِ رفضٍ في الجدولِ أعلاه؛ فالمجموعُ المعلنُ يساوي عددَ كتلِ `it` في ملفِّ الاختبار، والجدولُ يساوي عددَ حالاتِ الرفض.
الطلبُ لمستخدمٍ آخرَ يعيدُ **404** لا 403: الفرقُ مقصودٌ — 403 كانَ سيُعلِنُ وجودَ الطلب. والاختبارُ يتحقّقُ من رمزِ الخطأِ نفسِهِ (`DELIVERY_ORDER_NOT_FOUND`) لا من الحالةِ فقط، فلا ينجحُ بسببِ رفضٍ آخرَ عَرَضيّ.

## إثباتُ أنَّ الاختبارَ يرفضُ فعلاً لا شكلاً (طفرةٌ سالبةٌ مُنفَّذة)

حُذِفَ الإعلانُ من المسارِ (استُبدِلَ `["marketplace"]` بـ`[]` في `app.ts`) وأُعيدَ تشغيلُ الملفِّ نفسِهِ:

```
MUTATION passed 7 failed 2
 FAILS: enforce: the declared forwarder presenting the customer's own assertion reads the order
 FAILS: enforce: the same caller presenting another customer's assertion still gets 404
```

أي أنَّ الاختبارينِ يعتمدانِ على الإعلانِ حقيقةً: بدونِهِ يصيرُ القبولُ 403، وتصيرُ حالةُ «مستخدمٍ آخر» 403 بدلَ 404. ثم أُعيدَ الملفُّ إلى حالتِهِ (`git diff` نظيفٌ) وأُعيدَ التشغيلُ: **9 ناجحٌ، 0 فاشل**. هذا هو الفرقُ بين اختبارٍ يُثبتُ البوّابةَ واختبارٍ يُصادِقُ على وجودِ ملفّ.

## حدودُ ما تُثبتُهُ هذه الاختبارات

- تُثبتُ سلوكَ تطبيقِ `delivery` وحدَهُ في وضعِ `enforce` محلّياً. لا تُثبتُ شيئاً عن نشرٍ حقيقيٍّ ولا عن `aud` على حدِّ القناةِ ولا عن منحِ `delivery:store-order:read` في الإنتاج.
- لا تُغطّي حدَّ معدّلِ البوتاتِ ولا انتهاءَ صلاحيةِ التأكيدِ عبرَ الزمنِ (لا ساعةَ مُتحكَّمٌ بها هنا).
- لا تُثبتُ أنَّ `marketplace` لا يقرأُ مساراً آخرَ بـ`service` token عاديّ؛ نطاقُها التمريرُ لا الملكيّةُ العامّةُ للتوكن.
