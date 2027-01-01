# LOCAL_HOSTING — حزمةُ Market على خادمٍ مملوك (CLM-0791 · M6-18B)

> **الحالة:** حزمةٌ مُختبَرةٌ آليّاً على مضيفِ تطويرٍ، ويُقاسُ رأسُ الطلبِ في `deploy-compose-smoke` (CI)؛ **ليست READY FOR LOCAL
> DEPLOYMENT** — لا تُقرأُ هذه الوثيقةُ ولا نجاحُ `deploy-compose-smoke` إعلاناً لجاهزيّةِ نشرٍ. ذاك يحتاجُ مواصفاتِ الخادمِ الفعليِّ وتشغيلاً مُثبَتاً عليه (توجيهُ المالكِ 2026-12-17).
> منصّةُ الاستضافةِ السابقةُ خارجَ الخطّة (ADR-073 (سجلٌّ محذوف، D-OWN-DEPLOY)).

## 1. ما يُشغَّلُ ولماذا هذا فقط

المصدرُ `packages/ownership/component-ownership.json`؛ المُجمَّدُ ملكُ Core/Move ولا يُشغَّلُ من Market.

| الحزمة | الحالة | في الحزمة المحلّيّة | السببُ المقيس |
|---|---|---|---|
| `@wasla/marketplace-service` | active | ✓ خدمةٌ + هجرة | يُقلِعُ في production؛ `/health` = `{"mode":"postgres","status":"ok"}` |
| `@wasla/search-service` | active | ✓ خدمةٌ + هجرة | يحتاجُ `pg_trgm` (امتدادٌ موثوقٌ يُنشِئُه `wasla_migrator` بـ`CREATE` على القاعدة) |
| `@wasla/delivery-service` | partially-frozen | ✓ خدمةٌ + هجرة | يرفضُ الإقلاعَ بلا `WASLA_CORE_ORGANIZATION_ID` (ADR-077) |
| `@wasla/partners-service` | active | هجرةٌ فقط | **لا `start` ولا `start:runtime` في بيانِه** — `resolve-package` يرفضُه (خروج 70). عيبٌ مفتوح |
| `@wasla/customers-service` | partially-frozen | ملفُّ `core-identity` فقط | يرفضُ الإقلاعَ في production بقصد: `IdentityVerificationUnavailableError` (ADR-076) حتّى يُوصَلَ تحقّقُ الهويّةِ من Core |
| 11 حزمةً مُجمَّدة | frozen | ✗ | هجرتُها من الصورةِ تخرجُ 78 بلا كتابة (`verify-image-migrations.sh`) |

## 2. الحدود الأمنيّة (يفرضُها `scripts/checks/validate-local-stack.sh`)

1. كلُّ صورةٍ خارجيّةٍ ببصمة: `postgres:17.12-alpine@sha256:af0fdbc8…8428` · `caddy:2.10.2-alpine@sha256:4c6e91c6…530d`.
   وصورةُ Market من `WASLA_MARKET_IMAGE` بلا افتراضٍ (Compose يرفضُ الإقلاعَ بدونِه).
