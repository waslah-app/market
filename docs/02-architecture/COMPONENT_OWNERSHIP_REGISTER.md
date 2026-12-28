# سجلُّ ملكيّةِ مكوّناتِ WASLA MARKET

**المصدرُ الآليُّ:** [`packages/ownership/component-ownership.json`](../../packages/ownership/component-ownership.json) — هذا الملفُّ مولَّدٌ منه للقراءة؛ وعندَ الخلافِ فالآليُّ هو الحاكم.  
**القرار:** [ADR-076](../15-decisions/ADR-076-integration-through-wasla-core-ownership-freeze.md) · **الحرّاس:** `packages/ownership` (18 اختبارًا) · **البوّابة:** `packages/ownership/gate.mjs`  
**آخرُ تحديث:** 2026-12-04

التصنيف: **A** ملكُ Market · **B** ملكُ Core · **C** ملكُ Move · **D** مختلط · **E** غيرُ محسوم.

## الجدول

| المكوّن | المسار | التصنيف | المالك | الحالة | الجداول | السبب | البديل |
|---|---|---|---|---|---|---|---|
| marketplace | `services/marketplace` | A | Market | نشط | `store_categories`, `stores` (`core_owner_identity_id`: مُعرِّفُ هويّةٍ في CORE لا هويةً موازية — D-STORE-IDENTITY · هجرة 0004), `store_reviews`, `store_staff`, `products`, `product_reviews`, `inventory_adjustments`, `product_inventory`, `marketplace_idempotency`, `marketplace_outbox`, `customer_reviews`, `customer_review_revisions`, `customer_review_core_signals` (ADR-078 · هجرة 0005) | merchants, stores, store staff, products, categories, inventory and review content are Market's; customer review content, its revision audit and the outbox of rating signals to Core are Market's too (ADR-078) — the derived reputation stays Core's | — |
| search | `services/search` | A | Market | نشط | `search_product_index`, `search_marketplace_store_state`, `search_store_index`, `search_marketplace_product_state`, `search_outbox`, `search_relay_consumed_events`, `search_relay_checkpoint` | commercial search | — |
| partners | `services/partners` | A | Market | نشط | `partner_api_credentials`, `partner_webhooks`, `partner_usage_counters`, `partner_audit_log`, `partner_lifecycle` | B2B / partner commerce surface (Core data-ownership: Market) | — |
| delivery | `services/delivery` | D | Market + Move | مجمَّد جزئيًا | `store_orders`, `store_order_items`, `store_order_transitions`, `delivery_tasks`, `delivery_task_transitions`, `delivery_outbox`, `delivery_relay_consumed_events`, `delivery_relay_checkpoint`, `delivery_inventory_observations`, `delivery_inventory_relay_consumed_events`, `delivery_inventory_relay_checkpoint`, `delivery_idempotency_keys`, `delivery_inventory_reservations`, `delivery_inventory_conflicts`, `delivery_core_fulfillment_requests`, `delivery_core_inbox`, `delivery_core_notification_requests` | store orders and inventory reservations are commercial (Market); delivery tasks, delegation to dispatch and the dispatch mirror are field execution (Move) | the commercial order stays here; field execution is requested from Core as `market.order.created.v1` and its status comes back as `core.fulfillment.*` (docs/15-decisions/ADR-076-integration-through-wasla-core-ownership-freeze.md · docs/15-decisions/ADR-077-store-order-fulfillment-through-wasla-core.md) |
| customers | `services/customers` | D | Market + Move + Core | مجمَّد جزئيًا | `customer_profiles`, `customer_saved_places`, `customer_order_requests`, `customer_order_request_stops`, `customer_outbox` | customer profile/saved places serve commerce (Market); ride and delivery order requests are Move; identity existence is Core | ride/delivery requests go to Move through Core; identity existence comes from Core `/v1/identities` |
| reputation | `services/reputation` | D | Core + Market | مجمَّد | `reputation_rulesets`, `reputation_rule_weights`, `reputation_fraud_thresholds`, `reputation_facts`, `reputation_scores`, `reputation_ratings`, `fraud_signals`, `reputation_idempotency`, `reputation_outbox` | scores, facts, fraud signals and rule weights are Core's Reputation/Trust signal; free-text review content is Market's and already lives in marketplace (store_reviews, product_reviews) | Core `/v1/reputation` and `/v1/trust`; Market publishes `market.review.rated` facts to Core, keeps review text in marketplace |
| identity | `services/identity` | B | Core | مجمَّد | `identity_users`, `identity_links`, `identity_history`, `identity_recovery_requests`, `identity_outbox`, `identity_sessions` | identity, channel links, WS- public ids and sessions are Core's (Core data-ownership) | Core `/v1/identities`, `/v1/sessions`, `/v1/sessions/current`, `/v1/sessions/revoke` via @wasla/core-client |
| audit | `services/audit` | B | Core | مجمَّد | `audit_events` | Audit entry is Core's | Core audit (written by Core on every audited command) |
| billing | `services/billing` | B | Core | مجمَّد | `billing_invoices`, `billing_settlements`, `billing_outbox`, `billing_relay_checkpoint`, `billing_relay_consumed_events`, `billing_store_order_snapshots` | Payment, Ledger, Settlement and Billing are Core's | Core `/v1/payment-authorizations`, wallets; Market commercial activation stays closed until payments/accounting/compliance are complete |
| subscriptions | `services/subscriptions` | B | Core | مجمَّد | `subscription_plans`, `subscription_plan_entitlements`, `subscriptions`, `subscription_periods`, `subscription_transitions`, `referral_codes`, `referrals`, `referral_rewards`, `subscription_idempotency`, `subscription_outbox` | Plan, Subscription, Period, Entitlement and Referral are Core's | Core `/v1/plans`, `/v1/subscriptions` |
| support | `services/support` | B | Core | مجمَّد | `support_tickets`, `support_evidence`, `support_outbox` | Support case is Core's | Core support (not yet exposed by Core — no replacement active; documented gap) |
| geography | `services/geography` | B | Core | مجمَّد | `geo_countries`, `geo_regions`, `geo_cities`, `geo_districts`, `geo_zones`, `geo_country_names`, `geo_region_names`, `geo_city_names`, `geo_district_names`, `geo_zone_names`, `geo_user_locations`, `geo_user_location_history`, `geo_outbox` | Geography reference is Core's | Core `/v1/geography` |
| negotiations | `services/negotiations` | B | Core | مجمَّد | `negotiation_policies`, `negotiation_threads`, `negotiation_rounds`, `negotiation_messages`, `negotiation_agreements`, `negotiation_price_handoffs`, `negotiation_idempotency`, `negotiation_outbox` | the Negotiation model is Core's (Core data-ownership); price handoffs feed Move rides | Core negotiation model (not yet exposed by Core — documented gap) |
| drivers | `services/drivers` | C | Move | مجمَّد | `driver_profiles`, `driver_service_zones`, `driver_vehicles`, `driver_documents`, `driver_eligibility_policies`, `driver_eligibility_log`, `driver_candidacy_publications`, `driver_outbox`, `driver_idempotency` | drivers, vehicles, documents and availability are Move's | Move, reached only through Core |
| dispatch | `services/dispatch` | C | Move | مجمَّد | `dispatch_jobs`, `dispatch_waves`, `dispatch_offers`, `dispatch_outbox`, `dispatch_idempotency` | assignment and offers are Move's | Move, reached only through Core fulfillments |
| matching | `services/matching` | C | Move | مجمَّد | `driver_candidacy`, `matching_rulesets`, `matching_decisions`, `matching_decision_candidates`, `matching_outbox`, `matching_idempotency` | matching is Move's | Move |
| orders | `services/orders` | C | Move | مجمَّد | `orders`, `order_stops`, `order_status_history`, `order_assignments`, `order_outbox` | this is the logistics order engine (searching → offered → driver states), i.e. Move's ride/trip, not the commercial order | Move; the commercial order is services/delivery store_orders |
| driver-bot | `bots/driver-bot` | C | Move | مجمَّد | — | driver channel is Move's | Move driver bot |
| driver-mini-app | `apps/driver-mini-app` | C | Move | مجمَّد | — | driver UI is Move's | Move driver app |
| customer-bot | `bots/customer-bot` | D | Market + Move + Core | مجمَّد جزئيًا | — | commerce chat is Market's; ride ordering and negotiation flows are Move/Core; it runs services/customers in process | ride flows through Move; identity through Core |
| customer-mini-app | `apps/customer-mini-app` | D | Market + Move | مجمَّد جزئيًا | — | Marketplace, Search, MyOrders (store orders), Profile are Market; RideOrder and DeliveryOrder screens order field execution (Move); Reputation screen shows Core data | RideOrder/DeliveryOrder: Move apps; Reputation: Core |
| admin-portal | `apps/admin-portal` | D | Market + Move + Core | مجمَّد جزئيًا | — | Moderation, Partners, Orders (store orders) are Market; Drivers is Move; Users, AuditLog, Billing, Support are Core | Move and Core admin surfaces |
| partner-bot | `bots/partner-bot` | E | قيد المراجعة | نشط | — | 5 files, a chat shell with no domain wiring; owner not decidable from code | — |
| observability | `services/observability` | E | قيد المراجعة | نشط | — | per-product telemetry collector; Core provides only its own metrics; kept Market-local | — |
| auth | `services/auth` | B | Core | مجلّد فارغ | — | authentication is Core's — directory holds no source | — |
| notifications | `services/notifications` | B | Core | مجلّد فارغ | — | Notification is Core's — directory holds no source | — |
| chat | `services/chat` | B | Core | مجلّد فارغ | — | Message is Core's — directory holds no source | — |
| referrals | `services/referrals` | B | Core | مجلّد فارغ | — | Referral is Core's — directory holds no source | — |
| rides | `services/rides` | C | Move | مجلّد فارغ | — | rides are Move's — directory holds no source | — |
| analytics | `services/analytics` | E | قيد المراجعة | مجلّد فارغ | — | no code — directory holds no source | — |
| compliance | `services/compliance` | E | قيد المراجعة | مجلّد فارغ | — | no code; KYC/Document are Core's, commercial compliance is Market's — directory holds no source | — |
| fraud | `services/fraud` | B | Core | مجلّد فارغ | — | fraud signals are Core trust — directory holds no source | — |
| translation | `services/translation` | E | قيد المراجعة | مجلّد فارغ | — | no code — directory holds no source | — |
| admin-web | `apps/admin-web` | E | قيد المراجعة | مجلّد فارغ | — | no source | — |
| partner-mini-app | `apps/partner-mini-app` | E | قيد المراجعة | مجلّد فارغ | — | no source | — |

