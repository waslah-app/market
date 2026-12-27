# 2026-12-26 — CLM-0867 — أسماءُ معاملاتِ الرابطِ العميقِ المحجوزة (CodeQL #74، #75)

**البند:** M0-06 (والسجلُّ تحتَ CLM-0868 · M1-09) · **الفرع:** `fix/clm-0867-codeql-prototype-keys` (من `main` `192c7598`) · **المصدر:** CodeQL `js/remote-property-injection` على `main`.

## المشكلة
- `decodeDeepLinkPayload` (`packages/channel-core/src/domain/deep-link.ts`) كتبَ `params[key] = value` لكلِّ مفتاحٍ مفكوك؛ `__proto__=x` يصيبُ مُعيِّنَ النموذجِ الأوّليِّ فتختفي القيمةُ بلا خطأ (#75).
- `readStringMap` (`packages/bot-runtime/src/http/app.ts`) نسخَ مفاتيحَ الجسمِ بالطريقةِ نفسِها (#74).
- الترميزُ قبلَ `constructor` و`prototype`.

## التغيير
- الفكُّ والترميزُ يرفضانِ `__proto__` و`constructor` و`prototype` (بعدَ فكِّ ترميزِ النسبة) بـ`CHANNEL_INVALID_DEEP_LINK` عبرَ `isReservedParamKey`.
- الفكُّ و`readStringMap` يبنيانِ الكائنَ بـ`Object.fromEntries` (خصائصُ ذاتيّة، لا مُعيِّن). الرأسُ الأوّلُ `e7ea8929` أبقى `params[key] = …` في الفكِّ ففتحَ CodeQL التنبيهَ #89 على السطرِ نفسِه (ملاحظةُ المراجعِ 139-L1)؛ صُحِّح.

## النتيجة (محلّيًّا، Node 20؛ CI بـNode 26 هو المرجع)
- قبلَ الإصلاح: 4 حالاتِ فكٍّ تفشل (`__proto__` · `constructor` · `prototype` · `%5F%5Fproto%5F%5F`).
- بعدَه: `channel-core` 110/110 · `bot-runtime` 215/215 · `telegram-adapter` 132/132 · `tsc --noEmit` نظيف.
- طفراتٌ: إزالةُ الرفضِ من الفكِّ ⇒ 4 تفشل؛ من الترميزِ ⇒ 2 تفشل.
- مفتاحُ `__proto__` في جسمِ JSON يرفضُه محلّلُ Fastify قبلَ المعالج ⇒ 503 `CHANNEL_INTERNAL_ERROR` (سلوكٌ قائمٌ، `errors.ts`)؛ اختبارٌ يثبّتُه. تحويلُه إلى 400 (139-L2) طلبٌ لاحق.

## غيرُ مُثبَت
- إغلاقُ #74 و#75 وغيابُ تنبيهٍ جديد: يُقرأُ من فحصِ CodeQL على رأسِ الطلبِ ثمّ على `main` بعدَ الدمج.
- الحمايةُ الإضافيّةُ في `readStringMap` لا يُسقطُها اختبارٌ وحدَها (139-I2): الحمايةُ الفعليّةُ في المحلّلِ والترميز.