2. منفذٌ منشورٌ واحدٌ: الحافّة (80/443). PostgreSQL والخدماتُ على شبكةٍ `internal: true`.
3. خدماتُ Market: `read_only` · `tmpfs /tmp` · `cap_drop: [ALL]` · `no-new-privileges` · مستخدمُ الصورةِ `node` غيرُ جذر.
4. قاعدةٌ واحدةٌ `wasla_market` وأربعةُ أدوارٍ (`postgres/10-roles.sh` ثمَّ [`infra/db/roles/least-privilege.sql`](../../infra/db/roles/least-privilege.sql) نفسُه الذي يقيسُه CI في #75):
   | الدور | يستعملُه | يملكُ |
   |---|---|---|
   | `wasla_admin` | التهيئةُ وحدَها | مشرف |
   | `wasla_migrator` | خدمةُ `migrate` (`MIGRATION_DATABASE_URL` من `migrate.env`) | المخطَّطَ `public` وكلَّ جدولٍ؛ `CREATE` على القاعدة (لـ`pg_trgm` ومخطَّطِ drizzle) |
   | `wasla_runtime` | الخدماتُ (`DATABASE_URL` من `market.env`) | `SELECT/INSERT/UPDATE/DELETE` وتسلسلاتٌ فقط عبرَ `ALTER DEFAULT PRIVILEGES` — لا DDL ولا `TRUNCATE` ولا ملكيّةَ ولا تعطيلَ triggers/RLS، NOINHERIT |
   | `wasla_backup` | خدمةُ `backup` | `pg_read_all_data` وحدَه — لا كتابة |
   كلُّها NOSUPERUSER · NOCREATEDB · NOCREATEROLE · NOREPLICATION · NOBYPASSRLS؛ و`initdb --data-checksums --auth-host=scram-sha-256`.
5. الأسرارُ — لا كلمةَ مرورٍ في وسيطِ عمليّةٍ ولا سجلٍّ ولا نسخة:
   - كلماتُ مرورِ PostgreSQL الأربعُ ملفّاتُ Compose secrets (مجموعة 70، 0640، المجلّدُ 0750)؛ `10-roles.sh` يقرؤها داخلَ psql
     بـ`\set … \`cat "$FILE"\``، والجلسةُ تُطفئُ `log_statement` و`log_min_error_statement` قبلَ `CREATE ROLE` (مقيسٌ: إعادةُ
     التشغيلِ على قاعدةٍ مهيّأةٍ تُسجِّلُ `role … already exists` بلا نصِّ العبارة).
   - `market.env` (خدماتُ التشغيل) و`migrate.env` (خدمةُ `migrate` وحدَها) بوضعِ 0600 وفي `.gitignore`؛ الحارسُ يرفضُ أن تقرأَ
     خدمةُ تشغيلٍ `migrate.env` أو أن تقرأَ `migrate` ملفَّ `market.env`.
   - `backup.sh` يكتبُ `PGPASSFILE` على tmpfs داخلَ الحاوية؛ `restore-drill.sh` بلا كلمةِ مرورٍ أصلاً (`--network none` و`trust`).
   - `validate-local-stack.sh` لا يقرأُ `market.env`/`migrate.env` الحقيقيَّين أبداً (ملفّانِ مؤقّتانِ بعلامتَين).
   - **ما يبقى مكشوفاً على المضيف (موثَّقٌ لا مُغلَق):** قيمُ `env_file` تظهرُ في `docker inspect` لكلِّ من في مجموعةِ `docker`
     (وهيَ تعادلُ الجذرَ أصلاً)؛ والدخولُ المحلّيُّ بالمقبسِ داخلَ حاويةِ postgres `trust` (لمن يملكُ `docker exec`). فعضويّةُ
     مجموعةِ `docker` على الخادمِ صلاحيّةُ جذرٍ وتُقيَّدُ كذلك.
6. الحافّة: HSTS · nosniff · no-referrer · إسقاطُ `Server` · سجلُّ JSON · `admin off`. `/health` وكلُّ `/*/health` `/*/ready` `/*/metrics` غيرُ مكشوفةٍ خارجيّاً.

## 3. النسخُ والاستعادة

- `docker compose --profile backup run --rm backup` ⇒ بدورِ `wasla_backup` (قراءةٌ فقط) لا المشرف: `pg_dump -Fc | gpg --encrypt
  --recipient-file secrets/backup_pubkey.asc` — النصُّ الواضحُ لا يُكتَبُ على قرص، و`pg_restore --list` يقرأُ فهرسَ التدفّقِ نفسِه قبلَ
  التشفير، والناتجُ `*.dump.gpg` + `.sha256`. على المضيفِ **المفتاحُ العامُّ وحدَه**؛ الخاصُّ يُحفَظُ خارجَه (قرارُ المالكِ أين).
  الصورةُ `postgres:17@sha256:97fb5337…f1a9` (Debian، PostgreSQL 17.12، فيها gnupg؛ البصمةُ نفسُها في `ci.yml`) بمستخدمٍ غيرِ الجذر
  (`WASLA_BACKUP_USER`، افتراضيّاً `70:70`؛ مجلّدُ النسخِ `install -d -m 0700 -o 70 -g 70 backups`) و`read_only` و`cap_drop: [ALL]`.
  `pg_dump` لا يحملُ كلماتِ مرورِ الأدوار (تلك في `pg_dumpall --roles-only` وحدَه، ولا يُستعمَل).
- `WASLA_BACKUP_SECRET_KEY=<المفتاحُ الخاصّ> restore-drill.sh <dump.gpg>` ⇒ تحقُّقُ sha256 أوّلاً ثمَّ فكٌّ واستعادةٌ في أنبوبٍ واحدٍ داخلَ حاويةِ
  الصورةِ نفسِها بـ`--network none`، وبصمةُ محتوى (`postgres/fingerprint.sql`: عددُ الصفوفِ وmd5 لكلِّ جدول) تُقارَنُ بـ`EXPECT_FP`.
  بلا مفتاحٍ أو بمفتاحٍ آخرَ تفشل. عبارةُ مرورِ المفتاحِ — إن وُجدت — ملفٌّ (`WASLA_BACKUP_PASSPHRASE_FILE`) لا وسيط.
- **هذا ليسَ برهانَ نسخٍ/تعافٍ كامل:** لا نقلَ خارجَ الموقعِ ولا WORM ولا احتفاظَ ولا PITR (WAL)، والمفتاحُ الخاصُّ ومكانُه قرارُ المالك.
- **مقيسٌ قبلَ التشفيرِ وفصلِ الأدوار (مضيفُ تطويرٍ، 2026-12-17، بياناتٌ اصطناعيّة 5,201 صفّاً في 47 جدولاً):** نسخةٌ 427 KB في ≈1.2 ث؛ استعادةٌ مطابقةٌ في 2.85–2.89 ث؛
  نسخةٌ مُعبَثٌ ببايتٍ واحدٍ رُفِضَت قبلَ الاستعادة؛ البصمةُ ثابتةٌ بعدَ `down`/`up`. **هذا ليسَ RTO إنتاجيّاً**: حجمُ البياناتِ والخادمُ غيرُ ممثَّلَين.
- **غيرُ مُنجَزٍ هنا (قرارُ المالك):** النقلُ خارجَ الموقعِ، المزوّدُ، الموقعُ الجغرافيّ، WORM، مدّةُ الاحتفاظِ، مكانُ المفتاحِ الخاصِّ وتدويرُه. والجدولةُ
  (مؤقّتُ systemd صار في `infra/compose/systemd/` منذ CLM-0911، ولا حذفَ آليًّا فيه: الاحتفاظُ قرارُ المالك.)

## 4. البرهانُ الآليّ

`scripts/local/stack-smoke.sh` (سيرُ العملِ `.github/workflows/deploy-smoke.yml`، وظيفةُ `deploy-compose-smoke`، على كلِّ طلبِ دمجٍ أيّاً كانت قاعدتُه، ويُشغِّلُ البرهانَ كاملًا إن مسَّ الطلبُ مساراتِه في `scripts/checks/deploy-smoke-scope.sh` ويختمُ ناجحًا بسببٍ مكتوبٍ إن لم يمسَّها — CLM-0924) يقيسُ الادّعاءاتِ ويُسقِطُ الوظيفةَ عندَ أيِّ مخالفةٍ. **ليسَ فحصاً مطلوباً للدمج** — إدراجُه قرارُ المالك — التفصيلُ في
[`docs/12-testing/2026-12-17-clm-0791-local-stack.md`](../12-testing/2026-12-17-clm-0791-local-stack.md).

### 4.1 فحصُ الصحّةِ بأهدافٍ ملتزَمة (CLM-0838 · CLM-0839 · #108)

أهدافُ الفحصِ لهذه الحزمةِ ملتزَمةٌ في [`infra/compose/health-targets.txt`](../../infra/compose/health-targets.txt): `marketplace` و`search` و`delivery` بعناوينِ الشبكةِ الداخليّة `http://<name>:8080`، ومشتقّةٌ من هذه الحزمةِ ومن مصدرِ كلِّ خدمة؛ و`scripts/ops/health/test_health_targets.py` في `verify` يُسقِطُ الدمجَ إن انحرفت. من داخلِ الشبكة:

    python3 scripts/ops/health/check-local-health.py --targets-file infra/compose/health-targets.txt

ومن المضيفِ (المنافذُ غيرُ منشورةٍ خارجَ الحافّةِ، §2) يُغيَّرُ العنوانُ وحدَه بـ`--base NAME=URL`. الخروجُ 3 يعني «حيٌّ ولا جاهزيّةَ مقيسة» (`marketplace` بلا مسار، و`search` مسارُه يطلبُ رمزَ خدمة) — **ليس نجاحًا**. التشغيلُ على الخدماتِ الحقيقيّةِ على PostgreSQL مقيسٌ في `db-integration-shared` (سليمة/متوقّفة/قاعدةٌ مفقودة) — الدليل [`docs/12-testing/2026-12-22-clm-0838-local-health-real-services.md`](../12-testing/2026-12-22-clm-0838-local-health-real-services.md). **NOT VERIFIED:** التشغيلُ داخلَ `docker compose up` أو على الخادمِ المستضاف.

## 4.2 أهدافٌ أخرى (CLM-0911 · ADR-083)

الحزمةُ نفسُها على خادمٍ منزليٍّ أو VPS: [`DEPLOY_HOME_SERVER.md`](../14-runbooks/DEPLOY_HOME_SERVER.md) و[`DEPLOY_VPS.md`](../14-runbooks/DEPLOY_VPS.md).
وعلى Kubernetes: [`infra/kubernetes/`](../../infra/kubernetes/README.md) و[`DEPLOY_KUBERNETES.md`](../14-runbooks/DEPLOY_KUBERNETES.md). والرجوع: [`DEPLOY_ROLLBACK.md`](../14-runbooks/DEPLOY_ROLLBACK.md).

## 5. فجواتٌ مفتوحة (لا تُغلَقُ بهذا الملفّ)

| # | الفجوة | المالك |
|---|---|---|
| G1 | partners بلا أمرِ تشغيل | Market |
| G2 | customers يحتاجُ تحقّقَ هويّةٍ من Core (ADR-076) | Core + Market |
| G3 | marketplace/delivery يحتاجانِ Core حيّاً (`WASLA_CORE_URL` https) — الاختبارُ يشيرُ إلى `core.invalid` | Core |
| G4 | التطبيقاتُ الثابتة (customer/driver mini-app · admin-portal) والبوتات والمراقبة (`services/observability`) غيرُ مُدرَجة | Market |
| G5 | مواصفاتُ الخادم · DNS · النسخُ خارجَ الموقع | المالك |
| G7 | **TLS:** `WASLA_SITE_ADDRESS=localhost` (والافتراضيّ) يجعلُ Caddy يُصدِرُ من CA داخليٍّ له؛ لا دليلَ هنا على شهادةٍ عامّةٍ حقيقيّةٍ ولا على تجديدِها، والاختبارُ يعملُ على `:80` بلا TLS. يُقاسُ على الخادمِ بنطاقِه الحقيقيّ | المالك |
| G8 | ~~`wasla_service_token_replay` بلا هجرة، فالنداءاتُ المُصادَقةُ تُجابُ 503 لدورِ التشغيل~~ **مُغلَقة (CLM-0911):** خطوةُ `migrate` تُنشئُ الجدولَ بدورِ `wasla_migrator` (`scripts/deploy/provision-replay-table.mjs`)، والرحلةُ الذهبيّةُ في `deploy-compose-smoke` و`deploy-k8s-smoke` تقيسُ نداءً مُصادَقًا 200 ثم إعادتَه 401 | — |
| G10 | ~~`pg` تبعيّةُ تطويرٍ ونظيرٌ اختياريٌّ في `@wasla/service-auth`، فالصورةُ (`pnpm install --prod`) بلا `pg` لها، وكلُّ نداءٍ مُصادَقٍ يُجابُ `503 SERVICE_AUTH_REPLAY_STORE_UNAVAILABLE`~~ **مُغلَقة (CLM-0911 · CLM-0914):** `pg` في `dependencies`، واختبارُ `runtime-dependencies.test.ts` يرفضُ أيَّ استيرادِ تشغيلٍ غيرِ مُعلَن. قِيسَ الخطأُ في `deploy-compose-smoke` (ERR_MODULE_NOT_FOUND). | — |
| G11 | ~~بصمةُ المصدرِ في `stack-smoke.sh` كانت تُؤخَذُ قبلَ الرحلةِ الذهبيّة، والرحلةُ تكتبُ آثارَ الرموزِ المقبولةِ في `wasla_service_token_replay`، فتُقارَنُ النسخةُ وdown/up بحالةٍ قديمة~~ **مُغلَقٌ (CLM-0911):** البصمةُ تُؤخَذُ بعدَ الرحلة | Market |
| G9 | `services/search` (`rebuildAll` → `clearAll`) يستعملُ `TRUNCATE`، فإعادةُ البناءِ الكاملةُ ستُرفَضُ لدورِ التشغيل | Market |
| G6 | الحزمةُ تعتمدُ على `db:migrate:runtime` من PR #75 — لا تُدمَجُ قبلَه | — |
