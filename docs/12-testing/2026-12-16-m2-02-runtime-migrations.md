# M2-02 — الهجرات من الصورة المنشورة: البوابات والأدلة (CLM-0779، متابعة مراجعة #71)

## البوابات المضافة أو المعدّلة
- **القاعدة 4 في البوابة 11** (`migrate_problems` في `scripts/checks/lib/runtime_artifacts.py`)، ضمن الفحص 19. ترفض:
  - حزمة لها `db:migrate` بلا `db:migrate:runtime`
  - `db:migrate:runtime` يحمّل `tsx`
  - أمرًا يخالف `node --conditions=wasla-runtime [--import @wasla/ownership/gate] dist/db/migrate-cli.js`، والبوابة حاضرة بالضبط حين تعتمد الحزمة على `@wasla/ownership`
  - حزمة مجمّدة في سجل الملكية لا تعتمد على `@wasla/ownership`
  - غياب `src/db/migrate-cli.ts` أو سكربت `build`
- **حالات الحوكمة** (`gov-cases-container-image.sh`): خمس طفرات جديدة، 11هـ إلى 11ط، وكل واحدة يجب أن تُسقط الفحص:
  - `tsx`
  - غياب السكربت
  - مجمّد بلا بوابة
  - مجمّد بلا اعتماد
  - بوابة على حزمة نشطة لا تعتمد عليها
- **`scripts/container/verify-image-migrations.sh`** (جديد، غير موصول بـCI بعد):
  - يشغّل الهجرة داخل الصورة لكل حزمة.
  - النشطة والمجمّدة جزئيًا تُشغَّل مرّتين.
  - المجمّدة يجب أن تخرج بالرمز 78 دون جدول جديد.
  - قاعدة لا تجيب، وغياب `DATABASE_URL`، يجب أن يعطيا فشلًا صريحًا؛ الرموز 124 إلى 127 مرفوضة لأنها تعني أن الهجرة لم تُجرَّب.
- **`verify-image-contract.sh`:** خطوة «الإقلاع» صارت تُسمّى «فحص ربط وحدات». هي تقبل أي خروج بلا خطأ حلّ، فليست إثبات إقلاع.
- **اختبار `services/partners/src/__tests__/schema-idempotency.integration.test.ts`:** كل `CREATE` محروس بـ`IF NOT EXISTS`، والتطبيق الثاني يحفظ الصفوف والفهارس.

## الأدلة المحلية (Node 26.15.0، pnpm 9.15.9، Docker، PostgreSQL 17.12 و18.7)

| الأمر | النتيجة |
|---|---|
| `MIGRATE_DATABASE_URL=… scripts/container/verify-image-migrations.sh wasla-market:mig` (PG 17.12) | خروج 0: 16 حزمة؛ 5 هاجرت مرّتين، و11 خرجت بـ78 دون جدول جديد، وقاعدة لا تجيب ⇒ 1، وبلا `DATABASE_URL` ⇒ 1 |
| السكربت نفسه (PG 18.7) | خروج 0 بالنتائج نفسها |
| إقلاع بعد الهجرة | `marketplace` `/health` ⇒ 200، و`search` `/search/health` ⇒ 200 |
| `services/partners`: `vitest run --config vitest.integration.config.ts` | 18/18 (4 ملفات) |
| `services/partners`: `vitest run` · `tsc --noEmit` | 68/68 · خروج 0 |
| الاختبار الجديد على `schema.sql` القديم | 2/2 فاشلًا (كما يُتوقع) |
| `bash scripts/checks/test-governance.sh` | 843 ✓ / 1 ✗ قبل إعادة توليد الأساس (`test_files_tracked` 603→604)، ثم `validate-baseline.sh` أخضر |
| `bash scripts/checks/verify-governance.sh` | خروج 0 |

## عيبان كشفهما القياس
1. فرض البوابة على كل حزمة أسقط النشطة بـ`ERR_MODULE_NOT_FOUND`، لأنها لا تعتمد على `@wasla/ownership`.
2. `partners` لم يكن قابلًا لإعادة التشغيل: `relation "idx_credentials_tenant" already exists`.

