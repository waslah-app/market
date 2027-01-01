# DEPLOY_HOME_SERVER — تشغيلُ Market على خادمٍ منزليّ (CLM-0911 · ADR-083)

> ليس إعلانَ READY FOR LOCAL DEPLOYMENT. هذا الدليلُ يصفُ خطواتٍ مقيسةً في CI (`deploy-compose-smoke`)، ولم تُجرَّب بعدُ على خادمٍ فعليّ.
> مواصفاتُ الخادم، وDNS، والنقلُ خارجَ الموقع، ومدّةُ الاحتفاظ، كلُّها قراراتُ المالك.

## المتطلّبات

- **نظام:** Linux فيه systemd، وDocker Engine مع إضافة Compose v2.
- **مستخدمٌ للتشغيل:** عضويّةُ مجموعةِ `docker` تعادلُ صلاحيّةَ الجذر، فتُقيَّدُ بمن يحتاجُها.
- **منفذان:** 80 و443 فقط إلى الخادم، ولا منفذَ آخرَ يُفتَحُ في الموجِّه.
- **مفتاحُ نسخ:** مفتاحُ GPG للنسخ، العامُّ على الخادم والخاصُّ خارجَه.

## 1. التثبيت

1. انسخ المستودعَ على وسمِ إصدارٍ إلى `/opt/wasla-market`.
2. اتبع `infra/compose/README.md` لإنشاءِ `secrets/` و`backups/` و`market.env` و`migrate.env`، بالأذوناتِ المذكورةِ هناك.
3. أنشئ `/etc/wasla-market/deploy.env` بوضعِ 0600، وفيه سطران فقط:

   ```
   WASLA_MARKET_IMAGE=<registry>/wasla-market@sha256:<بصمةٌ من image-supply-chain>
   WASLA_SITE_ADDRESS=<النطاق>
   ```

4. ثبّت الوحدات:

   ```bash
   install -m 0644 /opt/wasla-market/infra/compose/systemd/wasla-market*.service \
     /opt/wasla-market/infra/compose/systemd/wasla-market-backup.timer /etc/systemd/system/
   systemctl daemon-reload
   systemctl enable --now wasla-market.service wasla-market-backup.timer
   ```

   `wasla-market.service` يرفضُ صورةً بلا `@sha256`، ثم يشغّلُ `docker compose up -d --wait edge`. فتجري `migrate` أوّلًا بدورِ المهاجِر، ثم الخدمات، ثم الحافّة.

## 2. التحقّق

```bash
systemctl status wasla-market.service
cd /opt/wasla-market/infra/compose
docker compose ps --format '{{.Service}} {{.State}} {{.Health}}'
# مساراتُ الصحّةِ من health-targets.txt، تُطلَبُ داخلَ كلِّ حاويةٍ (127.0.0.1:8080). أسماءُ الخدماتِ لا تُحَلُّ من المضيف،
# والشبكةُ internal: true، وصورةُ Market فيها node لا python3.
grep -v '^#' health-targets.txt | grep . | while IFS= read -r t; do
  s="${t%%=*}"; h="${t#*@health=}"; h="${h%%,*}"; r="${t##*ready=}"
  for p in "$h" $([ "$r" != none ] && echo "$r"); do
    docker compose exec -T "$s" node -e "fetch('http://127.0.0.1:8080$p').then(r=>process.exit(r.ok?0:1),()=>process.exit(1))" </dev/null \
      && echo "healthy $s $p" || echo "UNHEALTHY $s $p"
  done
done
```

النجاح: كلُّ سطرٍ `healthy`، وعمودُ Health في `ps` يقرأ `healthy` لكلِّ خدمةٍ ذاتِ فحص. أمّا `scripts/ops/health/check-local-health.py` فيعملُ داخلَ شبكةِ الحزمة، كما في CI، لا من المضيف (R12-176-02).

- **من الخارج:** `https://<النطاق>/health` يُجابُ 404 عمدًا، لأنّ الحافّةَ لا تكشفُ مساراتِ الصحّة.

## 3. التحديث

1. اقرأ الإصدارَ الجديدَ وبصمتَه، وسجّل البصمةَ الحاليّةَ للرجوع.
2. خذ نسخةً قبلَ التحديث: `systemctl start wasla-market-backup.service`.
3. ضع البصمةَ الجديدةَ في `deploy.env`، ثم `systemctl restart wasla-market.service`. تجري الهجرةُ قبلَ الخدمات.
4. إن فشلَ شيءٌ فاتبع [`DEPLOY_ROLLBACK.md`](./DEPLOY_ROLLBACK.md).

## 4. النسخُ والاستعادة

- **النسخُ اليوميّ:** يجري الساعة 03:15 بالمؤقّت. الناتجُ `*.dump.gpg` و`.sha256` في `infra/compose/backups/`.
- **ما لا يُؤتمَت:** لا حذفَ آليًّا للنسخ ولا نقلَ خارجَ الموقع. كلاهما قرارُ المالك.
- **قبلَ أيِّ استعادة:** تمرينٌ معزولٌ على جهازِ المفتاحِ الخاصّ: `restore-drill.sh` (README).
  - ينتظرُ التمرينُ جاهزيّةَ PostgreSQL عبرَ TCP (`127.0.0.1:5432`) لا المقبس، حتّى `RESTORE_DRILL_READY_TRIES` محاولةً (الافتراضيّ 60، ثانيةٌ بينَ كلِّ اثنتين). انقضاؤها يُخرِجُ 1 برسالةِ «لم يصبح جاهزاً عبر TCP»، ولا يمضي إلى الاستعادة (CLM-0921).
- **الاستعادةُ الفعليّة:** [`DEPLOY_ROLLBACK.md`](./DEPLOY_ROLLBACK.md) §3.

## 5. الإيقاف

`systemctl stop wasla-market.service` يرسلُ SIGTERM، وكلُّ خدمةٍ تُغلِقُ نفسَها بنظامٍ قبلَ المهلة. وهذا مقيسٌ في `deploy-compose-smoke` (خروج 0).
