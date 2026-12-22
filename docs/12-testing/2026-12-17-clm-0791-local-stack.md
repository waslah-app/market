# 2026-12-17 — CLM-0791 — برهانُ حزمةِ الاستضافةِ المحلّيّة (infra/local)

**القاعدة:** فرعُ PR #75 (`feat/m2-02-runtime-migrations` @ `2790d98c`) — يحتاجُ `db:migrate:runtime` منه.
**الأدوات:** Docker 29.1.3 · Compose v2.40.3 · `postgres:17.12-alpine@sha256:af0fdbc8…8428` · `caddy:2.10.2-alpine@sha256:4c6e91c6…530d`.

## ما يقيسُه `scripts/local/stack-smoke.sh` (26 ادّعاءً، 26/26 محلّياً)

| # | الادّعاء | المقيسُ محلّياً |
|---|---|---|
| 1 | الحزمةُ تُقلِعُ بالترتيب postgres → migrate → 3 خدمات (healthy) → edge | ✓ |
| 2 | `migrate` يخرجُ 0 للحزمِ الخمسِ بدورِ `wasla_app` | ✓ |
| 3 | `wasla_app` بلا SUPERUSER/CREATEDB/CREATEROLE/BYPASSRLS/REPLICATION | ✓ |
| 4 | كلُّ جداولِ `public` (47) يملكُها `wasla_app` | ✓ |
| 5 | PostgreSQL بلا منفذٍ منشور | ✓ |
| 6 | marketplace `/health` = `{"mode":"postgres","status":"ok"}` في NODE_ENV=production | ✓ |
| 7–12 | `/stores` `/products` `/categories` `/search` `/delivery` `/store-orders` ⇒ 401 (وصلَتِ الخدمةَ وهويّةُ الخدمةِ مفروضة) | ✓ |
| 13–14 | `/customers` `/partners` ⇒ 503 صريح | ✓ |
| 15–22 | `/identity` `/orders` (مُجمَّدة) و`/health` `/search/health` `/delivery/health` `/delivery/ready` `/partners/ready` `/metrics` ⇒ 404 عبرَ الحافّة (أُضيفت الخمسةُ الأخيرةُ في 2026-12-17 بعدَ مراجعةِ المسارات: كانت الحافّةُ تمرّرُ `/search*` `/delivery*` `/partners*` كاملةً) | ✓ |
| 23 | بصمةُ المصدرِ بعدَ البذرِ الاصطناعيّ: 5,201 صفّاً · 47 جدولاً | ✓ |
| 24 | نسخةٌ (427,037 بايت) → استعادةٌ `--network none` ⇒ بصمةٌ مطابقة · 2.85 ث | ✓ |
| 25 | نسخةٌ مُعبَثٌ ببايتٍ ⇒ `sha256sum -c` يفشلُ قبلَ الاستعادة | ✓ |
| 26 | البصمةُ نفسُها بعدَ `down` ثمَّ `up` | ✓ |
| — | خروجُ السكربت 0 (`rc=0`) | ✓ |

و`scripts/checks/validate-local-stack.sh`: اختبارٌ ذاتيٌّ 9/9 طفرات (صورةٌ بلا بصمة · postgres منشور · بلا read_only ·
خدمةٌ مُجمَّدة · توجيهٌ خاطئ · بادئةٌ بلا handle · شبكةٌ غيرُ internal · market.env غيرُ مُتجاهَل) ثمَّ «سليم» على الحزمةِ الفعليّة.
و`validate-workflow-supply-chain.sh`: 22 سيرَ عملٍ مُعلَناً.

## ما كشفَه التشغيلُ لا الكتابة

1. كلمةُ مرورِ السرِّ بوضعِ 0600 لا يقرؤها `postgres` (uid 70) فيموتُ سكربتُ التهيئةِ صامتاً ويُعيدُ `restart` الإقلاعَ بلا دور ⇒ المجموعة 70 و0640، وموثَّقٌ في README.
2. `search` يطلبُ `CREATE EXTENSION pg_trgm` ⇒ يُنشِئُه المشرفُ عند التهيئة بدلاً من منحِ التطبيقِ `CREATE` على القاعدة.
3. `partners` لا أمرَ تشغيلٍ له (exit 70) و`customers` يرفضُ production بقصدٍ (ADR-076) و`delivery` يتطلّبُ Core (ADR-077) و`WASLA_CORE_URL` يجبُ أن يكونَ https.

