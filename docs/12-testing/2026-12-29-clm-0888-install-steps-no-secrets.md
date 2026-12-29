# CLM-0888 — لا سرَّ في بيئةِ خطوةِ تثبيت (SC-INST-01)

**القاعدة:** `main@2bad0b1b719226267adee04ba47268f32dd40b5b`.

## العيب (FACT)
- `env:` على مستوى الوظيفة يُورَّثُ لكلِّ خطوةٍ فيها (GitHub Actions).
- في `db-backup.yml`، وهو مجدولٌ `23 */3 * * *` ويتصلُ بقاعدةِ الإنتاج، كانت وظيفةُ `backup` تضع `SUPABASE_DB_URL` و`BACKUP_PASSPHRASE` في `env:`. فكانت متاحةً للخطوات التالية:
  - `actions/setup-node`.
  - `npm install -g corepack@0.37.0`، و`corepack prepare`.
  - `pnpm install --frozen-lockfile`، وهي تشغّل lifecycle scripts لكل الاعتماديات.
- النمط نفسه موجود في `db-backup-proof` و`dr-replacement-restore` و`risk-0056-apply` و`risk-0056-apply-proof` و`risk-0067-dr-calibration`.
- **الأثر:** أيُّ اعتماديةٍ مخترقة، أو إصدارٍ خبيث من corepack أو pnpm، يقرأ رابطَ قاعدة الإنتاج وكلمةَ مرور التشفير من `process.env`.
- **الخطورة: P1.** المسار وصولٌ غير مبرَّر إلى أسرار الإنتاج عبر سلسلة التوريد.
  - حدُّ الأثر: الإصدارات مثبتة بـ`--frozen-lockfile`، والإجراءات مثبتة بالبصمة.
  - **NOT VERIFIED:** حدوثُ تسرّبٍ فعلي. لا دليل عليه.

## الإصلاح
- 12 خطوةَ تثبيت في 6 سيور، وفي كلٍّ منها `env:` يفرّغ كلَّ اسمٍ سريٍّ موروث (`""`).
- `scripts/checks/validate-install-steps-no-secrets.py` في `verify`.

## الأدلة
| الاختبار | النتيجة |
|---|---|
| `--self-test` (11 حالةَ رفض، و5 ضوابط، وتشغيلٌ شاملٌ برمز الخروج) | 17 PASS / 0 FAIL |
| الشجرة قبل الإصلاح | 18 مخالفةً في 12 خطوة (exit 1) |
| الشجرة بعد الإصلاح | 0 مخالفات، في 23 سيرًا (exit 0) |
| طفرة: إعادة `SUPABASE_DB_URL: ${{ secrets.SUPABASE_DB_URL }}` في خطوة التثبيت | مكشوفة (exit 1) |
| طفرة: حذف تفريغ `BACKUP_PASSPHRASE` من خطوة واحدة | مكشوفة (exit 1) |
| `check-apply-workflow.py` على `risk-0056-apply.yml` | PASS |
| `validate-workflow-supply-chain.sh` و`validate-guard-pipelines.sh` و`download-hash-check.py` و`validate-db-backup-schedule.py` | PASS |
| actionlint 1.7.7 على السيور السبعة | 0 |

## ما لم يُثبت
- **NOT RUN:** لم يُشغَّل أيٌّ من السيور التي تتصل بقواعد حقيقية، وهذا مقصود. فلم يُقَس سلوكها الحي بعد التغيير.
- لا يكشف الفاحص التثبيتَ المخفي داخل سكربت.
