# تكاملُ MARKET مع WASLA CORE

> **الحالة:** ساريةٌ · **العنصر:** `M8-02` · **الحجز:** `CLM-0703` · **آخر تحديث:** 2026-12-04 · **المالك:** @uxxxug
> **المرجع الحاكم:** [ADR-076](../15-decisions/ADR-076-integration-through-wasla-core-ownership-freeze.md) · Move `docs/adr/0339-integration-through-core-separate-repositories.md` · Core `docs/data-ownership.md` · عقدُ Core المنشور `contracts/openapi/core-v1.yaml` و`contracts/events/*.v1.schema.json` (مستودع `uxxxug/wasla-core`، مقيسٌ على `73f14672`).

## 1. القاعدة

- Market يملكُ: التجّار، المتاجر، المنتجات، التصنيفات، الكتالوج، المخزون، الحجوزات التجاريّة، الطلبات التجاريّة، البحث التجاريّ، ونصَّ المراجعات.
- Core يملكُ: الهويّة، روابطَ القنوات، المعرّفَ العامّ، الجلسات، الأدوار، الصلاحيّات، الثقة، تجميعَ السمعة، والتنسيقَ بين المنتجات.
- Move يملكُ: السائقين، المركبات، الرحلات، المطابقة، الإسناد، التتبّع، والتنفيذَ الميدانيّ.
- **Market لا يتّصلُ بـMove إطلاقًا.** كلُّ ما يحتاجُ تنفيذًا ميدانيًّا يمرُّ عبرَ Core حدثًا، وحالتُه تعودُ من Core حدثًا. لا قراءةَ عبرَ قواعدِ بيانات، ولا جداولَ مشتركة، ولا مفاتيحَ أجنبيّةَ عابرة.

## 2. العميلُ الرسميّ: `@wasla/core-client`

الحزمةُ [`packages/core-client`](../../packages/core-client) هي **المنفذُ الوحيدُ** من Market إلى Core.