## غيرُ المقيس / حدودُ البيئة

- **بيئةُ القياسِ المحلّيّةِ بلا iptables:** DNS المدمجُ في Docker لا يعملُ فيها، فشُغِّلَ السكربتُ بملفِّ تجاوزٍ **خارجَ المستودع**
  (`COMPOSE_OVERRIDE`: عناوينُ ثابتةٌ و`extra_hosts`) و`EDGE_URL` على عنوانِ الحافّة؛ وبُنيَتِ الصورةُ بنسخةٍ من `Dockerfile` تضيفُ
  شهادةَ وسيطِ TLS للبيئة. **الحكمُ على الملفّاتِ كما هي لـ`local-stack.yml` في CI** (Docker كاملُ الشبكة، `build-image.sh` بلا تعديل).
- لا خادمَ حقيقيّ ولا Core حيّ ولا TLS حقيقيّ ولا نقلَ خارجَ الموقع ⇒ لا READY FOR LOCAL DEPLOYMENT.

## تحديث 2026-12-19 — مراجعةُ @xuuux-voox على `be8873aa`

**القاعدة:** `feat/m2-02-runtime-migrations` @ `e100a858` (PR #75 بعدَ معالجةِ مراجعتِه، وفيه main `221d658f`).

| ملاحظةُ المراجعة | التغيير | المقيسُ محلّياً (PostgreSQL 18 · gpg 2.4.8 · Compose v2.40.3 للإعدادِ وحدَه، بلا Docker) |
|---|---|---|
| HIGH 1 — دورُ التشغيلِ ينفّذُ DDL ويملكُ الجداول | `10-roles.sh` + `least-privilege.sql`: `wasla_migrator` يملكُ ويُهاجِرُ (`migrate.env`)، `wasla_runtime` DML فقط، `wasla_backup` قراءةٌ فقط؛ وstack-smoke يقيسُ الرفضَ والملكيّة | الأدوارُ الثلاثةُ تدخلُ بـSCRAM؛ هجرةُ marketplace وsearch بالمهاجِرِ في `NODE_ENV=production` ⇒ 20 جدولاً كلُّها لـ`wasla_migrator`؛ `wasla_runtime`: `CREATE TABLE` ⇒ permission denied · `TRUNCATE` ⇒ permission denied · `DISABLE TRIGGER`/`DROP`/`DISABLE RLS` ⇒ must be owner · `session_replication_role` ⇒ permission denied · `SELECT` ✓؛ `wasla_backup`: `INSERT` ⇒ permission denied · `SELECT` ✓ |
| — كلمةُ المرورِ في وسائطِ psql (`-v app_pw=…`) | `\set … \`cat "$FILE"\`` داخلَ psql، و`log_statement`/`log_min_error_statement` مُطفأةٌ قبلَ `CREATE ROLE` | إعادةُ التشغيلِ على قاعدةٍ مهيّأة ⇒ السجلُّ `ERROR: role "wasla_migrator" already exists` **بلا سطرِ STATEMENT**؛ `grep` لكلٍّ من كلماتِ المرورِ الثلاثِ في سجلِّ الخادم = 0 |
| HIGH 2 — النسخةُ واضحةٌ وعلى المضيفِ وبالمشرف | `backup.sh` بدورِ `wasla_backup` و`pg_dump \| gpg --encrypt --recipient-file`؛ `restore-drill.sh` يطلبُ المفتاحَ الخاصّ | `backup.sh` ⇒ `*.dump.gpg` 76,372 بايتاً · 20 `TABLE DATA` · أوّلُ البايتاتِ `84 5e` (OpenPGP) لا `PGDMP`؛ الفكُّ بالمفتاحِ الصحيح ثمَّ `pg_restore` في قاعدةٍ جديدة ⇒ بصمةُ المحتوى مطابقة؛ بمفتاحٍ آخر ⇒ `decryption failed: No secret key` (خروج 2) |
| MEDIUM 3 — `local-stack` لم يعمل | حُذِفَ مُرشِّحُ `branches: [main]`؛ ومساراتُ `infra/db/roles/**` و`packages/resilience/**` | **NOT VERIFIED محلّياً** — الحكمُ لتشغيلِ `local-stack` على رأسِ الطلب |
| LOW 4 — TLS | G7 في `LOCAL_HOSTING.md` وD3/«Not decided» في ADR-079 | — |

`validate-local-stack.sh` (بـCompose v2.40.3 لـ`config` وحدَه): اختبارٌ ذاتيٌّ 18/18 (9 طفراتٍ جديدة: migrate.env غيرُ مُتجاهَل · خدمةُ تشغيلٍ تقرأُ migrate.env · migrate تقرأُ market.env · postgres بلا least-privilege.sql · backup بالمشرف · backup بسرِّ المشرف · backup بلا مفتاحٍ عامّ · backup بالجذر · backup بلا read_only) ثمَّ «سليم» على الحزمةِ الفعليّة، وطفرتانِ على `compose.yaml` نفسِه (migrate تقرأُ market.env · `PGUSER: wasla_admin`) تُسقِطانِه.

**غيرُ مقيسٍ محلّياً:** الحزمةُ كاملةً في حاويات (لا Docker في بيئةِ هذا التحديث) — `stack-smoke.sh` بادّعاءاتِه الجديدةِ يُحكَمُ عليه في `local-stack`.
**الفجوتانِ G8/G9** (حارسُ إعادةِ الرموزِ ينفّذُ DDL عندَ أوّلِ نداءٍ مُصادَق، و`TRUNCATE` في إعادةِ بناءِ البحث) مقيستانِ ومسجّلتانِ لا مُغلَقتان.

### إصلاحُ CI على `ac27c917`

- `local-stack` ([run 50465922325](https://github.com/waslah-app/market/actions/runs/50465922325/job/155715938856)): كلُّ ادّعاءاتِ الأدوارِ والرفضِ والحافّةِ نجحت، ثمَّ خرجت خدمةُ `backup` بـ141. السبب: `pg_restore --list` يكتفي بالفهرسِ ويخرج، فيموتُ `tee` بـSIGPIPE. على PostgreSQL 18 محلّيٍّ بجدولٍ من 300,000 صفّ: الصيغةُ القديمةُ خرجت 141 وكتبت 24,734 بايتاً فقط؛ وبعدَ تصريفِ الباقي (`cat > /dev/null`) خرجت 0 وكتبت 6,612,788 بايتاً تُفَكُّ وتُسرَدُ بـ`pg_restore --list`.
- `verify` و`governance-guard` ([run 50465922199](https://github.com/waslah-app/market/actions/runs/50465922199)): حارسُ الأنابيبِ (RISK-0037) على `ls | grep -qv` في `stack-smoke.sh` ⇒ التقاطٌ ثمَّ `[[ -n ]]`؛ `validate-guard-pipelines.sh` سليم.
- `local-stack` على `bdf3ad09` ([run 50467519642](https://github.com/waslah-app/market/actions/runs/50467519642/job/155720901467)): النسخُ نجحَ (444,852 بايتاً · 47 `TABLE DATA`) والمفتاحُ الآخرُ وغيابُ المفتاحِ والنسخةُ المُعبَثُ بها رُفِضَت، لكنَّ الاستعادةَ بالمفتاحِ الصحيحِ أعطت بصمةً أخرى بالعددِ نفسِه (`5201|47`). السبب: ترتيبُ `x::text` بلغةِ القاعدةِ يختلفُ بينَ alpine (musl) وDebian (glibc). `fingerprint.sql` يرتّبُ الآنَ بـ`COLLATE "C"`؛ محلّيّاً (PostgreSQL 18) خمسةُ صفوفٍ واحدةٌ في قاعدتَي `en-US` (ICU) و`C`: القديمةُ `56edfbf6…` مقابلَ `b157c55f…`، والجديدةُ `b157c55f…` في الاثنتين.