## الأجزاءُ المجمَّدةُ داخلَ المكوّناتِ المختلطة

### delivery

يبقى نشطًا: `store_orders`, `store_order_items`, `store_order_transitions`, `delivery_inventory_*`, `payment mirror (until Core payments replace it)`, `Core fulfillment bridge (src/core-bridge/ — ADR-077)`

- **delegate-to-dispatch use case (src/use-cases/delegate-to-dispatch.ts)** → Move: preserved; measured 2026-12-04: called by no production entry (tests only) — must not be wired; field execution is requested through Core
- **dispatch mirror relay (src/relay.ts runRelayBatch, src/infrastructure/task-mirror-store.ts) reading dispatch_outbox** → Move: preserved; measured 2026-12-04: started by no production entry (tests only). It reads Move-owned dispatch_outbox, which ADR 0339 forbids — must not be wired
- **delivery_tasks / delivery_task_transitions and the `delivery.task_created` event** → Move: frozen 2026-12-04 (CLM-0704 · ADR-077): store-order placement no longer inserts a task nor emits `delivery.task_created`; tables, rows, migrations and history are kept read-only for audit. Field execution is requested from WASLA CORE

### customers

يبقى نشطًا: `customer_profiles`, `customer_saved_places`

- **order intake to services/orders and dispatch (ORDER_SERVICE_URL, DISPATCH_SERVICE_URL)** → Move: process start refused while either URL is set (packages/ownership/gate.mjs, env_refusals)
- **identity lookup to services/identity (IDENTITY_SERVICE_URL)** → Core: process start refused while the URL is set
- **customer_order_requests / customer_order_request_stops** → Move: rows kept; with both URLs unset the existing fail-closed adapters refuse new requests

