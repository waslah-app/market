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

## تحديث 2026-12-20 — فجوة صلاحيات Runtime (مراجعة #75 على الرأس `6b1903e0`)

### العيب كما وُصف في المراجعة
`least-privilege.sql` كان يمنح ولا يسحب: لا `REVOKE` فيه إلا من `PUBLIC`، فدورُ تشغيلٍ موجودٌ
مسبقاً ومُلوَّثٌ يبقى محتفظاً بصلاحياته المباشرة على مستوى database وschema والجداول
والتسلسلات، وبملكيّاته، وبعضويّاته. و`NOINHERIT` لا يزيل العضويّة ولا يمنع `SET ROLE`، فافتراضُ
أنّه يحصر الصلاحيات غير صحيح.

### ما تغيّر
- **`infra/db/roles/least-privilege.sql`** أُعيد بناؤه ليعمل على دورٍ موجودٍ مسبقاً: `REASSIGN OWNED`
  إلى `wasla_migrator`، ثم سحب كل عضويّة من `pg_auth_members`، ثم سحب قبل المنح على مستوى
  database وschema والجداول والتسلسلات والأعمدة (ACL العموديّة لا يزيلها `REVOKE` على الجدول)
  وdefault privileges. وينتهي بكتلة تحقّقٍ تُطلق استثناءً وتُجهض الإعداد إذا بقي أي مسار منحٍ
  خارج الملفّ — سمةُ دورٍ أو عضويّة أو ملكيّة أو مدخل ACL خارج القائمة المسموحة. الحدّ المُعلَن:
  صلاحيات `EXECUTE` على الدوالّ لا تُدقَّق.
- **`scripts/container/pg-probe.mjs`** يقيس الآن: سمات الدور؛ `CONNECT` مطلوب و`CREATE`/`TEMP`
  ممنوعان على القاعدة؛ العضويّات المباشرة من `pg_auth_members` والوصول عبرها بـ
  `pg_has_role(..., 'MEMBER')`؛ `CREATE` على المخطّطات ممنوع و`USAGE` على `public` مطلوب؛
  التسلسلات من `pg_sequences` (الملكيّة، و`USAGE`/`SELECT` مطلوبان)؛ الجداول (DML مطلوب،
  و`TRUNCATE`/`TRIGGER`/`REFERENCES` والملكيّة ممنوعة)؛ `REFERENCES` على مستوى العمود عبر
  `aclexplode(attacl)`؛ وضبطٌ إيجابيّ يثبت أن DML المطلوب يعمل فعلاً. وأُضيف وضعا
  `ensure-database` و`drop-database` لقاعدة اختبارٍ مؤقّتة.
- **`scripts/container/fixtures/dirty-runtime-role.sql`** (جديد) يلوّث دور التشغيل بثمانِ فئات:
  `CREATE`/`TEMP` على القاعدة، و`CREATE` على `public`، و`TRUNCATE`/`TRIGGER`/`REFERENCES` على
  جدول، و`REFERENCES` على عمود، وملكيّة جدول وتسلسل ومخطّط، وعضويّة في دورٍ أعلى، ومنح
  `TRUNCATE` عبر default privilege. و**`cleanup-dirty-runtime-role.sql`** يزيل أثره.
- **`scripts/container/verify-runtime-role-hardening.sh`** (جديد) يطبّق التلوّث، ويطلب من المسبار
  كشفه وتسميته (`[role-hardening:dirty-not-detected]`)، ثم يطبّق الإعداد، ويطلب مسباراً نظيفاً
  (`[role-hardening:not-clean-after-setup]`)، ثم ينظّف ويسقط قاعدة الاختبار.
- **`verify-image-migrations.sh`** يشغّل هذا الفحص قبل الهجرات (المقطع «1ب»)، فإعدادٌ يعيد المنح
  فقط يسقط قبل أن تُهاجَر أي قاعدة.
- **`verify-image-migrations-mutation.sh`**: أُضيفت M3 (إعداد بالمنح وحده ⇒
  `[role-hardening:not-clean-after-setup]`)، وM4 (إزالة التلوّث من الحالة الابتدائيّة ⇒
  `[role-hardening:dirty-not-detected]`)، وM5 (مسبار مُضعَّف بحذف تقارير العضويّة والملكيّة ⇒
  `[role-hardening:dirty-not-detected]`).

