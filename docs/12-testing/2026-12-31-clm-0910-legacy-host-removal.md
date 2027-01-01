# CLM-0910 — P1-DEPLOY-B: إزالةُ منصّةِ الاستضافةِ القديمةِ من المشروعِ نهائيًّا

- **القرار:** D-OWN-DEPLOY (المالك، 2026-12-31). القرارُ الهندسيّ: [ADR-082](../15-decisions/ADR-082-portable-deployment-legacy-host-removal.md).
- **الفرع:** مكدَّسٌ فوقَ `ops/clm-0908-bkp-scope` (#174)، لأنّ #174 يحذفُ سيرَ عملٍ تمسُّه هذه الإزالةُ أيضًا.

## الجردُ قبلَ العمل (الخطوة 1)
- **الأمر:** `git grep -n -i -E` بنمطِ التوجيهِ حرفيًّا، على main `04642322`.
- **النتيجة:** **262 ملفًّا و1559 سطرًا**، منها 44 ملفًّا خارجَ `docs/` (قائمتُها في وصفِ الطلب).
- **تنبيهٌ دلاليّ:** النمطُ بـ`-i` يلتقطُ أيضًا `render_env_example` في `scripts/checks/lib/config_render.py`، و`WASLA_OBS_RENDER_ONLY`. هذان فعلُ «توليدِ القوالب» **ولم يُمَسّا**.

## ما حُذف
- **Terraform:**
  - `infra/terraform/render.tf` و`apps/` و`cron/` و`observability/`.
  - مزوِّدُ `versions.tf`، و`legacy_service_urls`، ومتغيّراتُ المنطقةِ والخطّة.
  - يبقى الهيكلُ المحايدُ الذي يحرسُه `validate-terraform-scaffold.sh` (PASS).
- **`infra/legacy-host/`:** `deploy-target.json` و`host-sources.json`، و`app-rewrites.json` الذي نُقل (انظر أدناه).
- **ملفُّ الـblueprint:** `services/observability/legacy-blueprint.yaml`.
- **أدوات:** `scripts/ops/legacy_target.py`، و`scripts/ops/legacy-env-fingerprint.py`، و`scripts/deploy/dr-drill.py`، و`scripts/m3-07-{audit-drill,key-rotation-drill,health-scan}.py`، و`scripts/ops/risk-0042/observe-report.py`، و`scripts/test-env/t2_local.py`. كلُّها لا تعملُ إلّا على واجهةِ المنصّة، ولا يستدعيها غيرُها.
- **حارسان:** `validate-legacy-host-config.sh` و`validate-legacy-host-host-sources.sh`، ومعهما خطوتاهما في `scripts/verify.sh`.
- **الجرد:** `LEGACY_HOST_API_KEY` و`LEGACY_HOST_OWNER_ID` من `infra/secrets/secret-inventory.json` ومن `SECRET_INVENTORY.md`.

## ما نُقل أو عُمِّم (لا إضعاف)
- **جدولُ البادئات:** نُقل `infra/legacy-host/app-rewrites.json` إلى `infra/edge/app-rewrites.json`، وحُدِّث كلُّ مَن يقرؤه:
  - Caddyfile، و`validate-local-stack.py`، و`gov-cases-app-api-routes.sh`.
  - كتلةُ `app-api-rewrites` في `APP_API_ROUTES.md`.
  - golden-e2e، وREADME خدمةِ negotiations.
  - الفحصُ 24 PASS (22 بادئة).
- **مضيفاتُ الحِزَم:** في golden-e2e وincident-ops وload-testing، صار `serviceUrl`/`observatoryUrl` يُشتقّان من `WASLA_SERVICE_URL_TEMPLATE` (فيه `{service}`)، ويُرميان خطأً بلا قيمة. لا مضيفَ افتراضيّ.
- **أهدافُ المراقبة:**
  - `production.targets`: نشط، والتنبيهُ none، ومضيفاتُه تحت `.invalid`.
  - `retired.targets`: `status retired`، فيبقى الرفضُ المغلقُ OBS-L1 مُختبَرًا.
  - `validate-observability-targets.sh` عُمِّم من مضيفِ المزوِّدِ إلى **أيِّ مضيف**، و12/12 طفرةً تُلتقط. طفرةُ «مالكِ تنبيهٍ ثانٍ» صارت تمنحُ ملفّين مضيفًا حين لا مالكَ حاليًّا.
  - `config.test.ts` و`test_health_targets.py`: الثاني 17/17 OK محليًّا، والأوّلُ في CI.

## الحارسُ الجديد (الخطوة 5)
- **`scripts/checks/validate-no-legacy-hosting.sh`** في `verify.sh`:
  - يفحصُ **كلَّ** ملفٍّ متتبَّع (4039).
  - قائمةُ السماحِ الصريحة: `scripts/checks/lib/legacy-hosting-allowlist.txt` (16 نمطًا، تاريخيّةٌ وحدَها).
- **الطفراتُ السلبيّة (10/10 تُلتقط):** مضيف، وواجهة، ومزوِّدُ Terraform، واسمُ اعتماد، ومنطقة، وblueprint، ومجلّدٌ قديم، والاسمُ بحرفٍ كبير، ومعرِّفُ مساحة، ووثيقةٌ حيّةٌ خارجَ القائمة.
- **الضوابطُ السلبيّةُ (3 تمرّ):** `root.render(...)`، و`config_render`/`WASLA_OBS_RENDER_ONLY`، ودليلٌ تاريخيّ.

## الوثائقُ الحيّة
- **أُعيدت صياغتُها حولَ البنيةِ المرنة:**
  - `docs/00-rules/{VERIFY_COMMAND,STATE_SYNC_RULE}.md`.
  - `docs/01-product/REQUIREMENTS_REGISTRY.md`.
  - `docs/07-security/{AUTHORIZATION_POLICY_MATRIX,PENTEST_PLAN,USER_ASSERTION_KEY_LIFECYCLE}.md`.
  - `docs/08-infrastructure/{PLATFORM,OBSERVABILITY_OPERATING_MODEL,SECRET_INVENTORY,LOCAL_HOSTING,FRESH_INFRASTRUCTURE_AND_DR_DESIGN}.md`.
  - `docs/14-runbooks/SERVICE_AUTH_KEY_ROTATION.md`.
  - تعليقاتُ الكودِ في 30 ملفًّا تقريبًا. لم يتغيّر أيُّ منطق.
- **أُبقيت بنصِّها (تاريخيّة):** ما في قائمةِ السماح. أمّا `DB_BACKUP_SECRETS.md` فوُسِمَ «سجلٌّ تاريخيّ» بالإضافة.

## السجلّات
- **M6-20:** ⇒ Cancelled.
- **RISK-0066 وRISK-0068 وRISK-0069:** ⇒ closed، بالإضافة.
- **RISK-0077 (DEPLOY-LEGACY-01):** high، والمالك @uxxxug، وخطواتُ المالك فيه.
- **ADR-082:** يُعلنُ ADR-039 وADR-073 Superseded دونَ تعديلِ نصِّهما.

## سؤالٌ للمالك (لا يُنتظَرُ جوابُه)
هل تريدُ حذفَ السجلّاتِ التاريخيّةِ أيضًا؟ وهي أدلّةُ CI، والـADR القديمة، وسجلُّ الحوادث، وخمسُ وثائقِ قرارٍ للمنصّةِ السابقة.

## التحقّق
- **PASS محليًّا:**
  - validate-no-legacy-hosting، وvalidate-observability-targets، وvalidate-app-api-routes، وvalidate-local-stack.
  - validate-terraform-scaffold، وvalidate-environments، وvalidate-secret-inventory، وvalidate-workflow-supply-chain.
  - validate-edge-wiring، وvalidate-ci-mandatory، وvalidate-guard-pipelines، وvalidate-repo-structure.
  - validate-risk-register، وvalidate-launch-board، وtest_health_targets (17).
- **`bash scripts/verify.sh` كاملًا** (vitest وtypecheck): في CI، لأنّ Node 26 وpnpm غيرُ متاحَين محليًّا.

## R12-175 — ملاحظاتُ المراجعةِ العشر
| # | الملاحظة | الإصلاح | الدليلُ المحلّيّ |
|---|---|---|---|
| 1 | متغيّرُ القالبِ غيرُ مسجَّل | سُجِّلَ `WASLA_SERVICE_URL_TEMPLATE` (دفعةٌ سابقة) | validate-config-schema PASS |
| 2 | حذفُ أداةِ T2 | أُعيدت محايدةً، والموافقةُ في `infra/test-env/t2-approval.json` (false) | self-test 16/16، وخطوةٌ في CI |
| 3 | تراجعٌ بخطواتِ واجهةٍ عامّة | `rollbackSteps(service)` لكلِّ هدف: Compose وKubernetes | incident-ops vitest 10 |
| 4 | `docs/12-testing/*` كلُّه مسموح | أعيانُ الملفّاتِ وأدلّةُ CI المؤرَّخة فقط | ضابطٌ سلبيٌّ بملفٍّ جديد |
| 5 | M4-02 يسمّي المنصّة | محايدٌ ويوثّقُ القالب | الحارس PASS |
| 6 | وظائفُ النبضةِ بلا مرشِّح | `env.WASLA_TICK_SERVICES` لكلِّ وظيفة | طفراتٌ 8/8 |
| 7 | golden staging بلا قالب | `serviceUrlTemplateProblem()` يرمي | — |
| 8 | معرّفاتُ الخدماتِ ومساراتُ الأصول | مؤشّرُ `rnd_…` وفحصُ المسارات | طفراتٌ 15/15 وضوابطُ 4 |
| 9 | وسمُ platform | حُذفَ من prometheus.yml و/api/v1/targets | — |
| 10 | حارسُ المراقبةِ نصّيّ | مشيٌ بنيويٌّ لـYAML ومضيفٌ بأيِّ لاحقة | طفراتٌ 15/15 |

## R12-175-02 و03 (مراجعةٌ على c7b816fd)
- **RISK-0042:** `docs/07-security/RISK-0042_OBSERVE_ACTIVATION.md` يبدأُ بلافتةِ «Superseded — لا تُنفَّذ»، وأسماءُ الأداتين المحذوفتين فيه بلا علاماتِ كود. وصفُّ RISK-0042 يحملُ تحديثًا بتأجيلِ القياسِ إلى الهدفِ المحمول، ويبقى `open`.
- **صيغةُ cron:** `scripts/checks/validate-tick-scheduler.sh` يقبلُ 5 حقولٍ رقميّةً بنطاقاتها (`*` أو `a` أو `a-b`، مع `/n` حيث n ≥ 1). أُضيفت 4 طفرات: أربعةُ حقول، و`61` في حقلِ الدقيقة، و`*/0`، وحقلٌ غيرُ رقميّ. النتيجة 12/12، والحارسُ القديمُ (غيرُ الفارغ) يمرّرُ الأربعَ كلَّها.