### customer-bot

يبقى نشطًا: `store browsing / commerce messages`

- **ride/delivery order flows and negotiation flows (src/flows.ts, src/negotiation-flows.ts)** → Move: inherits the customers env refusals: without ORDER/DISPATCH URLs the in-process customers core refuses order intake

### customer-mini-app

يبقى نشطًا: `Marketplace`, `Search`, `MyOrders`, `Profile`, `SavedPlaces`, `Home`

- **screens/RideOrder.tsx, screens/DeliveryOrder.tsx** → Move: files kept; their backend (customers order intake) is refused — hiding the routes is a follow-up UI change
- **screens/Reputation.tsx** → Core: backend (services/reputation) frozen

### admin-portal

يبقى نشطًا: `Moderation`, `Partners`, `Orders`, `Dashboard`

- **screens/Drivers.tsx** → Move: backend frozen
- **screens/Users.tsx, AuditLog.tsx, Billing.tsx, Support.tsx** → Core: backends frozen

## كيف يعملُ التجميد

- **إيقافُ التشغيل:** كلُّ سكربتٍ يُشغِّلُ مكوّنًا مجمَّدًا (`start`/`dev`/`preview`/`db:migrate`/`db:push`) يبدأُ بالبوّابة، فتخرجُ العمليّةُ بالرمز 78 قبلَ أيِّ مستمعٍ أو اتّصالٍ بقاعدة. مدخلُ الحاوية (`scripts/container/entrypoint.sh`) يُنفِّذُ `start` نفسَه.
- **منعُ الكتابةِ الجديدة:** لا عمليّةَ تعملُ ⇒ لا كتابة. خدماتُ Market لا تتشاركُ قواعدَ بيانات، فلا كاتبَ آخرَ لجداولِ المكوّنِ المجمَّد.
- **القراءةُ للتدقيق:** الجداولُ والصفوفُ باقيةٌ كما هي؛ تُقرَأُ بجلسةِ قاعدةِ بياناتٍ للقراءةِ فقط عندَ الحاجة.
- **المختلط:** يُقلِعُ، لكن ليسَ ومتغيّرٌ يُعيدُ فتحَ جزئِه المجمَّدِ مضبوطٌ (`env_refusals`).
- **الإحياء:** قرارٌ معماريٌّ مقبولٌ يُعيدُ الملكيّةَ إلى Market ثمّ تغييرُ حالةِ المكوّنِ هنا بمراجعة. لا متغيّرَ بيئةٍ يتجاوزُ البوّابة.
- **ما لا يُفعَل:** لا حذفَ لملفٍّ أو جدولٍ أو صفٍّ أو ترحيلٍ أو سجلّ. الحرّاسُ تُسقِطُ أيَّ تغييرٍ يحذفُ جدولًا مُسجَّلًا أو ترحيلًا أو شفرةَ مكوّنٍ مجمَّد.

