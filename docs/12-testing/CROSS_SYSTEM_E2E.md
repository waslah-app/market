# اختباراتُ التكاملِ العابرةِ للأنظمة — MARKET ⇄ CORE ⇄ MOVE

**البند:** M8-04 · **القرار:** [ADR-076](../15-decisions/ADR-076-integration-through-wasla-core-ownership-freeze.md) · [ADR-077](../15-decisions/ADR-077-store-order-fulfillment-through-wasla-core.md) · Move ADR 0339.
**آخرُ قياس:** 2026-12-06 — في CI بوظيفةِ `core-e2e` (CLM-0709) ومحلّيًّا بالسكربتِ نفسِه. تصحيح: كان هذا السطرُ يقولُ إنّ CORE مستودعٌ خاصٌّ لا يُسحَبُ في CI؛ والقياسُ أنّ `github.com/uxxxug/wasla-core` **عامّ**، فتسحبُه الوظيفةُ بلا أيِّ سرٍّ عندَ بصمةٍ مثبَّتة.

## ما يعملُ فعلًا في الاختبار

| النظام | ما يعمل | قاعدتُه |
| --- | --- | --- |
| WASLA CORE | الواجهةُ `node dist/server.js` ومعالجُ الأحداثِ `node dist/relay.js` (المستودعُ `uxxxug/wasla-core`) | PostgreSQL مستقلّة (`core_it`) |
| WASLA MARKET | حالاتُ استخدامِ الطلبِ التجاريِّ + عمليّةُ الجسرِ الحقيقيّةُ `startCoreBridge` (مُرحِّلُ outbox + صندوقُ واردٍ موقَّع) | PostgreSQL مستقلّة (`delivery_it`) |
| MOVE (محاكٍ) | خادمٌ يستقبلُ `core.fulfillment.created` موقَّعًا من CORE فقط، ويجيبُ CORE فقط بـ`move.job.*` باعتمادِ خدمةِ `wasla-move` | — |
| Telegram Bot API (محاكٍ · CLM-0741) | خادمُ TLS يجيبُ `sendMessage` كما تجيبُ الواجهة، ويُسجِّلُ كلَّ نداء، ويُفشِلُ النداءَ الأوّلَ لمحادثةٍ عندَ الطلب. يُرسِلُ إليه مُكيِّفُ Telegram **الحقيقيُّ** في مُرحِّلِ CORE (`TELEGRAM_API_BASE`) برمزٍ بشكلِ الواجهةِ يولِّدُه `up.sh` — ليس رمزَ بوتٍ حقيقيًّا | — |

لا جدولَ مشترك، ولا قراءةَ عابرةً للقواعد، ولا عنوانَ لـMOVE لدى MARKET ولا العكس. CORE لا يُسلِّمُ إلّا إلى `https` فالمستقبِلانِ خلفَ TLS بشهادةٍ محلّيّة.

## في CI: وظيفةُ `core-e2e` (CLM-0709)

