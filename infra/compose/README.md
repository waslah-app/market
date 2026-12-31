# infra/compose — الاستضافةُ المحلّيّةُ لـWASLA Market (CLM-0791)

الوثيقةُ المرجعيّة: [`docs/08-infrastructure/LOCAL_HOSTING.md`](../../docs/08-infrastructure/LOCAL_HOSTING.md).
والبرهانُ الآليُّ: `scripts/local/stack-smoke.sh` (سيرُ العملِ `deploy-smoke.yml`، وظيفةُ `deploy-compose-smoke`: هجرةٌ ثمَّ `/ready` ثمَّ رحلةٌ ذهبيّة).
والبديلُ على Kubernetes: [`infra/kubernetes/`](../kubernetes/README.md). القرار: [ADR-083](../../docs/15-decisions/ADR-083-portable-deployment.md).

| الملفّ | الدور |
|---|---|
| `compose.yaml` | postgres (ببصمةٍ) · migrate (مرّةً) · marketplace · search · delivery · customers (ملفُّ `core-identity`) · edge (Caddy ببصمةٍ) · backup (ملفُّ `backup`) |
| `Caddyfile` | بادئاتُ `infra/edge/app-rewrites.json` للخدماتِ النشطةِ وحدَها |
| `postgres/10-roles.sh` | `wasla_migrator` (مالك) · `wasla_runtime` (DML فقط) · `wasla_backup` (قراءةٌ فقط)، ثمَّ `infra/db/roles/least-privilege.sql` |
| `postgres/backup.sh` | `pg_dump -Fc` بدورِ `wasla_backup` → `gpg --encrypt` بالمفتاحِ العامّ + sha256 + `pg_restore --list` على التدفّق |
| `restore-drill.sh` | فكٌّ بالمفتاحِ الخاصِّ (خارجَ المضيف) واستعادةٌ في حاويةٍ `--network none` ومقارنةُ بصمةِ المحتوى |
| `systemd/` | `wasla-market.service` (إقلاعٌ عندَ التشغيلِ وإيقافٌ نظيف) · `wasla-market-backup.service` و`.timer` (نسخةٌ يوميّة) |
| `market.env.example` | متغيّراتُ خدماتِ التشغيل (`DATABASE_URL` = `wasla_runtime`) — `market.env` لا يُتتبَّع |
| `migrate.env.example` | متغيّرُ خدمةِ `migrate` وحدَها (`MIGRATION_DATABASE_URL` = `wasla_migrator`) — `migrate.env` لا يُتتبَّع |

```bash
cd infra/compose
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

## خادمٌ منزليٌّ أو VPS — التشغيلُ الدائم

الخطواتُ كاملةً في [`DEPLOY_HOME_SERVER.md`](../../docs/14-runbooks/DEPLOY_HOME_SERVER.md) و[`DEPLOY_VPS.md`](../../docs/14-runbooks/DEPLOY_VPS.md)، والرجوعُ في [`DEPLOY_ROLLBACK.md`](../../docs/14-runbooks/DEPLOY_ROLLBACK.md). ملخّصُها:

```bash
# 1) التثبيت: نسخةٌ من المستودعِ على وسمِ إصدارٍ في /opt/wasla-market، ثمَّ الأسرارُ كما أعلاه.
install -d -m 0750 /etc/wasla-market
install -m 0600 /dev/null /etc/wasla-market/deploy.env   # ثمَّ: WASLA_MARKET_IMAGE=<وسم>@sha256:<بصمة> و WASLA_SITE_ADDRESS=<النطاق>
install -m 0644 systemd/wasla-market*.service systemd/wasla-market-backup.timer /etc/systemd/system/
systemctl daemon-reload && systemctl enable --now wasla-market.service wasla-market-backup.timer
# 2) التحديث: بصمةٌ جديدةٌ في deploy.env ثمَّ إعادةُ التشغيل (migrate يجري أوّلًا، ثمَّ الخدمات).
systemctl restart wasla-market.service
# 3) النسخ: يوميًّا بالمؤقّت، أو يدويًّا:
systemctl start wasla-market-backup.service
# 4) الاستعادة: تمرينٌ معزولٌ أوّلًا على جهازِ المفتاحِ الخاصّ (restore-drill.sh)، ثمَّ DEPLOY_ROLLBACK.md §3.
```

**ما لا يُدَّعى:** لا READY FOR LOCAL DEPLOYMENT — لا مواصفاتِ خادمٍ ولا تشغيلَ مُثبَتاً عليه بعدُ؛
والنقلُ خارجَ الموقعِ ومزوّدُه وWORM ومدّةُ الاحتفاظِ ومكانُ المفتاحِ الخاصِّ قرارُ المالك؛ وTLS على `localhost` من CA داخليٍّ لـCaddy لا شهادةٌ عامّة.