## مراجعو الشفرة (CODEOWNERS)

- **2026-12-14 (CLM-0768):** صار @xuuux-voox مالكًا مشاركًا لكلِّ مسارٍ في `CODEOWNERS`، بتوجيهِ المالك («المراجعُ المطلوبُ لطلباتِ Market هو xuuux-voox، ولا تُجعَلُ مراجعةُ skyosv10-art شرطًا إضافيًّا للدمج»). لم يُحذَف أحد، فموافقةُ أيٍّ من المالكَين تكفي لشرطِ `require_code_owner_review` في قاعدةِ «Documentation gate». هذا السجلُّ يخصُّ مراجعي الشفرة، أمّا ملكيّةُ المكوّناتِ بين المنتجاتِ في الجدولِ أعلاه فلم تتغيّر.
- **2026-12-15 (CLM-0776):** صار @xuuux-voox المالكَ الوحيدَ لكلِّ مسارٍ في `CODEOWNERS` بتوجيهِ المالك (§3 و§11)، وحُذِفَ @skyosv10-art، وأُضيفت القاعدةُ الشاملة `* @xuuux-voox`. لم تتغيّر ملكيّةُ المكوّناتِ الهندسيّةُ في هذا السجلّ.
- **2026-12-19 (CLM-0798):** صار مالكو الكودِ في `CODEOWNERS` أربعةً لكلِّ مسار (`@skyosv10-art @reeveero-tech @uxxxug @xuuux-voox`) بقرارِ المالكِ النهائيّ (التوجيه التنفيذي الشامل §6.1)؛ موافقةُ واحدٍ منهم غيرِ منشئِ الطلبِ تكفي. السياسة: `docs/00-rules/REVIEW_POLICY.md`. لم تتغيّر ملكيّةُ المكوّناتِ الهندسيّةُ في هذا السجلّ.
- **2026-12-28 (CLM-0877):** حُذف من `CODEOWNERS` سطرُ `/docs/04-api/auth.md` وحدَه: الملفُّ غيرُ موجودٍ في الشجرة، والسطرُ يسمّي الأربعةَ أنفسَهم كالقاعدةِ الشاملة `*`، فلا يتغيّرُ مالكُ أيِّ ملف. لم يُحذف أيُّ سطرٍ آخر، لأنّ كلَّ المساراتِ الأخرى موجودة (فُحصت بـ`git ls-files`). الدمجُ قرارُ المالك.