### الأدلة المحلية (PostgreSQL 19.0 حقيقي، بلا Docker)
| الأمر | النتيجة |
|---|---|
| المسبار على الدور الملوّث قبل الإعداد | خروج 1 بـ~28 مخالفة، تشمل العضويّة والملكيّة و`TRUNCATE`/`TRIGGER`/`REFERENCES` و`REFERENCES` على العمود و`CREATE` على المخطّط |
| `least-privilege.sql` ثم المسبار | خروج 0: 18 عبارة مرفوضة بـ42501، وDML على جدولين، و`USAGE`/`SELECT` على تسلسلين |
| تطبيق `least-privilege.sql` مرّتين | خروج 0 — التكرار آمن |
| إضافة `ALTER DEFAULT PRIVILEGES … GRANT TRUNCATE … TO wasla_runtime` ثم الإعداد | فشل مغلق: `least-privilege: wasla_runtime is not clean after setup: default privilege TRUNCATE on object type r survived` |
| `verify-runtime-role-hardening.sh` كاملاً (المسار الحقيقي) | خروج 0: كُشف الدور الملوّث، ثم نُظِّف، ثم مرّ المسبار |
| M3 (سكربت منحٍ وحده بدل الإعداد) | فشل بـ`[role-hardening:not-clean-after-setup]` كما يُشترط |
| M4 (حالة ابتدائيّة بلا تلوّث) | فشل بـ`[role-hardening:dirty-not-detected]` كما يُشترط |
| M5 (مسبار بلا تقارير العضويّة والملكيّة) | فشل بـ`[role-hardening:dirty-not-detected]` كما يُشترط |

### غير مُثبت محليًا
- لا Docker في بيئة التنفيذ، فلم تُشغَّل السكربتات على الصورة المبنيّة نفسها، ولا M3 عبر
  `verify-image-migrations.sh` كاملاً؛ M3 قيست بأثرها الداخلي على نفس سكربت التحصين. الحكم
  النهائي لـ`image-supply-chain` في CI على الرأس الجديد.
- الطفرات M1/M2 لم تُعَد قياسها محليًا هنا؛ تبقى كما هي في CI.
- لم تُطبَّق صلاحيات الأدوار على أي قاعدة حقيقيّة، ولا على الإنتاج — ذلك قرار مالكٍ وتغييرٌ منفصل.

## تحديث 2026-12-20 (ثانٍ) — مسار `PUBLIC` وتكرار الإعداد (مراجعة #75 على `8578e264`)

### العيب كما وُصف في المراجعة
`REVOKE` على الجداول والتسلسلات كان يستهدف `wasla_runtime` وحدها، ولا يسحب من `PUBLIC`. وكل دور عضو في `PUBLIC`، فمنح `TRUNCATE` أو `TRIGGER` أو `REFERENCES` لـ`PUBLIC` يبقى صلاحيةً فعليةً لدور التشغيل بعد الإعداد. وكتلة التحقق كانت تقرأ `relacl` حيث `p.grantee = rt` فقط، فلا ترى هذا المسار؛ وفحص default privileges كذلك.

### ما تغيّر
- **`infra/db/roles/least-privilege.sql`:** سحب `ALL` من `PUBLIC` على جداول `public` وتسلسلاتها، وعلى الجداول والتسلسلات في المخطّطات الأخرى، وعلى منح الأعمدة (grantee 0)، وعلى default privileges للجداول والتسلسلات والدوالّ والأنواع. وكتلة التحقق تقيس الصلاحية الفعلية بـ`has_table_privilege` و`has_column_privilege`، فتمسك مسار `PUBLIC` وغيرَه من المسارات غير المباشرة، وتُسقط أي default privilege لـ`PUBLIC` باقٍ. وأُضيف في الرأس توضيح أن الذرّية للطالب: إرسال الملف كعبارة واحدة يجعله في معاملة واحدة، وتقسيمه سطراً سطراً لا يضمن ذلك.
- **`scripts/container/pg-probe.mjs`:** كل جدول يُقاس بـ`has_table_privilege`، والرسالة تسمّي المصدر غير المباشر عند غياب منحٍ مباشر للدور («held through PUBLIC or another indirect grant»). وفحص `REFERENCES` على الأعمدة صار بـ`has_column_privilege` بدل قراءة `attacl` لمنح الدور وحده. وأُضيف فحص ملكية المخطّطات والدوالّ ليطابق تعليق المسبار ما يقيسه.
- **`scripts/container/fixtures/dirty-runtime-role.sql`:** الحالة السلبيّة تحقن الآن `TRUNCATE/TRIGGER/REFERENCES` و`REFERENCES (note)` لـ`PUBLIC` على الجدول، ومنح `TRUNCATE` افتراضي لـ`PUBLIC` — الفئة التاسعة.
- **`scripts/container/verify-runtime-role-hardening.sh`:** يشترط أن يسمّي المسبار مسار `PUBLIC` قبل الإعداد، ويطبّق `least-privilege.sql` مرّتين (تكرار آمن مقيس، وبعد فشل الإعداد لا يُعاد تطبيقه).
- **`scripts/container/verify-image-migrations-mutation.sh`:** طفرة M6 تستبدل `FROM PUBLIC;` بـ`FROM wasla_runtime;` فيبقى الملف صحيح الصياغة ويختفي تنظيف `PUBLIC`؛ والعلامة المقيسة نصّ التأكيد نفسه «survived for PUBLIC».