| الوظيفة | مسارُ Core | الاعتماد | ملاحظات |
|---|---|---|---|
| `resolveIdentity` | `POST /v1/identities` | اعتمادُ خدمةِ Market | متساوي القوّة بـ(channel_type, external_id)؛ Core لا يدمجُ هويّتين هنا أبدًا. الجسمُ `channel_type` و`external_id` و`display_name` فقط: لا `legacy_id` ولا `source_system` منذ CLM-0800 (قرارُ المالك §6.2، waslah-app/core#179) |
| `issueSession` | `POST /v1/sessions` | اعتمادُ الخدمة (`session.issue`) | بعدَ أن يتحقّقَ Market من المستخدمِ على قناتِه (مثل Telegram) |
| `currentSession` | `GET /v1/sessions/current` | رمزُ المستخدمِ نفسُه | التحقّقُ من الجلسةِ في كلِّ طلب |
| `revokeSession` | `POST /v1/sessions/revoke` | رمزُ المستخدم | تسجيلُ الخروج |
| `checkAccess` | `POST /v1/access/check` | رمزُ المستخدم | قرارُ الصلاحيّةِ لـCore وحدَه |
| `submitEvent` | `POST /v1/events` | اعتمادُ الخدمة (`events.submit`) | إعادةُ الإرسالِ بنفسِ `event_id` آمنةٌ (`first_delivery=false`) |
| `getReputation` / `trustOverview` | `GET /v1/reputation/…` · `GET /v1/trust/overview` | رمزُ المستخدم | قراءةٌ فقط؛ Market لا يحسبُ سمعةً |

**سلوكُ النقل:** `x-correlation-id` في كلِّ طلب (يُولَّدُ إن غاب) · مهلةٌ لكلِّ طلب (5 ث افتراضيًّا) · إعادةُ المحاولةِ للطلباتِ المتساويةِ القوّةِ فقط وعلى (لا استجابة، 408، 429، 5xx) فقط · قاطعُ دائرةٍ (5 إخفاقاتٍ متتاليةٍ ⇒ مفتوحٌ 10 ث ثمّ مسبارٌ واحد) · `https` إلزاميٌّ (و`http` محلّيٌّ للاختبارِ فقط، ومرفوضٌ مع `NODE_ENV=production`). **وإعادةُ المحاولةِ لا تُخفي 5xx (CLM-0785):** كلُّ نتيجةٍ قابلةٍ للإعادةِ تُبلَّغُ عبرَ `onRetryableFailure` (الافتراضيُّ سطرُ JSON واحدٌ على stderr بالحدثِ `core.retryable_failure`: الطريقةُ والمسارُ والحالةُ والمحاولةُ و`willRetry` ومعرّفُ الترابط، بلا رمزٍ ولا جسم) وتُعَدُّ في `CoreHttp.stats` (`retryableFailures` و`recoveredAfterRetry`) حتى لو نجحت محاولةٌ لاحقة؛ وفشلُ المُبلِّغِ لا يغيّرُ نتيجةَ الطلب. السببُ: سباقُ أوّلِ اتصالٍ في CORE (#151) ردَّ 500 على 138 من 240 نداءً متزامنًا والعميلُ يُعيدُ نجاحًا ولا يسجّلُ شيئًا.

**الإعداد (من البيئةِ فقط، بلا قيمٍ افتراضيّةٍ للأسرار):** `WASLA_CORE_URL` · `WASLA_CORE_SERVICE_TOKEN` · `WASLA_CORE_WEBHOOK_SECRET` (≥ 32 حرفًا) · `WASLA_CORE_TIMEOUT_MS` (اختياريّ). اعتمادُ خدمةِ Market يُصدَرُ على مضيفِ Core بـ`node dist/platform/bootstrap/main.js --service-name wasla-market --organization <id> --roles service` ويُحفَظُ في مخزنِ الأسرار، لا في المستودع.

## 3. المصادقةُ والتفويض (`CoreSessionVerifier`)

1. الرمزُ يُقرَأُ من `Authorization: Bearer` وحدَه؛ ترويسةٌ مكرّرةٌ أو مشوّهةٌ ⇒ 401. **لا يُقبَلُ معرّفُ مستخدمٍ أو دورٌ أو منظّمةٌ من جسمِ الطلبِ أو الاستعلام.**
2. يُسأَلُ Core في كلِّ طلبٍ افتراضيًّا، فالإبطالُ نافذٌ في الطلبِ التالي مباشرةً. ذاكرةٌ موجبةٌ اختياريّةٌ سقفُها 30 ث. **منذ CLM-0801 (CORE B-42، waslah-app/core#178):** الذاكرةُ لا تخدمُ قرارًا يحملُ عضويّةً أبدًا: `requirePermission` يقرأُ الجلسةَ من Core في كلِّ نداء، وإصابةُ الذاكرةِ في `verify` تُعيدُ `organization_ids` و`roles` و`permissions` فارغة. ومع `maxCacheMs > 0` قد تمرُّ جلسةٌ أُبطِلَت في `verify` المجرّدِ حتّى `maxCacheMs`؛ فمن يحتاجُ الإبطالَ فوريًّا يُبقي الافتراضيَّ 0 (ولا مستدعيَ إنتاجيًّا اليومَ يضبطُه).
3. Core غيرُ متاح ⇒ **رفضٌ (503)**، لا سماح.
4. اعتمادُ خدمةٍ (`service_name` غيرُ فارغ) لا يتصرّفُ مستخدمًا نهائيًّا ⇒ 403.
5. `requirePermission` يسألُ `/v1/access/check` برمزِ المستخدمِ نفسِه. لا جدولَ أدوارٍ موازٍ في Market.
6. التاجرُ = `org_admin` في منظّمتِه على Core · موظّفُ المتجر = `org_member` · المستخدمُ العاديّ بلا عضويّة. منحُ العضويّةِ عمليّةُ Core (`POST /v1/memberships`) يجريها مشغّلٌ أو `org_admin`.

## 4. الطلبُ التجاريّ ← التنفيذُ الميدانيّ

```
Market: store_order (معاملةٌ واحدة) ─► outbox ─► CoreEventSink ─► POST /v1/events  market.order.created v1
Core:   fulfillment ─► (Move عبرَ Core فقط)
Core:   core.fulfillment.{created,dispatched,completed,cancelled,executed_after_cancellation} v1 ─► webhook موقَّعٌ إلى Market
Market: CoreWebhookReceiver ─► inbox (dedupe بـevent_id في معاملةِ الأثرِ نفسِها) ─► حالةُ الطلبِ التجاريّ + مرجعُ fulfillment فقط
```

- الحمولةُ الصادرة: `{order_id, organization_id, requested_service, payment_authorization_id?}` — لا بياناتِ سائقٍ ولا مركبةٍ ولا رحلة.
- الواردُ يحملُ `order_reference` (= `order_id` الخاصّ بـMarket) و`fulfillment_id` و`job_reference` — مراجعُ مُعتِمة. Market يحفظُ المرجعَ فقط.
- **الحالةُ الآن (CLM-0704 · ADR-077):** `services/delivery` مربوطٌ بـCORE عبرَ `src/core-bridge/`:
  - تأكيدُ الطلبِ التجاريِّ يكتبُ صفًّا في `delivery_core_fulfillment_requests` داخلَ معاملةِ التأكيدِ نفسِها (outbox)، ومعرّفُ الحدثِ ثابتٌ فيه.
  - المُرحِّلُ (`pnpm --filter @wasla/delivery-service core-bridge`) يُرسلُ `market.order.created.v1` إلى `POST /v1/events` بمفتاحِ تكرارٍ هو معرّفُ الحدث: `FOR UPDATE SKIP LOCKED` · تراجعٌ أُسّيّ · 4xx (عدا 408/429) ⇒ رسالةٌ ميّتة · حدٌّ أقصى 12 محاولة · `replayDeadLetters` لإعادة التشغيل.
  - المستقبِلُ `POST /core/events` يتحقّقُ من توقيعِ `x-wasla-signature` (HMAC-SHA256) ويُسجِّلُ `x-wasla-event-id` في `delivery_core_inbox` قبلَ المعالجة (مرّةً واحدةً فعليًّا)، ويُطبِّقُ `core.fulfillment.*` بترتيبٍ رُتبيٍّ لا يرجعُ للخلف، ولا يخزّنُ مرجعَ المهمّةِ أو بياناتِ السائق.
  - `/health` · `/ready` (يفحصُ القاعدة) · `/metrics-lite`.
- **المتغيّرات:** `WASLA_CORE_URL` · `WASLA_CORE_SERVICE_TOKEN` · `WASLA_CORE_WEBHOOK_SECRET` · `WASLA_CORE_ORGANIZATION_ID` (إلزاميٌّ في الإنتاج) · `WASLA_CORE_REQUESTED_SERVICE` (افتراضيًّا `delivery`) · `CORE_BRIDGE_PORT` · `WASLA_CORE_RELAY_INTERVAL_MS`. لا قيمةَ سرّيّةَ في المستودع.
- **لم يُنجَز بعد:** حالةُ الطلبِ التجاريِّ (`fulfillment_state`) لا تتحرّكُ بعدُ بأحداثِ CORE — تُسجَّلُ حالةُ التنفيذِ في جدولِ الجسرِ فقط (M8-04).

## 5. استقبالُ أحداثِ Core (`CoreWebhookReceiver`)

بالترتيب، ولا يُوثَقُ بخطوةٍ قبلَ نجاحِ سابقتِها: (1) HMAC-SHA256 على البايتاتِ الخامِ (`x-wasla-signature: sha256=<hex>`) بمقارنةٍ ثابتةِ الزمن ⇒ 401 دونَ أيِّ أثر؛ (2) الغلاف: `producer = wasla-core`، النوعُ `core.*`، و`x-wasla-event-id` يطابقُ `event_id`؛ (3) الأنواعُ المشترَكُ فيها فقط (غيرُها 422 — Core يعدُّه نهائيًّا فلا عاصفةَ إعادة)؛ (4) `InboxStore.runOnce` يُدرِجُ المعرّفَ وينفّذُ الأثرَ في **معاملةٍ واحدة**: التكرارُ ⇒ 200 بلا أثر؛ فشلُ المعالج ⇒ 500 بلا تسجيل ⇒ Core يعيدُ المحاولةَ ثمّ يرسلُ إلى رسائلَ ميّتةٍ قابلةٍ لإعادةِ التشغيل (`events.replay`). اشتراكاتُ Core لا تقبلُ إلّا `https`.

## 5-أ. مالكُ المتجرِ: هويّةُ CORE لا هويةً موازية (D-STORE-IDENTITY)

العمودُ `stores.core_owner_identity_id` (هجرة `0004_store_core_owner`، صاعدةٌ وهابطة) يحملُ **مُعرِّفَ هويّةٍ في CORE**، ولا يحملُ Market اسمًا ولا بريدًا ولا معرّفَ جلسةٍ بديلًا. الربطُ يمرُّ بوكيلٍ واحدٍ (`CoreIdentityDirectory` → `CoreHttpIdentityDirectory`) يقرأُ الهويةَ عبرَ `GET /v1/identities/{identity_id}` قبلَ الكتابةِ، ويكتبُها فقط إن كانت قائمةً؛ و**بلا عميلِ CORE مُهيَّأٍ لا يُكتبُ الرابطُ أصلًا** (فشلٌ مغلق: الخدمةُ تُقلِعُ وتخدُمُ المتاجرَ وترفضُ ربطًا لا تستطيعُ التحقّقَ منهُ).

المسارُ `PUT /stores/{storeSlug}/core-owner` يربِطُ أو ينقلُ أو يفكُّ الربطَ (`core_owner_identity_id: null`). وهو **أشدُّ** من كتابةِ المتجرِ العاديّة لأنّه فعلُ ملكيّة: يلزمُه نطاقُ `marketplace:store:write` **و**مستخدمٌ نهائيٌّ مُتحقَّقٌ منه بتوكيدِ ADR-060 (`x-wasla-user-assertion`) هو مالكُ المتجرِ المخزَّن — في **كلّ** أوضاعِ التوكيد. بلا مستخدمٍ مُتحقَّقٍ منه (رمزُ خدمةٍ وحدَه، أو وضعُ `off`/`observe` بلا توكيد) يُرفض بـ`400` يُسمّي الترويسة؛ ومستخدمٌ مُتحقَّقٌ منه ليس المالكَ يُجاب بـ`404` كسائرِ هذا الحدّ؛ وفي `enforce` يُرفض غيابُ التوكيدِ بـ`401` من الحدّ. والقاعدةُ نفسُها على `core_owner_identity_id` في `POST /stores`.

**ترتيبُ التنفيذ وذرّيّتُه (مراجعة #34):**

1. يُسألُ CORE **قبل** فتحِ المعاملة — نداءُ شبكةٍ داخلَ معاملةٍ يُمسكُ قفلَ الصفِّ واتّصالَ الحوضِ طوالَ انتظارِ CORE، وانقطاعُه كان سيُكدّسُ الكُتّاب. (مُثبَتٌ باختبارٍ يقيسُ `pg_stat_activity` أثناءَ السؤال.)
2. في معاملةٍ واحدة: قفلُ صفِّ المتجر (`FOR UPDATE`)، قراءةُ الرابطِ السابقِ تحتَ القفل، تحديثُ العمود، وإلحاقُ حدثِ `marketplace.store_core_owner_changed` (`linked`/`transferred`/`revoked`، بالسابقِ واللاحقِ والفاعل) بالصندوقِ الصادر. فإمّا العمودُ وحدثُه معًا وإمّا لا شيء.
3. إعادةُ القيمةِ الحاليّةِ لا تكتبُ شيئًا ولا حدثًا، فإعادةُ `PUT` لا تُنتجُ أثرًا ثانيًا.
4. نقلانِ متزامنانِ يتسلسلانِ على القفل: سلسلةُ الأحداثِ (سابقٌ ← لاحق) بلا فجوةٍ وتنتهي عند قيمةِ العمود (مُثبَتٌ باختبارِ تزامن).

حالاتُ CORE: هويّةٌ غيرُ موجودةٍ (`404` من CORE) أو موقوفةٌ أو مدموجة ⇒ `400 MARKETPLACE_VALIDATION_FAILED` على `core_owner_identity_id`؛ انقطاعُ CORE أو مهلتُه أو أيُّ خطأٍ آخر ⇒ `503 MARKETPLACE_UNAVAILABLE` بلا كتابة — فلا يُقرأُ الانقطاعُ «الهويّةُ غيرُ موجودة».

**ما لا يفعلهُ هذا (مخاطرُ مُعلَنة):** لا ينقلُ الملكيّةَ التجاريّة (`owner_public_id`) ولا عضويّاتِ CORE؛ ولا يتحقّقُ أنّ الهويّةَ عضوٌ في منظّمةٍ بعينِها لأنّ قراءةَ الهويّةِ في CORE غيرُ مُقيَّدةٍ بالمنظّمة (بندٌ في CORE)؛ ولا ناشرَ بعدُ لصندوقِ `marketplace_outbox` (دَينُ Phase 09 المُعلَن) فالحدثُ مُسجَّلٌ ذرّيًّا وغيرُ منشور. وبين سؤالِ CORE والكتابةِ نافذةٌ قصيرةٌ قد تُوقَفُ فيها الهويّة — مقبولةٌ لأنّ CORE مصدرُ الحالةِ عند كلِّ استعمالٍ لاحق.

**التهيئة:** `WASLA_CORE_URL` و`WASLA_CORE_SERVICE_TOKEN` (مسجَّلانِ في `packages/config/env-registry.json` وقارئُهما `services/marketplace/src/http/server.ts`). غيابُهما لا يمنعُ الإقلاعَ ولا خدمةَ المتاجرِ — يمنعُ الربطَ وحدَه.

## 5-ب. طلبُ إشعارٍ عبرَ CORE (`market.notification.requested` v1 · CLM-0741)

العقدُ ملكُ CORE: [`contracts/events/market.notification.requested.v1.schema.json`](https://github.com/uxxxug/wasla-core/blob/main/contracts/events/market.notification.requested.v1.schema.json) وقرارُه [ADR 0026](https://github.com/uxxxug/wasla-core/blob/main/docs/adr/0026-product-notification-requests.md). يطلبُ MARKET، ويقرّرُ CORE ويتكلّم: يُرسِلُ MARKET **مفتاحَ قالبٍ** (`order_confirmed` · `order_ready`) و**حقائقَ مسمّاةً** (`order_reference` · `store_name`) ومعرّفَ **هويّةٍ في CORE**، ولا يُرسِلُ نصًّا ولا عنوانًا ولا رمزَ قناة.

- **المُنشئ:** `marketNotificationRequested` في `packages/core-client/src/envelopes.ts` يطبّقُ قواعدَ مُطبِّعِ حافّةِ CORE نفسَها (القوالبُ والقنواتُ مغلقة، الحقائقُ قيمٌ مفردةٌ بمفاتيحَ صغيرة، الحقائقُ التي يطلبُها كلُّ قالب)، فما سيرفضُه CORE يُرفَضُ قبلَ الصندوقِ الصادر.
- **الصندوقُ الصادر:** `delivery_core_notification_requests` (هجرة `0008_core_notification_requests`، صاعدةٌ وهابطة، إضافيّة). `enqueueCoreNotification(db, …)` يكتبُ داخلَ معاملةِ المُستدعي، وهو متساوي الأثرِ على `request_id` (`ON CONFLICT DO NOTHING`).
- **المُرحِّل:** `CoreNotificationRelay` في عمليّةِ الجسرِ نفسِها (`startCoreBridge`)، بالضماناتِ نفسِها التي لمُرحِّلِ التنفيذ: `FOR UPDATE SKIP LOCKED`، ومعرّفُ حدثٍ ثابتٌ لكلِّ صفّ، وتراجعٌ أُسّيٌّ على الشبكةِ و5xx و408 و429، وصندوقُ رسائلَ ميّتةٍ على رفضٍ تعاقديٍّ 4xx أو استنفادِ المحاولات، وإعادةٌ يدويّة. ويُضيفُ CORE منعَ تكرارٍ ثانيًا على `wasla-market:<request_id>`. السجلُّ يذكرُ الطلبَ والقالبَ ولا يذكرُ المستلِمَ ولا الحقائق. `/metrics-lite` يُضيفُ `notifications` إلى شكلِه القائمِ بلا كسرِه.
- **ما يعنيه `202`:** «قُبِل» لا «سُلِّم». المستلِمُ غيرُ المؤهَّلِ يُرفَضُ ويُدقَّقُ داخلَ CORE، ونتيجةُ التسليمِ سجلُّ CORE (`GET /v1/notifications`) لا هذا الجدول.

**ما لم يُربَطْ بعدُ ولماذا (BLOCKED — قرارُ مالكٍ D-CUSTOMER-IDENTITY):** لا يستدعي تأكيدُ الطلبِ `enqueueCoreNotification` بعد، لأنّ العقدَ يطلبُ `recipient_identity_id` (هويّةً في CORE)، وعميلُ MARKET لا يملكُ هويّةً في CORE: `store_orders.customer_ref` معرّفٌ عامٌّ `WS-…` (§6)، والمرتبطُ بـCORE اليومَ مالكُ المتجرِ وحدَه (§5-أ). وتوليدُ هويّةٍ موازيةٍ أو تخمينُها ممنوعٌ بقاعدةِ عدمِ تكرارِ منطقِ الهويّة. والخياراتُ للمالك: (أ) ملفُّ العميلِ يحملُ `core_identity_id` يُكتَبُ من جلسةِ CORE المُتحقَّقِ منها (`CoreSessionVerifier` قائمٌ ولم يُستعمَلْ في خدمةٍ بعد)، أو (ب) بحثٌ في CORE مُقيَّدٌ بـ`(source_system, legacy_id)` للمعرّفاتِ القديمة. وإلى أن يُتَّخذَ القرار: إشعارُ مالكِ المتجرِ (`stores.core_owner_identity_id`) ممكنٌ تقنيًّا بالمسارِ نفسِه، لكنّ قالبَي CORE موجَّهانِ إلى العميلِ، فلم يُربَطْ لهُ شيءٌ حتى لا يُرسَلَ إلى التاجرِ نصٌّ كُتِبَ للعميل.

**القناةُ الحقيقيّة (BLOCKED — إجراءٌ خارجيٌّ للمالك):** التسليمُ الفعليُّ إلى Telegram يحتاجُ `TELEGRAM_BOT_TOKEN` في بيئةِ مُرحِّلِ CORE (سرٌّ لا يُرسَلُ إلى أحدٍ ولا يدخلُ المستودع)، وربطَ المستلمِ بحسابِ Telegram مُتحقَّقٍ منه. في CI يعملُ مُكيِّفُ Telegram **الحقيقيُّ** في CORE أمامَ **محاكٍ** لواجهةِ Bot API (رمزٌ بشكلِ الواجهةِ يُولَّدُ في التشغيلِ ولا يُرسَلُ شيءٌ خارجَ المُشغِّل) — فالمُثبَتُ هو السلوكُ حتى حدِّ المزوِّد، لا تسليمٌ إلى شخصٍ حقيقيّ.

## 6. الهويّةُ في `services/customers` و`bots/customer-bot`

خدمةُ الهويّةِ في Market مجمَّدة (ملكُ Core)، وCore لا يعرضُ بعدُ بحثًا عن المعرّفاتِ العامّةِ القديمةِ `WS-`. لذلك: **في الإنتاجِ يرفضُ الإقلاعُ** بدلَ قبولِ أيِّ معرّف (`IdentityVerificationUnavailableError`)، وخارجَ الإنتاجِ يبقى البديلُ المتساهلُ للتطويرِ وحدَه. البديلُ الصحيح: ملفُّ العميلِ يُربَطُ بـ`principal_id` من جلسةِ Core المُتحقَّقِ منها، أو يُضافُ في Core بحثٌ مُقيَّدٌ بـ`(source_system, legacy_id)` — قرارٌ في Core لم يُتَّخذ بعد. **لا يُعادُ إصدارُ معرّفاتِ `WS-`/`WSL-` القائمة.**


### ملاحظة تشغيل (CLM-0774، M2-02)
`packages/core-client` و`packages/outbox` وحزم `packages/contracts/*` تكسب شرط تصدير `wasla-runtime` يشير إلى `./dist/index.js`. الصورة تحمّل الشيفرة المترجمة بدل `tsx`. لا يتغير أي عقد أو مخطط أو اسم حدث أو مسار HTTP أو سلوك عميل: `types` و`import`/`default` ما زالت تشير إلى `src/` للتطوير والاختبار. اختبار Market ⇄ Core الحقيقي (`core.integration.test.ts`) لم يتغير.

### ملاحظة أمان (CLM-0922)

`CoreHttp` يحذفُ الشرطاتِ الأخيرةَ من `CORE_BASE_URL` بحلقةٍ خطّيّةٍ داخلَ `packages/core-client` (الحزمةُ لا تعتمدُ على `@wasla/service-auth`). العنوانُ الناتجُ مطابقٌ للسابق؛ التغييرُ يُزيلُ التراجعَ التربيعيّ فقط. القاعدة: `docs/00-rules/SECURITY_RULES.md` §16.

## 7. الأدلّة

- `packages/core-client/src/__tests__/client.test.ts` — 32 اختبارًا (منها 3 لتبليغِ إعادةِ المحاولة، CLM-0785، و1 لغيابِ حقولِ الهويّةِ القديمة، CLM-0800) (نقل، مهلة، إعادة، قاطع، مصادقة، تفويض، webhook، outbox).
- `packages/core-client/src/__tests__/core.integration.test.ts` — 13 سيناريو ضدّ **Core حقيقيّ** على قاعدةِ بياناتٍ منفصلة (`core_it`)، تُشغَّلُ بـ`WASLA_CORE_IT_*` وتُتخطّى بدونِها. شُغِّلت محلّيًّا 2026-12-04 على Core `73f14672`: 13/13، و2026-12-06 على `be5c8e0`: 13/13.
- `services/delivery/src/__tests__/core-bridge.integration.test.ts` — 8 (صادرٌ وواردٌ وسباقُ مُرحِّلَين وفشلُ المستهلِك؛ واحدٌ أمامَ Core حقيقيّ).
- `services/delivery/src/__tests__/core-notification.integration.test.ts` — 7 على PostgreSQL حقيقيّ (رفضٌ قبلَ الصندوق، تساوي الأثرِ والمعاملة، الحقولُ السبعةُ بالضبط، تراجعٌ وإعادةٌ بالمعرّفِ نفسِه، رسائلُ ميّتةٌ وإعادة، سباقُ مُرحِّلَين، سجلٌّ بلا بياناتٍ شخصيّة) — CLM-0741.
- `services/delivery/src/__tests__/core-cross-system.integration.test.ts` — 8 سيناريو (منها اثنانِ للإشعار، CLM-0741) عابرةٌ للأنظمة (MARKET ⇄ Core حقيقيّ ⇄ محاكي MOVE، ثلاثُ قواعدَ منفصلة) ومصفوفةُ الـ22: [`docs/12-testing/CROSS_SYSTEM_E2E.md`](../12-testing/CROSS_SYSTEM_E2E.md).
- **في CI (CLM-0709):** وظيفةُ `core-e2e` تُشغِّلُ الملفَّين أعلاه أمامَ CORE حقيقيٍّ عندَ بصمةٍ مثبَّتة (`WASLA_CORE_SHA`) بـ`WASLA_CORE_IT_REQUIRED=1` و`WASLA_CORE_E2E_REQUIRED=1`، فغيابُ البيئةِ فشلٌ لا تخطٍّ. تصحيح: كان هذا السطرُ يقولُ إنّ مستودعَ Core خاصٌّ ويحتاجُ مفتاحَ نشر؛ والقياسُ 2026-12-06 أنّ `github.com/uxxxug/wasla-core` عامّ، فلا سرَّ ولا قرارَ مالكٍ مطلوب. الوصفة: [`CROSS_SYSTEM_E2E.md`](../12-testing/CROSS_SYSTEM_E2E.md).
- **وقتُ التشغيل (CLM-0754):** `packages/core-client` و`packages/outbox` يعملانِ على Node 26.15.0 في CI والصورة؛ لم يتغيّرْ فيهما إلّا `@types/node` 26 في `package.json`، ووظيفةُ `core-e2e` تُعيدُ تشغيلَ السيناريوهاتِ أعلاه أمامَ CORE حقيقيٍّ على Node 26 داخلَ حاويةِ `node:26.15.0-alpine`.
- **أدواتُ الاختبار (CLM-0757):** في `packages/core-client` و`packages/outbox` وحزمِ `packages/contracts/*` لم يتغيّرْ إلّا `vitest` من 4.1.12 إلى 5.1.2 في `devDependencies`؛ لا تتغيّرُ شيفرةُ الإنتاجِ ولا العقودُ ولا مخطّطاتُ الأحداث، ووظيفةُ `core-e2e` تُعيدُ تشغيلَ السيناريوهاتِ أمامَ CORE حقيقيٍّ.
