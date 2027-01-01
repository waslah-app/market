# CLM-0911 — P1-DEPLOY-A: نشرٌ محمولٌ ببرهانٍ آليٍّ لثلاثةِ أهداف

- **القرار:** D-OWN-DEPLOY (المالك، 2026-12-31). القرارُ الهندسيّ: [ADR-083](../15-decisions/ADR-083-portable-deployment.md).
- **الفرع:** `ops/clm-0911-portable-deploy`، مكدَّسٌ فوقَ `ops/clm-0910-legacy-host-removal` (#175).
- **ما لا يُدَّعى:** هذا ليس إعلانَ READY FOR LOCAL DEPLOYMENT. لا نشرَ حيّ، ولا إنفاق، ولا DNS.

## ما تغيّر

| البند | التغيير |
|---|---|
| Compose | `infra/local` صار `infra/compose` (نقلٌ بلا تعديلٍ في المحتوى)، وحُدِّثت كلُّ المراجعِ الحيّة. وأُضيفت `systemd/`: وحدةُ التشغيل، ووحدةُ النسخِ ومؤقّتُها، بلا حذفٍ آليٍّ للنسخ |
| Kubernetes | `infra/kubernetes/{base/app,base/migrate,overlays/home/{db,migrate,app},overlays/cloud/{migrate,app}}`، وفيها: Deployments وServices وPDB وIngress إلى الحافّةِ وحدَها، وJob `migrate`، وNetworkPolicy منعٌ افتراضيّ، وPSA `restricted` |
| أدوات | `scripts/deploy/`: `k8s-render.sh` (يرفضُ الوسمَ المتحرّك)، و`k8s-config.sh`، و`k8s-smoke.sh`، و`golden-journey.sh`، و`provision-replay-table.mjs` |
| CI | `local-stack.yml` صار `deploy-smoke.yml` بوظيفتين: `deploy-compose-smoke` و`deploy-k8s-smoke` (kind 0.33.0 ببصمتَي الملفِّ والصورة) |
| حارسٌ جديد | `validate-kubernetes-manifests.sh` في `verify.sh`: K1–K9 و17 طفرةً سلبيّة |
| G8 | `migrate` يُنشئُ `wasla_service_token_replay` بدورِ المهاجِر. وقبلَ ذلك كان كلُّ نداءٍ مُصادَقٍ تحتَ `wasla_runtime` سيُجابُ 503 |
| SIGTERM | search وdelivery لم يعالجاه، فصار لكلٍّ منهما إيقافٌ نظيف: HTTP ثم المسبح. وmarketplace كان يعالجُه |
| Prometheus | file_sd بدلَ `static_configs` لأهدافِ الخدمات، وأُزيلَ وسمُ `platform` القديم |
| إصلاحُ حارس | `validate-container-image-pins.py` كان يقرأُ `infra/local/compose.yaml` بعدَ النقل، فيتخطّاه بصمت: 6 مراجعَ بدلَ 8. صُحِّح، واختبارُه 17/17 |

## القياسُ المحلّيّ (مضيفُ تطوير: بلا Docker، وفيه kubectl وPostgreSQL 18)

- **`validate-kubernetes-manifests.sh`:** «5 طبقات · 46 كائنًا · K1–K9 سليمة»، و17/17 طفرةً مُلتقَطة.
- **`validate-observability-targets.sh`:** 14/14 طفرة. منها طفرتان جديدتان: `static_configs` بدلَ file_sd، وتغييرُ مسارِ الملفّ.
- **Prometheus 3.5.0 حقيقيّ على الإعدادِ المُولَّد:** `promtool check config` نجح، و`/api/v1/targets` أظهرَ 15 هدفًا نشطًا (14 من `wasla-services` بوسمِ `environment=production`، و`prometheus`).
- **`validate-container-image-pins.py`:** PASS بـ8 مراجعَ ووسمَين، واختبارُه 17/17. وقبلَ الإصلاح: 6 مراجع، وفشلَ `test_compose_digest_counts`.
- **الحرّاسُ الأخرى، وكلُّها PASS:** `validate-no-legacy-hosting.sh` (10/10)، و`validate-local-stack.sh` (اختبارٌ ذاتيٌّ فقط بلا Docker)، و`validate-workflow-supply-chain.sh`، و`validate-repo-structure.sh`، و`validate-ci-mandatory.sh`، و`validate-guard-pipelines.sh`، و`validate-tick-scheduler.sh`.
- **اختباراتُ `scripts/ops/health`:** OK، منها 4 تُتخطّى بلا Docker.
- **kind:** `install-tool.sh kind` تحقّقَ من بصمةِ 0.33.0. وkubectl kustomize يرسمُ الطبقاتِ الخمس.

## القياسُ في CI (على رأسِ الطلب)

- **`deploy-compose-smoke`:**
  - الإقلاع، والأدوار، ورفضُ DDL وTRUNCATE لدورِ التشغيل.
  - الحافّة، والبذرة.
  - **الرحلةُ الذهبيّة:** 200 مع منتجات، ثم 401 بلا توقيع، ثم 200 فـ401 للرمزِ المُعاد، ثم 401 لمسارٍ آخر.
  - النسخُ والاستعادة، وخلوُّ السجلّاتِ من كلماتِ المرور.
  - SIGTERM: خروج 0 لكلِّ خدمة.
  - البقاءُ بعدَ `down`/`up`.
- **`deploy-k8s-smoke`:**
  - الأسرارُ مولَّدةٌ ثم k8s-config، ثم db، ثم migrate حتّى Complete، ثم app.
  - ملكيّةُ الجداولِ للمهاجِر، و`runAsNonRoot`.
  - الحافّةُ عبرَ port-forward، والبذرة، والرحلةُ الذهبيّة.
  - خلوُّ السجلّاتِ من كلماتِ المرور.
  - SIGTERM: الحذفُ ينتهي قبلَ 25 ث.
- **النتائج:** تُسجَّلُ في وصفِ الطلبِ بعدَ التشغيل.

## الجردُ بعدَ العمل (معيارُ القبول)

- **أسماءُ منصّاتِ الاستضافة:** صفرٌ في `infra/` و`scripts/` و`packages/` و`services/`، بحسبِ `validate-no-legacy-hosting.sh`.
- **أسماءُ مزوِّدِ القاعدةِ السابق:** تبقى في **27 ملفًّا** في تلك المسارات، أغلبُها تعليقاتٌ واختباراتٌ وأدواتُ DR وحرّاس. لم تُمَسَّ هنا، وهي سؤالٌ مفتوحٌ للمراجع: هل تدخلُ في «اسمُ مزوِّد»؟ إن دخلت فطلبٌ مستقلّ.
- **`azure` في `scripts/ci/apt-mirror-*`:** مرآةُ apt لمُشغِّلاتِ CI، لا هدفُ نشر.

## الفجوات

F1–F5 في [ADR-083](../15-decisions/ADR-083-portable-deployment.md). وF5، أي جعلُ الوظيفتين مطلوبتين بعدَ ثلاثِ مرّاتٍ خضراءَ متتالية، **BLOCKED على المالك** لأنّه تغييرٌ في ruleset.

## المحاولةُ الأولى في CI (تشغيل 52920489681) وإصلاحُها
- **`deploy-k8s-smoke`:** الحافّةُ في CrashLoopBackOff بخطأ `exec /usr/bin/caddy: operation not permitted`. ملفُّ caddy التنفيذيُّ يحملُ `cap_net_bind_service` كقدرةِ ملف، ومع `drop: [ALL]` وحدَها يرفضُ النواةُ تنفيذَه. الإصلاح: `add: [NET_BIND_SERVICE]`، وهي القدرةُ الوحيدةُ التي يسمحُ بإضافتِها PSA restricted، ومثلُها في compose. وصار K1 يرفضُ أيَّ قدرةٍ مُضافةٍ غيرِها (طفرةٌ جديدة، 17/17).
- **`deploy-compose-smoke`:** كلُّ الفحوصِ نجحت ما عدا الرحلةَ الذهبيّة: الطلباتُ الموقَّعةُ أُجيبت 503. صارت الرحلةُ تطبعُ رمزَ الخطأِ وحدَه، وصارت الحزمةُ تطبعُ آخرَ 40 سطرًا من سجلِّ marketplace عندَ الإخفاق، ليُعرَفَ السبب.

## المحاولةُ الثانية (تشغيل 52921852851)
- **`deploy-compose-smoke`:** رمزُ الخطأِ `SERVICE_AUTH_REPLAY_STORE_UNAVAILABLE`، وسجلُّ marketplace يقولُ `replay_store_unavailable`. محلّيًّا على PG18 بـleast-privilege.sql: جدولٌ يُنشئُه wasla_migrator يحصلُ wasla_runtime فيه على `arwd`، وINSERT … ON CONFLICT وDELETE ينجحان. فالسببُ ليس الصلاحيّاتِ الافتراضيّة. أُضيفَ تشخيصٌ عندَ الإخفاقِ فقط: وجودُ الجدولِ وصلاحيّةُ دورِ التشغيل، وسطورُ migrate، وإدراجٌ تجريبيٌّ برمزِ خطأِ PostgreSQL.
- **`deploy-k8s-smoke`:** الحافّةُ صارت جاهزة، وفحوصُها عبرَ port-forward نجحت. لكنَّ الرحلةَ من حاضنةِ marketplace إلى `edge:8080` انتهت بمهلة: NetworkPolicy تمنعُ طبقةَ التطبيقِ من الوصولِ إلى الحافّة، أي أنَّ kindnet **يفرضُها**. صارت الرحلةُ على `127.0.0.1:8080` داخلَ الحاضنة، وصارَ المنعُ نفسُه فحصًا (app → edge = blocked). يُراجَعُ F2 في ADR-083 بعدَ نتيجةٍ خضراء.

## المحاولةُ الثالثة: السببُ الجذريُّ لـ503 (G10)
- التشخيصُ فتحَ مخزنَ الآثارِ كما تفتحُه الخدمة: `ReplayStoreConfigError` ← `ERR_MODULE_NOT_FOUND: Cannot find package 'pg' imported from /app/packages/service-auth/dist/replay-store.js`. والإدراجُ المباشرُ بدورِ التشغيلِ نجح (ثمّ تُراجِعَ عنه).
- السبب: `pg` كانت devDependency ونظيرًا اختياريًّا في `@wasla/service-auth`، والصورةُ تُثبَّتُ بـ`--prod`، فلا `pg` تحتَ هذه الحزمة. وهذا يعني أنَّ كلَّ نداءٍ مُصادَقٍ في أيِّ حاويةٍ من هذه الصورةِ كان يُجابُ 503. الحزمُ الأخرى لم تكشفْه لأنَّ الخدمةَ نفسَها تملكُ `pg`.
- الإصلاح (CLM-0914): `pg` في `dependencies`. والاختبارُ الجديدُ يرفضُ أيَّ استيرادِ تشغيلٍ (ثابتٍ أو ديناميكيّ، غيرِ `import type`) غيرِ مُعلَنٍ في `dependencies`. ومحاكاتُه محلّيًّا على `src/` تجدُ خمسَ حزم، كلُّها مُعلَنةٌ الآن، وكانت `pg` ستُرفَضُ قبلَ الإصلاح.
- NetworkPolicy: `✓ NetworkPolicy مفروضة: app → edge مرفوض` في `deploy-k8s-smoke`.

## المحاولةُ الرابعة (`6062191f`): G10 مُغلَق، وبقيَ أمران في الاختبارِ نفسِه
- المُصادَقةُ تعملُ على الهدفَين: موقَّعٌ ⇒ 200، وبلا توقيع ⇒ 401، والرمزُ نفسُه مرّتَين ⇒ 200 ثمَّ 401، ورمزٌ مربوطٌ بمسارٍ آخرَ ⇒ 401، وقائمةُ المنتجات 25.
- **الرحلة:** فحصُ المتجرِ كان يقرأُ `slug`، والعقدُ (`StoreResource`) يُعيدُ `store_slug`. صُحِّحَ الفحصُ لا العقد.
- **G11 (Compose):** بصمةُ المصدرِ أُخِذَت قبلَ الرحلة، والرحلةُ تكتبُ ثلاثةَ آثارٍ مقبولة (5201 ⇒ 5204 صفًّا)، فأخفقت الاستعادةُ المعزولةُ وdown/up. صارت البصمةُ تُؤخَذُ بعدَ الرحلةِ وقبلَ النسخ.

## مراجعةٌ آليّةٌ على #176 (أربعةُ خيوط)
- **الرحلةُ داخلَ العنقود:** الدليلُ كان يقولُ `edge:8080`، والسياسةُ تمنعُ طبقةَ التطبيقِ من الحافّةِ بقصد. صار الدليلُ وREADME يقولان `127.0.0.1:8080` داخلَ حاضنةِ marketplace، والحافّةُ تُقاسُ من الخارجِ عبرَ port-forward.
- **kindnet:** في kind v0.33.0 (kindest/node v1.37.0) يُنفِّذُ NetworkPolicy، وهذا مقيسٌ في CI لا مفترَض: `✓ NetworkPolicy مفروضة: app → edge مرفوض`. أُضيفَ ضابطٌ إيجابيّ (app → search:8080 مسموح) ليكونَ «مرفوض» منعَ السياسةِ لا شبكةً معطّلة. وصُحِّحَت الجملُ القديمةُ في `k8s-smoke.sh` وREADME وADR-083 (F2).
- **`k8s-config.sh --external-secrets`:** يُنشئُ المساحةَ والـConfigMap وحدَها، ولا يكتبُ Secret أبدًا، ويفحصُ وجودَ الأسرارِ بالاسمِ فقط، ويرفضُ اجتماعَه مع `WASLA_K8S_SECRETS_DIR`. 7/7 محليًّا بـkubectl مُزيَّف: وضعان ناجحان بلا كتابةِ Secret، وسرٌّ غائبٌ ⇒ 1، والتناقضُ ⇒ 2، ووسيطٌ مجهولٌ ⇒ 2، والوضعُ المحلّيُّ القديمُ يكتبُ سرَّين كما كان.
- **file_sd:** الادّعاءُ «بلا إعادةِ تشغيل» كان أوسعَ من الواقع. المصدرُ مخبوزٌ في الصورةِ ويُولَّدُ منه الـJSON مرّةً عندَ الإقلاع، فتغييرُه يحتاجُ إعادةَ نشر. صُحِّحَ النصُّ في `prometheus.yml` وADR-083 ولم يُضَف مراقبُ ملفّات.

## R12-176-03 (مراجعةٌ على 7122114b)
- **قبل:** مرشّحُ `pull_request` في `.github/workflows/deploy-smoke.yml` لم يكن يغطّي إلّا `services/*/src/db/**` وملفّاتِ البيان، فلم تكنْ وظيفتا البرهانِ تعملان عندَ تغييرِ `services/search/src/http/server.ts`، مع أنّه يغيّرُ معالجَ SIGTERM.
- **بعد:** يشملُ المرشّحُ `services/*/src/**` و`packages/*/src/**` و`bots/*/src/**` و`*/package.json` و`pnpm-lock.yaml`. وأُضيفت المساراتُ نفسُها إلى مرشّحِ `push` على main.
- **التحقّق:** محاكاةُ مطابقةِ أنماطِ GitHub على المسارات: `services/search/src/http/server.ts` و`services/delivery/src/http/server.ts` و`packages/resilience/src/x.ts` تُطابق، و`docs/x.md` لا تُطابق.