### الأدلة المحلية (PostgreSQL 19.0 حقيقي، بلا Docker)
| الأمر | النتيجة |
|---|---|
| المسبار على الدور الملوّث (بالفئة التاسعة) | خروج 1، ويسمّي المسار: «TRUNCATE/TRIGGER/REFERENCES held through PUBLIC or another indirect grant, not a direct grant to the role» |
| `least-privilege.sql` ثم المسبار | خروج 0: نُظِّف منح `PUBLIC` على الجدول والعمود والافتراضي |
| تطبيق الإعداد مرّتين في البوّابة | المرّتان ناجحتان، والمسبار بعدَهما نظيف |
| منح `TRUNCATE` افتراضي لـ`PUBLIC` من دورٍ آخر (`postgres`) ثم إعادة الإعداد | فشل مغلق: `least-privilege: wasla_runtime is not clean after setup: default privilege TRUNCATE on object type r survived for PUBLIC` |
| M6 (إعداد يتوقّف عن السحب من `PUBLIC`) | فشل بنصّ «survived for PUBLIC» كما يُشترط |
| M3/M4/M5 بعد التغيير | ما زالت تُسقط بوّاباتها (M3 عبر أثرها الداخلي محلياً) |

### غير مُثبت محليًا
- M3 وM6 عبر `verify-image-migrations.sh` كاملاً محلّياً لا Docker؛ قيستا بأثرهما الداخلي على سكربت التحصين، والحكم لـ`image-supply-chain` في CI على الرأس الجديد.
- ملكية الدوالّ في المسبار تُقاس على قاعدة CI التي تُنشئ دوالّ قليلة؛ لا أدّعي تغطيةً لكل حالة دالٍّ مملوكة.
- لم تُطبَّق صلاحيات الأدوار على أي قاعدة حقيقيّة أو إنتاجيّة.

## تحديث 2026-12-20 (ثالث) — تغطية `PUBLIC` على التسلسلات (مراجعة #75 على `4a9aec78`)

### الفجوة كما وُصفت
لم تكن هناك تغطية سلبيّة لمسار `PUBLIC` على تسلسل قائم، ولا لـdefault privilege لـ`PUBLIC` على التسلسلات؛ والمسبار كان يقيس `USAGE`/`SELECT` على التسلسلات فقط، وطفرة M6 تثبت مسار `PUBLIC` العام عبر حالة الجدول ولا تعزل التسلسلات. والمراجعة لم تدّعِ صلاحية زائدة — أوامر السحب من التسلسلات موجودة — بل نقص تغطية ودليل.

### ما تغيّر
- **`infra/db/roles/least-privilege.sql`:** كتلة التحقّق تفحص `relacl` للتسلسلات وترفض أي مُدخل لـ`PUBLIC` (`grantee = 0`) برسالة «sequence … still grants … to PUBLIC». السبب مكتوب في الملف: كل صلاحيات التسلسل (`USAGE`/`SELECT`/`UPDATE`) مباحة للدور، فالقياس الفعلي لا يفصل منح `PUBLIC` عن المنح المقصود، والفهرس يفصل.
- **`scripts/container/pg-probe.mjs`:** المسبار يبلّغ عن أي منح `PUBLIC` على تسلسل («grants … to PUBLIC (every role is a member of PUBLIC)»)، فيُكشف التلوّث قبل الإعداد ويُقاس زواله بعده. وحدود القياس معلنة: `USAGE`/`SELECT` مطلوبان، ولا يُطلب رفض `UPDATE` لأن الملف يمنحه صراحةً (قرار تصميم منفصل).
- **`scripts/container/fixtures/dirty-runtime-role.sql`:** الفئة التاسعة تحقن `GRANT ALL ON SEQUENCE public.role_probe_seq TO PUBLIC` و`GRANT UPDATE ON SEQUENCES TO PUBLIC` كـdefault privilege، إضافةً إلى منح الجدول والعمود والافتراضي القائمة.
- **`scripts/container/verify-runtime-role-hardening.sh`:** يشترط الآن العلامة «to PUBLIC» في تقرير المسبار قبل الإعداد، أي أن مسار التسلسل مقيس لا مفترض.
- **`scripts/container/verify-image-migrations-mutation.sh`:** طفرة M7 معزولة: تُستبدل عبارة `REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;` وحدها، فيبقى منح `PUBLIC` على التسلسل قائمًا بينما كل مسار آخر نظيف، ويجب أن تفشل البوّابة بنصّ «still grants».

