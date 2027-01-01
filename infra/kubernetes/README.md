# infra/kubernetes — نشرُ WASLA Market على Kubernetes (CLM-0911 · ADR-083)

القرار: [ADR-083](../../docs/15-decisions/ADR-083-portable-deployment.md). والتشغيل: [`DEPLOY_KUBERNETES.md`](../../docs/14-runbooks/DEPLOY_KUBERNETES.md).
والبرهانُ الآليّ: `scripts/deploy/k8s-smoke.sh`، في سيرِ العمل `deploy-smoke.yml` وظيفةِ `deploy-k8s-smoke`، على kind بطبقةِ `overlays/home`.
والحارس: `scripts/checks/validate-kubernetes-manifests.sh`، ويُرفِقُ 16 طفرةً سلبيّة.

| المسار | المحتوى |
|---|---|
| `base/app/` | المساحةُ `wasla-market` بمستوى PSA `restricted`. وDeployment وService وPDB لكلٍّ من marketplace وsearch وdelivery. وحافّةُ Caddy ببصمةِ compose نفسِها وIngress إليها وحدَها. والسياسةُ الشبكيّة: منعٌ افتراضيّ، ثم DNS، ثم الحافّةُ إلى الخدمات، ثم الخدماتُ إلى القاعدة. |
| `base/migrate/` | Job `migrate`: هجرةُ الحزمِ الخمسِ بدورِ `wasla_migrator` (السرُّ `wasla-market-migrate` له وحدَه)، ثم جدولُ آثارِ رموزِ الخدمة. |
| `overlays/home/{db,migrate,app}` | خادمٌ واحد (k3s أو kind): PostgreSQL في StatefulSet بالبصمةِ نفسِها والأدوارِ الأربعةِ نفسِها، وIngress بصنفِ `traefik`. |
| `overlays/cloud/{migrate,app}` | قاعدةٌ مُدارةٌ خارجَ العنقود، ونسختان لكلِّ خدمة، وIngress بصنفِ `nginx`. |

الترتيبُ ثابت: الإعدادات، ثم `db` (منزليٌّ فقط)، ثم `migrate` حتّى `Complete`، ثم `app`.

```bash
export WASLA_MARKET_IMAGE=<registry>/wasla-market@sha256:<بصمة>   # الوسمُ المتحرّكُ يُرفَض
WASLA_K8S_SECRETS_DIR=<مجلّدٌ 0700 خارجَ المستودع> bash scripts/deploy/k8s-config.sh --with-db
bash scripts/deploy/k8s-render.sh infra/kubernetes/overlays/home/db | kubectl apply -f -
bash scripts/deploy/k8s-render.sh infra/kubernetes/overlays/home/migrate | kubectl apply -f -
kubectl -n wasla-market wait --for=condition=complete job/migrate --timeout=600s
bash scripts/deploy/k8s-render.sh infra/kubernetes/overlays/home/app | kubectl apply -f -
```

**لا Secret في المستودع.** `k8s-config.sh` يُنشئُها من ملفّاتٍ على جهازِ المشغِّل، أو تحقنُها المنصّة: External Secrets أو Sealed Secrets أو ما يقرّره المالك.
ويرفضُ الحارسُ أيَّ `kind: Secret` أو قيمةٍ سرّيّةٍ حرفيّة.

**ما لا يُدَّعى:** هذه الوثيقةُ ليست إعلانَ READY FOR LOCAL DEPLOYMENT، ولم يجرِ نشرٌ حيّ. وفي [ADR-083](../../docs/15-decisions/ADR-083-portable-deployment.md) §فجوات أربعُ فجواتٍ معروفة:

- مسارُ Ingress لا يقيسُه kind.
- kindnet في kind v0.33.0 يفرضُ NetworkPolicy، وقيسَ في `deploy-k8s-smoke`: app → edge مرفوض، وapp → search:8080 مسموح (ضابطٌ إيجابيّ). فالرحلةُ الذهبيّةُ تجري داخلَ حاضنةِ marketplace على `127.0.0.1:8080` لا عبرَ الحافّة.
- فحصُ الجاهزيّةِ على `/health` إلى أن يكتملَ `/ready`.
- البيئةُ السحابيّةُ لم تُجرَّب على عنقودٍ حقيقيّ.
