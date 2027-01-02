# ADR-083: نشرٌ محمول — صورةٌ واحدة، وثلاثةُ أهداف، وبرهانٌ آليٌّ لكلٍّ منها

**Status:** Accepted (engineering). لا يأذنُ بأيِّ نشرٍ حيٍّ ولا إنفاق، وليس إعلانَ READY FOR LOCAL DEPLOYMENT.
**Date:** 2026-12-31
**Decider:** المالك، قرارُ **D-OWN-DEPLOY** (2026-12-31): «نشر مرن لأي منصة: محلية أو عالمية أو خوادم منزلية». والتنفيذُ بتوجيهِ P1-DEPLOY-A (الجولة 11).
**Builds on:** [ADR-079](./ADR-079-local-hosting-compose-bundle.md) (حزمةُ Compose) · [ADR-082](./ADR-082-portable-deployment-legacy-host-removal.md) (إزالةُ المنصّةِ القديمةِ والحياد) · [ADR-068](./ADR-068-observability-targets-per-environment.md) (أهدافُ المراقبةِ لكلِّ بيئة).
**Claim:** CLM-0911 · **Related:** P1-DEPLOY-A · RISK-0077

## Context

بعدَ ADR-082 لا مسارَ نشرٍ مربوطًا بمزوِّد. يطلبُ المالكُ أن يعملَ Market على ثلاثةِ أهداف: خادمٌ منزليّ، وخادمٌ مستأجَرٌ (VPS) عندَ أيِّ مزوِّد، وأيُّ Kubernetes. ولكلِّ هدفٍ برهانٌ في CI على رأسِ كلِّ طلب، لا وصفٌ فقط.

## Decision

1. **صورةٌ واحدةٌ ببصمة.** تبني `image-supply-chain` صورةَ OCI واحدةً لكلِّ الأهداف، وتُنشَرُ بـ`@sha256` فقط. ويرفضُ `k8s-render.sh` ووحدةُ systemd الوسمَ المتحرّك. الإعدادُ من البيئةِ وحدَها، ولا ملفَّ إعدادٍ لكلِّ مزوِّد.
2. **الأسرارُ تحقنُها المنصّة.** في Compose: ملفّاتُ `secrets/` و`market.env` و`migrate.env` بوضعِ 0600، ولا تُتتبَّع. وفي Kubernetes: Secrets يُنشئُها `k8s-config.sh` من مجلّدٍ عندَ المشغِّل، أو أداةُ أسرارٍ يختارُها المالك. ولا `kind: Secret` في المستودع، ويفرضُ ذلك الحارس K4.
3. **الهجرةُ خطوةٌ منفصلة.** خدمةُ `migrate` في Compose وJob `migrate` في Kubernetes يعملان بدورِ `wasla_migrator` وحدَه، ويُنشئان جدولَ آثارِ رموزِ الخدمة (`scripts/deploy/provision-replay-table.mjs`)، فتغلقُ هذه الخطوةُ الفجوةَ G8 في LOCAL_HOSTING. وتعملُ الخدماتُ بـ`wasla_runtime` (DML فقط). ولا تبدأُ الخدماتُ قبلَ اكتمالِها: `service_completed_successfully` في Compose، و`wait --for=condition=complete` في Kubernetes.
4. **Caddy هي الحافّة.** ولا منفذَ منشورٌ غيرُ 80/443 في Compose. وفي Kubernetes: Ingress إلى الحافّةِ وحدَها، وكلُّ Service من نوع `ClusterIP`. والحافّةُ لا تكشفُ `/health` ولا `/ready` ولا `/metrics`.
5. **Prometheus عبرَ file_sd.** يكتبُ الـentrypoint ملفَّ `targets/wasla-services.json` (مجموعةُ أهدافٍ واحدةٌ بوسمِ `environment`) من `infra/observability/targets/<env>.targets`. والـentrypoint يُولِّدُه مرّةً عندَ الإقلاع، والمصدرُ مَخبوزٌ في الصورة، فتغييرُ المصدرِ يحتاجُ إعادةَ نشرِ حاويةِ Prometheus أو إعادةَ تشغيلِها. وfile_sd يلتقطُ حيًّا تعديلَ الـJSON المولَّدِ نفسِه فقط، ولا يبقى بعدَ إعادةِ التشغيل (تصحيحٌ بعدَ مراجعةٍ آليّة، CLM-0911). وأُزيلَ وسمُ `platform` القديم. والحارس `validate-observability-targets.sh` يرفضُ `static_configs` للخدمات (14/14 طفرة).
6. **الصحّةُ والإيقاف.** لكلِّ خدمةٍ `/health`، وتُعالِجُ SIGTERM بإيقافٍ نظيف. وفي Kubernetes: `terminationGracePeriodSeconds` وPDB وفحصا جاهزيّةٍ وحياة.
7. **ثلاثةُ أهداف:**

   | الهدف | المسار | البرهانُ في CI |
   |---|---|---|
   | خادمٌ منزليّ | `infra/compose/` مع `systemd/` | `deploy-compose-smoke` |
   | VPS عندَ أيِّ مزوِّد | `infra/compose/` نفسُه | `deploy-compose-smoke` (الصورةُ والملفّاتُ نفسُها) |
   | Kubernetes | `infra/kubernetes/{base,overlays/home,overlays/cloud}` | `deploy-k8s-smoke` (kind، `overlays/home`) |

   كلٌّ من الوظيفتين تشغّلُ الهجرة، ثم `/ready` (فحصُ الجاهزيّة)، ثم رحلةً ذهبيّة (`scripts/deploy/golden-journey.sh`). الرحلة: طلبٌ مُصادَقٌ بتوقيعِ خدمةٍ إلى متجرٍ ومنتجاته يُجابُ 200، والطلبُ بلا توقيعٍ 401، والرمزُ المُعادُ 401، والرمزُ المربوطُ بمسارٍ آخرَ 401.
