# CLM-0901 — مدخلُ بوتِ السائقِ يُطلقُ تركيبَ الحدّ

**التاريخ:** 2026-12-30 · **البند:** M1-08 · **الفرع:** `gates/driver-bot-edge-wiring` (مكدَّسٌ على CLM-0900 ← #162 ← #161)

**ما كان (FACT بالقراءة):** `bots/driver-bot/src/edge.ts` يحملُ المحدِّدَينِ منذ CLM-0892، لكنّ `main.ts` يُطلقُ `() => buildApp()`، فالعمليةُ الحيّةُ لا تبلغُ التركيبَ أصلًا؛ والسجلُّ يقول `edge-session: gap`. و`edge.ts` بنى فوقَ `buildBotApp` المجرّد (عيبُ CLM-0900 نفسُه)، فإطلاقُهُ كما هو كانَ سيُسقطُ تدفّقاتِ السائق.

**التغيير:**
- `edge.ts` يبني فوقَ `buildApp` من `server.ts`، و`DriverBotEdgeOverrides` يمتدُّ من `DriverBotOverrides`.
- `main.ts` يُطلقُ `runBotApp(BOT, buildAppWithEdge)`.
- السجلّ: سطحُ `edge-session` في `bots/driver-bot/src/main.ts` صارَ `protected` بتوصيلٍ ودليلٍ مربوطَين.

**الدليل:** `bots/driver-bot/src/__tests__/edge-composition.test.ts` (4 حالات):

| الحالة | قبل | بعد |
|---|---|---|
| `main.ts` يُمرِّرُ `buildAppWithEdge` (هُويّةً) | FAILED | PASSED |
| `buildDriverFlows` يُستدعى معطَّلًا ومُمكَّنًا | FAILED | PASSED |
| بلا تمكينٍ من env التركيب ⇒ 401 حتى مع `process.env` | PASSED | PASSED |
| N طلبًا ⇒ 401 كلُّها، وN+1 ⇒ 429 `EDGE_RATE_LIMITED`، و`/edge/session/logout` في الدلو، وانتحالُ XFF بلا وكيلٍ موثوقٍ لا يُغيّرُ المفتاح، وعنوانٌ آخرُ لا يرثُ الرفض | PASSED | PASSED |

الحالةُ الرابعةُ تنجحُ قبلُ أيضًا لأنّها تبني `buildAppWithEdge` مباشرةً؛ ما كانَ غائبًا هو إطلاقُها من المدخل (الحالةُ الأولى). الحزمةُ 69/69. الحارسُ 29 يمرّ.

**طفرة (FACT):** حذفُ `...createEdgeSessionRateLimiters()` من `edge.ts` ⇒ الحارس `EW-PROT-WIRING`، والتركيبُ يرفضُ الإقلاع (حالتانِ تفشلان).

**ما لا يُدَّعى:**
- الجذرُ `bots/driver-bot/src/main.ts` يبقى `gap`: سطحُ `channel-webhook` عبرَ `packages/bot-runtime/src/http/server.ts` بلا حدٍّ لكلِّ مسار. فـ`GAP_CEILING` لا يُخفَّض (23)؛ لم يُصبح جذرٌ protected.
- العدُّ لكلِّ نسخة؛ لا حدَّ مشتركًا بين النسخ.
- **partner-bot: BLOCKED_BY_OWNER.** لا سطحَ جلسةٍ له: `EdgeActorType` هو `"customer" | "driver"` وحدَهما، ولا قائمةَ سماحٍ `partner-mini-app.json`. إضافةُ نوعِ فاعلٍ أو قائمةٍ اختلاقُ دورٍ؛ تحتاجُ قرارَ مالك. سطحُهُ الوحيدُ `channel-webhook` (gap كبقيّةِ البوتات).