## غير مُثبت محليًا
- بُنيت الصورة من `Dockerfile` مع سطرين لشهادة وسيط TLS في بيئة البناء، فليست مطابقة حرفيًا لـ`Dockerfile` المستودع. الحكم على الصورة الحقيقية لـ`image-supply-chain` في CI.
- لم يُثبت ترتيب الهجرات بين الخدمات، ولا هجرة فوق بيانات حقيقية، ولا فصل دور الهجرة عن دور التشغيل.

## تحديث 2026-12-19 — مراجعة #75 (الرأس `7e4d4ba9`)

### ما تغيّر
- **الفحص بوابة CI:** وظيفة `image-supply-chain` فيها خدمة `postgres:17` مثبّتة بالبصمة، وخطوتان بعد عقد الصورة:
  - `verify-image-migrations.sh wasla:ci-pass1` على الصورة المبنية نفسها.
  - `verify-image-migrations-mutation.sh wasla:ci-pass1`: صورتان مشتقّتان (M1 `tsx` في `db:migrate:runtime` لـ`@wasla/marketplace-service`، وM2 ملف `tsx` تنفيذي في `/app/node_modules/.bin`) ويجب أن يفشل الفحص على كلٍّ منهما بسببه.
  - `container_image_gates.py` يضيف السكربتين إلى `REQUIRED_SCRIPTS`، وحالتا الطفرة 6ب2 في `gov-cases-container-image.sh` تُسقطان الفحص 19 إن حُذفت أيّ خطوة.
- **فصل الدورين:** `migrationConnectionString` (`packages/resilience/src/migration-connection.ts`) في 16 `migrate-cli.ts`؛ `MIGRATION_DATABASE_URL` في `env-registry.json` وجرد الأسرار.
- **تصميم الأدوار:** `infra/db/roles/least-privilege.sql`.
- **السكربت لا يمرّر كلمة مرور في وسائط عملية:** الوصلات في بيئة `docker` وتنتقل بـ`-e NAME` بلا قيمة؛ كلمتا مرور الدورين عشوائيّتان لكل تشغيل وتمرّان كمعامل ربط إلى الخادم.

### الأدلة المحلية (Node 26.15.0، PostgreSQL 18، بلا Docker)
| الأمر | النتيجة |
|---|---|
| `packages/resilience`: `vitest run` · `tsc --noEmit` | 100/100 · خروج 0 |
| `pnpm -r --filter ./services/** --filter ./packages/resilience typecheck` | خروج 0 |
| `purity.test.ts` في marketplace وsubscriptions وreputation | ناجحة |
| `pg-probe.mjs ensure-role` ×2 ثم `sql-file least-privilege.sql` ×2 (التكرار آمن) | خروج 0 |
| `migrate-cli.ts` من المصدر بـ`NODE_ENV=production` و`MIGRATION_DATABASE_URL`=wasla_migrator لـmarketplace وsearch وpartners (مرّتين) وdelivery وcustomers | خروج 0 |
| `PGX_URL=<wasla_runtime> pg-probe.mjs probe-runtime` | خروج 0: DML على 47 جدولًا، و13 عبارة مرفوضة بـ42501 |
| طفرة: `GRANT CREATE ON SCHEMA public` و`GRANT TRUNCATE` لـwasla_runtime ثم المسبار | خروج 1 (`holds TRUNCATE`)، ولا جدول `wasla_probe%` باقٍ |
| search: `DATABASE_URL` وحده تحت الإنتاج · `MIGRATION_DATABASE_URL`=`DATABASE_URL` | `MIGRATION_DATABASE_URL_REQUIRED` · `MIGRATION_ROLE_NOT_SEPARATE` |
| `validate-config-schema.sh` · `validate-secret-inventory.sh` · `validate-container-image.sh` · `validate-workflow-supply-chain.sh` | كلها ناجحة |

### غير مُثبت محليًا
- تشغيل السكربتين على الصورة نفسها (لا Docker في بيئة التنفيذ). الحكم لـ`image-supply-chain` في CI على رأس الطلب.
- إقلاع الخدمات بدور التشغيل: حارس الإعادة ينشئ جدوله عند الإقلاع، و`identity` تنشئ تسلسلًا، و`search` يستعمل `TRUNCATE` في إعادة البناء. هذه فجوات مسجّلة في `MIGRATION_OWNERS.md` وليست مُصلَحة هنا.