### الأدلة المحلية (PostgreSQL 19.0)
| الأمر | النتيجة |
|---|---|
| المسبار على الحالة الملوّثة (بالفئة التاسعة الموسّعة) | خروج 1 بـ29 مخالفة، منها منح `PUBLIC` على التسلسل بصيغة «grants … to PUBLIC» |
| `least-privilege.sql` ثم المسبار | خروج 0؛ ومُدخلات `PUBLIC` على التسلسل والجدول والعمود والافتراضي زالت |
| تطبيق الإعداد مرّتين | ناجح، والمسبار نظيف بعدهما |
| M7 (السحب من `PUBLIC` على التسلسلات فقط) | فشل مغلق: «sequence public.role_probe_seq still grants SELECT to PUBLIC; … UPDATE …; … USAGE …» |

### غير مُثبت
- M7 لم تُشغَّل عبر `verify-image-migrations.sh` كاملًا محلّيًا (لا Docker)، بل بأثرها الداخلي على سكربت التحصين؛ الحكم لـ`image-supply-chain` في CI.
- لا يُقاس على التسلسلات سوى ما وُصف: `USAGE`/`SELECT` مطلوبان، ومنح `PUBLIC` مرفوض؛ ورفض `UPDATE` ليس مطلوبًا لأن الملف يمنحه.

## تحديث 2026-12-20 (رابع) — default privileges على التسلسلات وكائنات ما بعد الإعداد (مراجعة #75 على `8d845aa1`)

### الفجوتان كما وُصفتا
لا طفرة معزولة تحذف `ALTER DEFAULT PRIVILEGES … REVOKE ALL ON SEQUENCES FROM PUBLIC`؛ ووجود منح افتراضي في الحالة الملوّثة لا يعزل ذلك المسار. ولا يوجد إنشاء تسلسل جديد بعد الإعداد وقياس صلاحيات Runtime عليه — الحالة تنشئ `role_probe_seq` قبل الإعداد فقط.

### ما تغيّر
- **`scripts/container/fixtures/future-objects.sql`** (جديد): بعد نجاح الإعداد (وتكراره) يُنشَأ جدول وتسلسل بدور الهجرة عبر `SET ROLE wasla_migrator` — لا بكلمة مرور المهاجر، فالسكربت لا يحملها — ثم يُقاس عليهما دور التشغيل في المقطع نفسه كأي كائن مُهاجَر. فمنح افتراضي فاسد يظهر صلاحية فعلية على كائن جديد، لا صفًّا في فهرس.
- **`scripts/container/verify-runtime-role-hardening.sh`**: خطوة 3ب تطبّق `future-objects.sql` وتُسقط البوّابة بـ`[role-hardening:no-future-objects]` إن فشل إنشاؤه؛ والقياس بعدها هو المسبار النظيف نفسه، فلا مسار قياس منفصل يمكن أن ينجح بلا فحص.
- **`scripts/container/verify-image-migrations-mutation.sh`**: طفرة M8 تحذف عبارة `ALTER DEFAULT PRIVILEGES … REVOKE ALL ON SEQUENCES FROM PUBLIC` كاملةً (سطرين، لأن حذف السطر الثاني وحده يترك `ALTER` بلا ذيل فيسقط الملف بخطأ صياغة لا بتأكيد)، ويجب أن تفشل بنصّ `default privilege UPDATE on object type S survived for PUBLIC`.