8. **الحياد.** لا اسمَ مزوِّدٍ في `infra/` ولا `scripts/` ولا `packages/` ولا `services/`، ويفرضُه `validate-no-legacy-hosting.sh` (ADR-082). وطبقةُ `overlays/cloud` تفترضُ قاعدةً مُدارةً خارجَ العنقود، بلا اسمِ مزوِّد.
9. **الحارس `validate-kubernetes-manifests.sh`.** يعملُ على مُخرَجِ `kubectl kustomize` للطبقاتِ الخمس، ويرفقُ 16 طفرةً سلبيّة. يفحص:
   - K1: لا حاويةَ جذريّة، ولا تصعيد، ونظامُ الملفّاتِ للقراءة، و`drop ALL`.
   - K2: الصورُ ببصمةِ compose نفسِها.
   - K3: `WASLA_MARKET_IMAGE` عنصرٌ نائب.
   - K4: لا Secret ولا قيمةً سرّيّةً حرفيّة.
   - K5: سرُّ المهاجِرِ لـ`migrate` وحدَه.
   - K6: PDB وفحصا الجاهزيّةِ والحياة.
   - K7: منعٌ افتراضيٌّ للشبكة.
   - K8: `ClusterIP`، وIngress إلى الحافّةِ وحدَها.
   - K9: PSA `restricted`.
10. **الفحصانِ يُبلَّغانِ على كلِّ طلب (CLM-0924 · R13-GOV-07).** لا `paths` على `pull_request` في `deploy-smoke.yml`؛ الحارسُ `scripts/checks/deploy-smoke-scope.sh` يقرّرُ داخلَ الوظيفةِ تشغيلَ البرهانِ أو ختمَها ناجحةً، و`run=false` فقط لقائمةِ ملفّاتٍ مقروءةٍ لا يطابقُ منها شيء، وأيُّ خطأٍ ⇒ البرهانُ كاملًا. فحصٌ مقيَّدٌ بالمساراتِ لا يبدأُ فيُعلِّقُ الطلبَ إن صار مطلوبًا. اختبارُه الذاتيُّ في `scripts/verify.sh`.

## فجوات (معروفة، لا يغلقُها هذا القرار)

| # | الفجوة | المتابعة |
|---|---|---|
| F1 | kind لا يقيسُ مسارَ Ingress: البرهانُ يصلُ الحافّةَ عبرَ `port-forward` | عنقودٌ فيه متحكِّمُ Ingress، بعدَ اختيارِ المالك |
| F2 | ~~kindnet لا يفرضُ NetworkPolicy~~ **مُصحَّحٌ بالقياس (CLM-0911):** kindnet في kind v0.33.0 يفرضُها؛ `deploy-k8s-smoke` يقيسُ app → edge مرفوضًا مع ضابطٍ إيجابيٍّ app → search:8080 مسموح. يبقى مفتوحًا: إنفاذُ CNI الهدفِ السحابيّ | قياسٌ على CNI السحابة (F4) |
| F3 | marketplace بلا `/ready`، و`/search/ready` محميٌّ بنطاق، وفحصُ `/delivery/ready` غيرُ موصول. لذا فحصُ الجاهزيّةِ على `/health` | متابعةُ Market |
| F4 | `overlays/cloud` لم يُجرَّب على عنقودٍ حقيقيّ، ولم يجرِ نشرٌ حيٌّ لأيِّ هدف | قرارُ المالكِ بالخادمِ والإنفاق |
| F5 | جعلُ الوظيفتين فحصَين مطلوبَين تغييرٌ في ruleset بعدَ ثلاثِ مرّاتٍ خضراءَ متتالية | **BLOCKED على المالك** |

## Consequences

- لنقلِ Market إلى خادمٍ آخرَ تكفي بصمةُ الصورة، والأسرار، و`deploy.env` أو overlay، ولا يتغيّرُ شيءٌ في الشيفرة.
- أيُّ تغييرٍ في `infra/compose` أو `infra/kubernetes` أو `scripts/deploy` يمرُّ بالوظيفتين على رأسِ الطلب.
- الدليلُ التشغيليّ في `docs/14-runbooks/`: `DEPLOY_HOME_SERVER.md` و`DEPLOY_VPS.md` و`DEPLOY_KUBERNETES.md` و`DEPLOY_ROLLBACK.md`.
