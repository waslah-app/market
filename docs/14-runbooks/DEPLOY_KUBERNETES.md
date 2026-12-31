# DEPLOY_KUBERNETES — تشغيلُ Market على Kubernetes (CLM-0911 · ADR-083)

> ليس إعلانَ READY FOR LOCAL DEPLOYMENT. البرهانُ المقيسُ هو `deploy-k8s-smoke` على kind بطبقةِ `overlays/home`.
> و`overlays/cloud` لم تُجرَّب على عنقودٍ حقيقيّ (ADR-083، الفجوة F4).

## الطبقات

| الطبقة | متى |
|---|---|
| `overlays/home/{db,migrate,app}` | عقدةٌ واحدة (k3s أو kind)، وPostgreSQL داخلَ العنقود |
| `overlays/cloud/{migrate,app}` | قاعدةٌ مُدارةٌ خارجَ العنقود، ونسختان لكلِّ خدمة |

## 1. الإعدادُ والأسرار

مجلّدٌ بوضعِ 0700 خارجَ المستودع، فيه:

- `runtime.env`: `DATABASE_URL` بدورِ `wasla_runtime`، و`WASLA_SERVICE_AUTH_*`، و`WASLA_CORE_*`.
- `migrate.env`: `MIGRATION_DATABASE_URL` وحدَه، بدورِ `wasla_migrator`.
- **للمنزليِّ فقط:** `pg_{admin,migrator,runtime,backup}_password`.

```bash
WASLA_K8S_SECRETS_DIR=<المجلّد> bash scripts/deploy/k8s-config.sh --with-db   # للسحابيّ: بلا --with-db
```

- **مع أداةِ أسرار:** إن أدارت الأسرارَ أداةٌ في العنقود (قرارُ المالك)، فتُنشئُ الكائناتِ `wasla-market-runtime` و`wasla-market-migrate` و`wasla-postgres` بالأسماءِ نفسِها، ويُتخطّى الجزءُ الخاصُّ بالأسرارِ من السكربت.
- **في السحابيّ:** تُنشأُ الأدوارُ على القاعدةِ المُدارةِ مرّةً بـ`infra/db/roles/least-privilege.sql`.
- **شبكةُ القاعدةِ في السحابيّ (إلزاميّة):** طبقتا `overlays/cloud` تحملانِ العنصرَ النائبَ `WASLA_DB_CIDR` في خروجِ 5432، ولا تحملانِ `0.0.0.0/0`. اضبطْ `WASLA_DB_CIDR` على الشبكةِ الخاصّةِ للقاعدةِ المُدارة، مثلًا `WASLA_DB_CIDR=10.0.0.0/24`، قبلَ `scripts/deploy/k8s-render.sh`. الأداةُ ترفضُ الإخراجَ إن غابَ، أو لم يكن شبكةً صالحة، أو كانت بادئتُه أقصرَ من /8، ويفرضُ ذلك `scripts/checks/validate-kubernetes-manifests.sh` (K10 وR1–R4، R12-176-01).

## 2. النشر

```bash
export WASLA_MARKET_IMAGE=<registry>/wasla-market@sha256:<بصمة>
R=scripts/deploy/k8s-render.sh; O=infra/kubernetes/overlays/home
bash $R $O/db | kubectl apply -f -  &&  kubectl -n wasla-market rollout status statefulset/postgres --timeout=300s
kubectl -n wasla-market delete job migrate --ignore-not-found
bash $R $O/migrate | kubectl apply -f -  &&  kubectl -n wasla-market wait --for=condition=complete job/migrate --timeout=600s
bash $R $O/app | kubectl apply -f -
for d in marketplace search delivery edge; do kubectl -n wasla-market rollout status deploy/$d --timeout=300s; done
```

## 3. التحقّق

- **الرحلةُ الذهبيّة:** `GJ_BASE=http://127.0.0.1:8080 bash scripts/deploy/golden-journey.sh kubectl -n wasla-market exec -i deploy/marketplace --`. على `127.0.0.1` داخلَ الحاضنة لا `edge:8080`: سياسةُ الشبكةِ تمنعُ طبقةَ التطبيقِ من الحافّة، وهذا مقصود. والحافّةُ تُقاسُ من الخارجِ عبرَ `kubectl port-forward`.
- **الحافّة:** Ingress إلى `edge` وحدَها. `/health` من الخارجِ 404.
- **السياسةُ الشبكيّة:** تحتاجُ CNI يفرضُها (ADR-083، الفجوة F2).

## 4. التحديث والرجوع

- **التحديث:** بصمةٌ جديدة، ثم الخطوةُ 2 من `migrate`.
- **الرجوعُ عن الصورة:** `kubectl -n wasla-market rollout undo deploy/<d>`. التفاصيلُ والقاعدةُ في [`DEPLOY_ROLLBACK.md`](./DEPLOY_ROLLBACK.md).