### الأدلة المحلية (PostgreSQL 19.0)
| الأمر | النتيجة |
|---|---|
| البوّابة كاملةً على الحالة الملوّثة | خروج 0: كشف (29 مخالفة) ثم تنظيف ثم تكرار آمن ثم إنشاء كائنات ما بعد الإعداد ثم مسبار نظيف |
| M8 (حذف السحب الافتراضي من `PUBLIC` على التسلسلات) | فشل مغلق: `default privilege UPDATE on object type S survived for PUBLIC` |
| حذف منح التسلسلات الافتراضي لدور التشغيل (قياس مضادّ للتأكد أن الخطوة غير فارغة) | فشل: `sequence public.role_probe_future_seq: runtime role lacks USAGE/SELECT (u=false s=false)` — أي أن الكائن الجديد مقيس فعلًا |

### غير مُثبت
- M8 لم تُشغَّل عبر `verify-image-migrations.sh` كاملًا محلّيًا (لا Docker)، بل بأثرها الداخلي على سكربت التحصين؛ الحكم لـ`image-supply-chain` في CI.
- القياس على الكائنات الجديدة يغطّي جدولًا وتسلسلًا فقط؛ لا يدّعي تغطية كل نوع كائن تدعمه default privileges (الدوالّ والأنواع تُقاس كصفوف فهرس في التأكيد فقط).

## تحديث 2026-12-20 (خامس) — `USAGE` خارج `public`: مباشر وموروث عبر `PUBLIC`

### الفجوة
الإعداد كان يسحب `USAGE` المباشر من المخطّطات غير `public`، لكنه لم يسحب `USAGE` الممنوح لـ`PUBLIC` على تلك المخطّطات. وكتلة التأكيد والمسبار كانا يقيسان `CREATE` خارج `public` فقط، فلا يكشفان صلاحية `USAGE` موروثة أو مباشرة باقية. `USAGE` وحده ليس DDL، لكنه خارج نموذج الصلاحيات المعلن، ويُبقي مسار وصول إلى أي كائن يُمنح هناك لاحقًا.

### ما تغيّر
- **`infra/db/roles/least-privilege.sql`:** المقطع 4 يسحب `ALL` على كل مخطّط غير `public` من `wasla_runtime` ومن `PUBLIC`. وكتلة التأكيد تقيس `has_schema_privilege(rt, n.oid, 'USAGE')` على كل مخطّط غير `public` وتُجهض الإعداد برسالة `effective schema USAGE on … survived outside public`، فتمسك المنح المباشر والمنح غير المباشر عبر `PUBLIC`.
- **`scripts/container/fixtures/dirty-runtime-role.sql`:** الفئة 6ب تُنشئ مخطّطين بلا منح كائنات: `role_probe_usage_direct` يمنح `USAGE` إلى `wasla_runtime` مباشرة، و`role_probe_usage_public` يمنح `USAGE` إلى `PUBLIC` فقط. الفصل يثبت أن القياس لا يعتمد على صلاحية جدول أو تسلسل.
- **`scripts/container/pg-probe.mjs`:** أي `USAGE` على مخطّط غير `public` صار مخالفة صريحة (`runtime role holds USAGE outside public`)، مع بقاء شرط `USAGE` على `public` نفسه.
- **`scripts/container/verify-runtime-role-hardening.sh`:** الضبط السلبي يشترط الآن ظهور الرسالتين للمخطّطين المسمّيين، فحذف فحص `USAGE` من المسبار يُسقط البوّابة بدل أن يترك التغطية تنقص بصمت.

### الفحوص
| الأمر | النتيجة |
|---|---|
| `bash -n scripts/container/verify-runtime-role-hardening.sh` | ينجح — لا خطأ صياغة |
| `node --check scripts/container/pg-probe.mjs` | ينجح — لا خطأ صياغة |
| `git diff --check` | ينجح — لا فراغات أو تعارضات |
| بوّابة `image-supply-chain` على الرأس المدفوع | الحكم الحاسم: كشف المخطّطين قبل الإعداد، ثم تنظيفهما، ثم مسبار نظيف؛ لم يُدّع نجاح قبل التشغيل |

### غير مُثبت
- لا PostgreSQL ولا Docker في بيئة التنفيذ الحالية، فلم تُشغَّل الحالة الجديدة محليًا. الحكم لـ`image-supply-chain` في CI على الرأس الجديد، ولا يُدّعى هنا نجاحها.
- لا تُطبَّق صلاحيات الأدوار على قاعدة إنتاجية؛ يبقى ذلك قرار مالك وتغييرًا تشغيليًا منفصلًا.