## مخاطرُ معروفة

- `services/customers` و`bots/customer-bot` بلا `IDENTITY_SERVICE_URL`: منذ CLM-0703 **يرفضانِ الإقلاعَ في الإنتاج** بدلَ قبولِ أيِّ معرّف؛ البديلُ المتساهلُ للتطويرِ وحدَه. البديلُ الصحيح (ربطُ الملفِّ بـ`principal_id` من جلسةِ Core أو بحثٌ في Core بـ`legacy_id`) قرارٌ مفتوح — [`CORE_INTEGRATION.md`](CORE_INTEGRATION.md) §6.
- ~~`delivery_tasks` ما زالَ يُكتَبُ داخلَ معاملةِ وضعِ الطلبِ التجاريّ~~ — أُغلِقَ في CLM-0704 (ADR-077): لا كتابةَ جديدة، والصفوفُ القديمةُ محفوظة.
- شاشاتُ `RideOrder`/`DeliveryOrder` في تطبيقِ العميلِ وشاشاتُ Core/Move في لوحةِ الإدارةِ محفوظةٌ وخلفيّاتُها مرفوضة؛ إخفاءُ مساراتِها في الواجهةِ تغييرٌ لاحق.

- **2026-12-21 (CLM-0826):** مجموعةُ Dependabot #106 تمسُّ `services/*/package.json` بتغييرِ نسخٍ فقط (`fastify` 5.12.10 وأدواتٌ تطويريّة)؛ لا تغييرَ في ملكيّةِ أيِّ مكوّنٍ ولا حدودِ الخدمات ولا اعتماداتٍ داخليّةٍ بينها.