- تسحبُ `waslah-app/core` عندَ البصمةِ المثبَّتةِ `WASLA_CORE_SHA` في `.github/workflows/ci.yml` (حاليًّا `da9e2c5e4a3796b7452ceab6129013d44ae1b54a` منذ CLM-0851 بعدَ CORE #199 (XPIN-01: إضافةُ مرجعَي اختبارٍ لـTools #54 في `contracts/registry.json`؛ لا تغييرَ في `src/` ولا `db/`، ولا عقدَ يستهلكُه MARKET تغيّر — وقبلَه `065f6a653f8adfaf93c7a44a855ceb07bafa5ee1` منذ CLM-0842 بعدَ CORE #187 (حذفُ إعفاءِ نسخةِ Move Pro المنقولةِ في `contracts/registry.json` وتثبيتُ Move Pro `03598146`؛ لا تغييرَ في `src/` ولا `db/`، ولا عقدَ يستهلكُه MARKET تغيّر — وقبلَه `a75c3d61eeccbce6b9d685470cad766850ca161c` منذ CLM-0840 بعدَ CORE #186 (ADR 0039: `POST /v1/trust/commands` يجيبُ `410 TRUST_MOVED`، وwaiver مؤقّتٌ لنسخةِ Move Pro؛ لا يستدعي MARKET هذا المسار، ولا تغييرَ في `db/` — وقبلَه `8e23534b160c57f6179a972a702e8cf47e9ea166` منذ CLM-0834 بعدَ CORE #184 (سجلُّ العقود: حذفُ إعفاءٍ منتهٍ غيرِ مستعمَلٍ وتثبيتاتُ المستهلكين، ومعه #182 ‏TypeScript 7.1.2 و#183 وثائق؛ لا تغييرَ في `src/` ولا `db/`، ولا عقدَ يستهلكُه MARKET تغيّر — وقبلَه `52f296a4ab8a52e8c288a287f574d925238d13f5` منذ CLM-0815 بعدَ CORE #181 (تغيّرَ سطحُ عقدِ CORE بعدَ `f9da69b2`؛ لا عقدَ HTTP يستهلكُه MARKET بعدَ CLM-0800 — وقبلَه `f9da69b2e6b295f0508ef044d6e61946c79ded78` منذ CLM-0814 بعدَ CORE #180 (تثبيتاتُ المستهلكين وسجلُّ العقود فقط؛ قبلَه `a1cedb65` منذ CLM-0813 بعدَ CORE #178 (B-42): عضويّةٌ بإصدارٍ وإلغاءٍ وانتهاء، وحقولٌ إضافيّةٌ في `Membership` (`version` و`expires_at` و`revoked_at`)، وهجرةُ `0036`؛ لا عقدَ يستهلكُه MARKET تغيّر — وقبلَه `27b6d0a0b6469dd4c9d2f19e5375027365452628` منذ CLM-0797 بعدَ CORE #165 و#167 و#148 و#147 و#157 — سقفُ الشبكةِ في محدِّدِ المعدّلِ (F-RL-1: IPv6 بـ/64 وعناوينُ IPv4 المضمَّنة) في `src/platform/http/` و`src/app.ts`، والهجرة 0033 (الجداولُ الإلحاقيّةُ ترفضُ TRUNCATE)؛ لا عقدَ يستهلكُه MARKET تغيّر — وقبلَه `922108e3ea69ddadd2e7b89f1be4c62005ae75a2` منذ CLM-0794 بعدَ CORE #144 و#171 — الدفعةُ الأولى من RLS: `idempotency_key` بسياسةٍ لكلِّ مُستدعٍ، ودورُ التشغيلِ بلا BYPASSRLS؛ يُسحَبُ CORE من `waslah-app/core` — وقبلَه `631a816a76d8f61814a4e08b70346b67f2fb01e9` منذ CLM-0793 بعدَ CORE #149 و#169 و#170 — إعلانُ مراجعِ tools#34 وmove-pro#81 في `contracts/registry.json`، وفصلُ دورِ التشغيلِ عن المالكِ في `deploy/`، وإيقافُ مخزنِ أدلّةِ Tools صراحةً في حزمةِ التكامل؛ لا تغييرَ في `src/` فالتشغيلُ مطابقٌ لـ`fbb74dc5` — وقبلَه `fbb74dc556ed77454889b2bcd8c5807f2890130a` منذ CLM-0788 بعدَ CORE #166 — إعلانُ اختبارِ S18b لـ`POST /v1/identities` في `contracts/registry.json` ووثائقُ السجلّ فقط، لا تغييرَ في `src/` ولا `db/` فالتشغيلُ مطابقٌ لـ`aa69118d` — وقبلَه `aa69118d8a70432db6019884b79424c8a1299eb2` بعدَ CORE #154 و#163 و#164 — سقفُ الأدوارِ على إصدارِ الجلساتِ (B-42a) ومنحِ العضويّات (F-AUTHZ-1) في `src/modules/identity-access/http.ts`، وأطرافٌ في `contracts/registry.json` — وقبلَه `1e1575d65624e630aa007974201d8f866871ea43` منذ المراجعةِ الثالثةِ لـCLM-0783 بعدَ CORE #160 — استثناءُ مرجعِ اختبارِ Tools لـ`/v1/plans` في `contracts/registry.json` ووثائقُ السجلّ فقط، لا تغييرَ في `src/` ولا `db/` فالتشغيلُ مطابقٌ لـ`38d4275` — وقبلَه `38d42751215ad7e5e3dfc66c66cfc3d052f87e71` منذ المراجعةِ الثانيةِ بعدَ CORE #153 — مسارا محوِ أساسِ الربطِ ومحوِ `legacy_id` والهجرة 0034، إضافيّةٌ ولا يستدعيها MARKET — وقبلَه `eb905abe` بعدَ CORE #159 — مساراتُ المشغّلِ تتطلّبُ `platform_admin`، وقبلَه `aa670d7a` بعدَ CORE #151 (سباقُ أوّلِ اتصالٍ يُحَلُّ بقفلٍ استشاريٍّ على القناةِ بدلَ 500 — في `src/modules/identity-access/service.ts` خارجَ سطحِ `pin-fresh.sh`، فلم يرصدْه الحارس) و#131 (الهجرة 0031 لطبقةِ المحافظات، إضافيّة؛ لا عقدَ يستهلكُه MARKET تغيّر)؛ S18 مقيسٌ: [`2026-12-16-clm-0783-core-pin-s18.md`](2026-12-16-clm-0783-core-pin-s18.md) — كانت `86833d2c14fd36fccb217d14d124a14bc6b97f51` منذ CLM-0780 بعدَ CORE #145 و#150 (`contracts/registry.json` و`tests/contract-registry.test.ts` ووثائقُ السجلّ: أطرافُ Move Pro المخطَّطةُ لـ`/v1/plans` — بيانات سجلٍّ لا تغيّرُ `src/` ولا `db/`؛ التشغيلُ مطابقٌ لـ`1ae23896`) — كانت `1ae23896d7636fafaf2df4201a9cc486ca2dc565` منذ CLM-0774 بعدَ CORE #134 و#135 و#140 و#142 و#143 (وثائقُ الكتبِ الماليّةِ والهجرة 0032 وتركيبُ طبقةِ المالية في `src/app.ts` بمدفوعاتٍ معطَّلةٍ افتراضيًّا، وأطرافٌ في `contracts/registry.json` — إضافيّ؛ لا عقدَ يستهلكُه MARKET تغيّر) — كانت `1e817af5a20522db7c1bfbcfea4ae5f007a58899` في CLM-0769 بعدَ CORE #130 و#137 و#139 (`POST /v1/tools/access/check` وصلاحيّتا `tools.execute`/`tools.approve` — إضافيّ؛ لا عقدَ يستهلكُه MARKET تغيّر) — كانت `effbaa5e` في CLM-0763، كانت `743920c2` في CLM-0762، ثمّ `0453cb33` أوّلَ CLM-0763، ثمّ `8bef34ac` بعدَ CORE #129 (`contracts/registry.json` ووثائقُ واختبارٌ في CORE فقط — لا تغييرَ في `src/` فالتشغيلُ مطابقٌ لـ`0453cb3`)، ثمّ `effbaa5e` بعدَ CORE #132 و#133 (وحدةُ `books` و`money/policy-engine` في `src/` — أُعيدَ القياسُ على CORE `effbaa5` الحقيقيّ: 2/2 · 16/16 · 8/8)؛ رُفِعَت في CLM-0755 إلى `d329b7d7` ثمّ إلى `818f35b1` بعدَ CORE #104 و#105: `contracts/registry.json` وعقدا `move.payment.provider_captured/refunded` v1 الجديدانِ — لا عقدَ يستهلكُه MARKET تغيّر — ثمّ إلى `a7ae4da1` بعدَ CORE #106: مفتاحُ `Idempotency-Key` يُعادُ لمُنادِيه وحدَه (الهجرة 0025)، ثمّ إلى `7dcd07fe` في CLM-0758 بعدَ CORE #107: حالاتُ أطرافِ MARKET في `contracts/registry.json` صارتْ تطابقُ الشيفرةَ — `POST /v1/identities` و`GET /v1/notifications` مُختبَرانِ فقط، والجلساتُ و`POST /v1/access/check` والسمعةُ و`GET /v1/trust/overview` مؤجَّلةٌ — بلا تغييرٍ في أيِّ عقدٍ أو مخطّط، ثمّ إلى `709c6b00` في CLM-0761 بعدَ CORE #108: هويّةٌ مستقلّةٌ لكلِّ منتجٍ وطبقةُ ربطِ حساباتٍ إضافيّةٌ — ثلاثةُ مساراتٍ `/v1/account-links` والهجرة 0026، ولا عقدَ يستهلكُه MARKET تغيّر، ثمّ إلى `743920c2` في CLM-0762 بعدَ CORE #112 و#114: حالاتُ مراجعةِ تعارضِ ربطِ الحساباتِ (ADR 0031) — مساراتٌ وحدثُ `core.identity.account_link_review.opened` v1 والهجرتانِ 0027 و0028، كلُّها إضافيّة؛ لا عقدَ يستهلكُه MARKET تغيّر) وتتحقّقُ منها قبلَ البناء. لا فرعَ متحرّكًا: تغييرُ CORE يصلُ هنا بتعديلِ هذا السطرِ في PR مراجَعٍ فقط.
- خدمةُ `postgres:17` واحدةٌ على `127.0.0.1:5432`، وعليها ثلاثُ قواعدَ منفصلة: `core_e2e` (CORE) و`market_delivery_it` و`market_delivery_e2e` (MARKET). لا جدولَ مشترك.
- [`scripts/ci/core-e2e/up.sh`](../../scripts/ci/core-e2e/up.sh): يرحِّلُ قاعدةَ CORE بمرحِّلِ CORE (`scripts/db-migrate.mjs up`)، ويُنشئُ منظّمةً واعتماداتِ `wasla-market` و`wasla-move` (`service`) ومشغِّلًا (`platform_admin`) **بأوامرِ إقلاعِ CORE نفسِها** فلا رمزَ قبلَ تشغيلِه، ويُصدِرُ CA وشهادةَ `127.0.0.1`، ويشغّلُ `dist/server.js` و`dist/relay.js` بـ`NODE_ENV=production` (CORE يرفضُ الذاكرةَ المؤقّتةَ في الإنتاج)، ثمّ يرحِّلُ قاعدتَي MARKET بـ`db:migrate`. يرفضُ أيَّ مضيفِ قاعدةٍ غيرِ loopback.
- **CLM-0763 (2026-12-13) — قاعدةٌ رابعةٌ وبادئة:** `up.sh` يُنشئُ قاعدةً رابعةً `market_marketplace_it` (تُصدَّرُ `WASLA_CORE_E2E_MARKETPLACE_IT_DATABASE_URL`) لخطوةِ «customer reviews ⇄ real CORE over HTTP»، ويقبلُ `CORE_E2E_DB_PREFIX` اختياريًّا (`[a-z][a-z0-9_]*`، فارغٌ في CI فالأسماءُ كما هي) لتشغيلٍ محلّيٍّ على خادمٍ مشتركٍ بلا مساسٍ بقواعدِ غيرِه. والخطوةُ تشغّلُ `services/marketplace/src/__tests__/customer-reviews-core.e2e.test.ts`: مستمعُ Fastify حقيقيٌّ بتوقيعٍ وتأكيدِ مستخدمٍ في وضعِ الإنفاذ، ربطُ المتجرِ بهويّةِ CORE عبرَ `PUT core-owner` متحقَّقًا منه أمامَ CORE، المدّةُ تُقرأُ من النصِّ `"72"` (قرارُ المالك §4.2)، ومُرحِّلُ `review-relay` المشحونُ عمليّةً فرعيّة، ثمّ قراءةُ السمعةِ من CORE: تقديمٌ · تعديلٌ عندَ 71 ساعة · إعادةُ تسليمٍ بلا أثر · سحب · رفضٌ بعدَ 72 ساعة (`422` بلا إشارة) · المسارُ الإداريُّ (`403` بلا نطاقِ `moderate` و`200` به) · ونصُّ التقييمِ لا يصلُ CORE.
- **CLM-0811 (2026-12-19) — لا اعتمادَ في وسائطِ العمليّة:** `up.sh` كان يُشغِّلُ CORE بـ`env -C "$CORE_DIR" … DATABASE_URL="$CORE_DB" …` فيظهرُ الاعتمادُ (ورمزُ Telegram المحاكي) في `/proc/<pid>/cmdline` لعمليّةِ `env`؛ صارَ `run_core_api`/`run_core_relay`: `cd` ثمّ `export` ثمّ `exec node`، فالقيمُ في البيئةِ وحدَها والـpid المسجَّلُ هو pid الـnode. يحرسُه `scripts/checks/validate-no-secret-argv.sh` (حالاتٌ في `test-governance.sh`).
- يكتبُ المتغيّراتِ إلى `$GITHUB_ENV` بعدَ إخفاءِ كلِّ رمزٍ وسرٍّ (`::add-mask::`)، ومنها `WASLA_CORE_IT_REQUIRED=1` و`WASLA_CORE_E2E_REQUIRED=1`.
- **لا تخطٍّ صامت:** خارجَ هذه الوظيفةِ تُتخطّى الملفّاتُ حينَ تغيبُ متغيّراتُها (لا CORE في وظائفِ `db-integration`). وفي هذه الوظيفةِ تجعلُ الرايتانِ أيَّ متغيّرٍ ناقصٍ **فشلًا** يُسمّي المتغيّرَ الناقص؛ فـ`core-e2e` أخضرُ لا يكونُ تخطّيًا.
- سجلّاتُ CORE ومعالجِه تُطبَعُ وتُرفَعُ أثرًا (`core-e2e-logs`) دائمًا، نجحت الوظيفةُ أو فشلت.

### الحمايةُ ولقطةُ منعِ الدمجِ

الوظيفةُ تُنتِجُ سياقاً اسمُه `core-e2e`، وحارسُ الحوكمةِ الثامنُ يفرضُ **مساواةَ
سياقاتِ `docs/12-testing/MERGE_BLOCKING.json` بوظائفِ `.github/workflows/ci.yml`
بعدَ فردِ المصفوفاتِ**. فأُضيفَ السياقُ إلى اللقطةِ في هذا التغييرِ نفسِه، وإلّا
فكلُّ دفعٍ يُرفَضُ لأنّ وظيفةً تُنتِجُ سياقاً لا يعرفُه السجلُّ.
**وما لا يُدَّعى:** اللقطةُ **مؤرَّخةٌ لا حيّةٌ** — والحمايةُ الحيّةُ في هذا
المستودعِ تحملُ سياقاتِ بوابةِ التوثيقِ وحدَها؛ فإضافةُ `core-e2e` إليها خطوةٌ
لاحقةٌ بعدَ خضرةٍ مُقيسةٍ على `main`، وليست جزءاً من هذا التغيير.

## الوصفةُ المحلّيّة (بلا أيِّ سرٍّ في المستودع)

```bash
git clone https://github.com/waslah-app/core wasla-core && git -C wasla-core checkout be5c8e0ebf3872e51779cea7b45ac6e8194d7377
(cd wasla-core && npm ci && npm run build)
CORE_DIR=$PWD/wasla-core PG_ADMIN_URL=postgres://postgres@127.0.0.1:5432 bash scripts/ci/core-e2e/up.sh
set -a; . .core-e2e/env; set +a
(cd packages/core-client && npx vitest run src/__tests__/core.integration.test.ts)
DATABASE_URL=$WASLA_CORE_E2E_DELIVERY_IT_DATABASE_URL pnpm --filter @wasla/delivery-service exec \
  vitest run --config vitest.integration.config.ts src/__tests__/core-cross-system.integration.test.ts
DATABASE_URL=$WASLA_CORE_E2E_MARKETPLACE_IT_DATABASE_URL pnpm --filter @wasla/marketplace-service exec \
  vitest run --config vitest.integration.config.ts src/__tests__/customer-reviews-core.e2e.test.ts
```

`PG_ADMIN_URL` خادمُ PostgreSQL محلّيٌّ قابلٌ للمسح (يُسقِطُ السكربتُ القواعدَ الثلاثَ ويُعيدُ إنشاءَها). (منذ CLM-0763: الأربعَ — وعلى خادمٍ مشتركٍ اضبط `CORE_E2E_DB_PREFIX` فلا يُسقَطُ إلّا ما يحملُ بادئتَك.) يسجِّلُ الاختبارُ اشتراكاتِ CORE (`/v1/event-subscriptions`) بنفسِه عبرَ المشغِّل.

**المقيسُ محلّيًّا 2026-12-13 على CORE `0453cb3` ثمّ `effbaa5` (PostgreSQL 18، CLM-0763):** `core.integration.test.ts` 16/16 · `core-cross-system.integration.test.ts` 8/8 · `customer-reviews-core.e2e.test.ts` 2/2.

**المقيسُ محلّيًّا 2026-12-06 على CORE `be5c8e0`:** `core.integration.test.ts` 13/13 · `core-cross-system.integration.test.ts` 6/6. وحذفُ أيِّ متغيّرٍ مع `WASLA_CORE_*_REQUIRED=1` يُفشِلُ الملفَّ برسالةٍ تُسمّي الناقصَ (قيسَ للملفَّين).

## مصفوفةُ السيناريوهاتِ الـ22

| # | السيناريو | الحالة | الدليل |
| --- | --- | --- | --- |
| 1 | إنشاءُ مستخدمٍ والتعرّفُ عليه عبرَ CORE | ✓ CORE حقيقيّ | `packages/core-client/src/__tests__/core.integration.test.ts` S1 |
| 2 | تسجيلُ الدخولِ والتحقّقُ من الجلسة | ✓ CORE حقيقيّ | S2 |
| 3 | انتهاءُ الجلسةِ وإلغاؤها | ✓ CORE حقيقيّ | S3 · S3b |
| 4 | صلاحيّاتُ المستخدمِ العاديّ | ✓ CORE حقيقيّ | S4/S7 |
| 5 | صلاحيّاتُ التاجر | ✓ CORE حقيقيّ | S5/S6 |
| 6 | صلاحيّاتُ موظّفِ المتجر | ✓ CORE حقيقيّ | S5/S6 |
| 7 | رفضُ غيرِ المخوَّل | ✓ CORE حقيقيّ | S4/S7 · S7b |
| 8 | ربطُ المتجرِ بهويّةِ CORE | ✗ لم يُنفَّذ | ملفُّ المتجرِ ما زالَ يُفتاحُ بـ`WS-`؛ قرارُ الربطِ مفتوح (`CORE_INTEGRATION.md` §6) |
| 9 | المنتجُ والمخزون | ✓ داخلَ MARKET (ملكُه) | اختباراتُ `services/marketplace` و`services/delivery` القائمة |
| 10 | الطلبُ التجاريّ | ✓ | `core-cross-system.integration.test.ts` — تأكيدُ الطلبِ يكتبُ طلبَ تنفيذٍ في معاملتِه |
| 11 | طلبُ التنفيذِ الميدانيِّ عبرَ CORE إلى MOVE | ✓ عابرٌ للأنظمة | الاختبارُ الأوّل: CORE ينشئُ التنفيذَ ويُسلِّمُ `core.fulfillment.created` إلى MOVE |
| 12 | استقبالُ حالةِ التنفيذ | ✓ عابرٌ للأنظمة | الاختبارُ الأوّل (`dispatched` ← `completed`) والثاني (رفضُ MOVE ⇒ إكمالٌ فاشلٌ بلا تراجع) |
| 13 | إشعارٌ عبرَ CORE | ◐ عابرٌ للأنظمة حتى حدِّ المزوِّد | `core-cross-system.integration.test.ts` (CLM-0741): طلبُ MARKET ← صندوقُه الصادر ← `/v1/events` في CORE ← تحقّقُ العقد ← الأهليّة (هويّة، رابطٌ مُتحقَّق، تفضيل) ← قالبُ CORE ← صفُّ إشعارٍ واحد ← مُكيِّفُ Telegram الحقيقيُّ ← المحاكي: فشلٌ 502 ثمّ قبول (`attempts` = 2، `provider_message_id`) ← إعادةُ إرسالٍ بمعرّفِ حدثٍ جديدٍ لا تُنتجُ رسالةً ثانية · ومستلِمٌ بلا تفضيلٍ يُقبَلُ ولا يُراسَل. **ناقص:** ربطُ تأكيدِ الطلبِ بالطلب (قرارُ D-CUSTOMER-IDENTITY) والتسليمُ إلى Telegram حقيقيٍّ (رمزُ بوتٍ لدى المالك) — `CORE_INTEGRATION.md` §5-ب |
| 14 | الثقةُ عبرَ CORE | ◐ | S14: التقييمُ إشارةٌ إلى CORE ونصُّ المراجعةِ يبقى في MARKET؛ لا مُنتِجَ إنتاجيًّا لـ`market.review.rated` بعد |
| 15 | انقطاعُ CORE ثمّ عودتُه | ✓ عابرٌ للأنظمة | الاختبارُ السادس: الطلبُ ينتظرُ في outbox، يُعاد بتراجعٍ، ويكتملُ بعدَ العودة · S15 (فشلٌ مغلق 503) |
| 16 | إعادةُ تسليمِ الحدثِ نفسِه | ✓ | الاختبارُ الثالث (CORE ⇒ MARKET) · S10/S16 (MARKET ⇒ CORE: `first_delivery: false`) |
| 17 | فشلُ المستهلِكِ بعدَ الاستلام | ✓ | `core-bridge.integration.test.ts`: فشلُ الأثرِ يُرجِعُ صفَّ الصندوقِ فيُعيدُ CORE التسليم |
| 18 | سباقٌ على الهويّةِ نفسِها | ✓ CORE حقيقيّ | S18 · S18b (CLM-0783: ردودٌ خامٌ بلا إعادةِ محاولة، صفرُ 5xx) · وسباقُ مُرحِّلَينِ على صفٍّ واحدٍ في `core-bridge.integration.test.ts` |
| 19 | منعُ التكرارِ وتعارضُ المعرّفات | ◐ | S1 (لا حسابَ مكرَّر) · معرّفاتُ `WS-` لم تُمسَّ؛ دمجُ الحساباتِ القديمةِ قرارٌ مفتوحٌ لا يُنفَّذُ صامتًا |
| 20 | الخدماتُ المجمَّدةُ لا تكتب | ✓ | `packages/ownership` (18 حارسًا · رمزُ خروجٍ 78) · الاختبارُ الأوّل: عددُ `delivery_tasks` لا يتغيّر |
| 21 | لا اتصالَ مباشرًا بين MARKET وMOVE | ✓ عابرٌ للأنظمة | MOVE يستقبلُ أحداثًا بمُنتِجِ `wasla-core` موقَّعةً فقط · الاختبارُ الخامس: كلٌّ منهما يُرفَضُ إن ادّعى أحداثَ الآخر (403) |
| 22 | لا هويّةَ/صلاحيّاتِ/ثقةَ موازيةً نشطةً في MARKET | ◐ | خدماتُ CORE المنسوخةُ مجمَّدة (`identity`، `reputation`…)؛ لكنّ مكتباتِ `auth-sdk`/`authz-policy`/`service-auth` الداخليّةَ ما زالت تُستخدَمُ بين خدماتِ MARKET ولم تُستبدَل |

✓ مُثبَتٌ بتشغيل · ◐ جزئيّ · ✗ لم يُنفَّذ — لا يُعَدُّ مكتملًا ما لم يكن ✓.
