# infra/local — الاستضافةُ المحلّيّةُ لـWASLA Market (CLM-0791)

الوثيقةُ المرجعيّة: [`docs/08-infrastructure/LOCAL_HOSTING.md`](../../docs/08-infrastructure/LOCAL_HOSTING.md).
والبرهانُ الآليُّ: `scripts/local/stack-smoke.sh` (سيرُ العملِ `local-stack.yml`).

| الملفّ | الدور |
|---|---|
| `compose.yaml` | postgres (ببصمةٍ) · migrate (مرّةً) · marketplace · search · delivery · customers (ملفُّ `core-identity`) · edge (Caddy ببصمةٍ) · backup (ملفُّ `backup`) |
| `Caddyfile` | بادئاتُ `infra/render/app-rewrites.json` للخدماتِ النشطةِ وحدَها |
| `postgres/10-roles.sh` | `wasla_migrator` (مالك) · `wasla_runtime` (DML فقط) · `wasla_backup` (قراءةٌ فقط)، ثمَّ `infra/db/roles/least-privilege.sql` |
| `postgres/backup.sh` | `pg_dump -Fc` بدورِ `wasla_backup` → `gpg --encrypt` بالمفتاحِ العامّ + sha256 + `pg_restore --list` على التدفّق |
| `restore-drill.sh` | فكٌّ بالمفتاحِ الخاصِّ (خارجَ المضيف) واستعادةٌ في حاويةٍ `--network none` ومقارنةُ بصمةِ المحتوى |
| `market.env.example` | متغيّراتُ خدماتِ التشغيل (`DATABASE_URL` = `wasla_runtime`) — `market.env` لا يُتتبَّع |
| `migrate.env.example` | متغيّرُ خدمةِ `migrate` وحدَها (`MIGRATION_DATABASE_URL` = `wasla_migrator`) — `migrate.env` لا يُتتبَّع |

```bash
cd infra/local
install -d -m 0750 -g 70 secrets            # 70 = postgres في صورةِ alpine
for r in admin migrator runtime backup; do openssl rand -hex 24 > secrets/pg_${r}_password; done
gpg --armor --export <بصمةُ مفتاحِ النسخ> > secrets/backup_pubkey.asc   # العامُّ وحدَه؛ الخاصُّ لا يُنسَخُ إلى الخادم
chgrp 70 secrets/*; chmod 0640 secrets/*
install -d -m 0700 -o 70 -g 70 backups                      # WASLA_BACKUP_USER افتراضيّاً 70:70
cp market.env.example market.env; cp migrate.env.example migrate.env; chmod 0600 market.env migrate.env   # ثمَّ املأهما (بمحرِّرٍ، لا بـecho)
export WASLA_MARKET_IMAGE=<وسمٌ@sha256 من image-supply-chain> WASLA_SITE_ADDRESS=<النطاق>
docker compose up -d --wait edge
docker compose --profile backup run --rm backup            # نسخةٌ في ./backups (أو WASLA_BACKUP_DIR)
# على جهازِ التمرين (حيثُ المفتاحُ الخاصّ):
WASLA_BACKUP_SECRET_KEY=<مسار> EXPECT_FP=<بصمةُ المصدر> bash restore-drill.sh backups/<ملف>.dump.gpg
```

**ما لا يُدَّعى:** لا READY FOR LOCAL DEPLOYMENT — لا مواصفاتِ خادمٍ ولا تشغيلَ مُثبَتاً عليه بعدُ؛
والنقلُ خارجَ الموقعِ ومزوّدُه وWORM ومدّةُ الاحتفاظِ ومكانُ المفتاحِ الخاصِّ قرارُ المالك؛ وTLS على `localhost` من CA داخليٍّ لـCaddy لا شهادةٌ عامّة.
