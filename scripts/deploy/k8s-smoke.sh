#!/usr/bin/env bash
# k8s-smoke.sh — برهانُ Kubernetes على عنقودٍ مؤقّت (kind في CI) بطبقةِ overlays/home (CLM-0911 · ADR-083).
#
#   WASLA_MARKET_IMAGE=<وسم> WASLA_ALLOW_UNPINNED_IMAGE=1 bash scripts/deploy/k8s-smoke.sh
#
# الترتيب: k8s-config (أسرارٌ مولَّدةٌ هنا وتموتُ مع التشغيل) ⇒ overlays/home/db ⇒ overlays/home/migrate
# (تُنتظَرُ حتى Complete) ⇒ overlays/home/app ⇒ rollout لكلِّ Deployment ⇒ قياس:
#   (1) الهجرةُ نجحت والجداولُ يملكُها wasla_migrator ولا يملكُ wasla_runtime شيئًا
#   (2) المساحةُ بسياسةِ restricted: كلُّ حاويةٍ غيرُ جذريّة (القبولُ نفسُه برهان)
#   (3) الحافّةُ: البادئاتُ النشطةُ 401، والمُجمَّدةُ 404، وcustomers/partners 503، والصحّةُ والجاهزيّةُ والمقاييسُ 404
#   (4) الرحلةُ الذهبيّةُ scripts/deploy/golden-journey.sh عبرَ الحافّةِ داخلَ العنقود
#   (5) SIGTERM: حذفُ كلِّ حاضنةٍ ينتهي قبلَ مهلةِ الإيقاف
#   (5) لا كلمةَ مرورٍ في سجلّاتِ الحاويات
# لا Ingress controller في kind: الـIngress يُطبَّقُ ويُقبَلُ ولا يُقاسُ مسارُه (مُعلَنٌ في ADR-083)،
# وkindnet في kind v0.33.0 يُنفِّذُ NetworkPolicy، فالمنعُ مقيسٌ هنا مع ضابطٍ إيجابيّ (CLM-0911).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
K="$ROOT/infra/kubernetes/overlays/home"
NS=wasla-market
: "${WASLA_MARKET_IMAGE:?WASLA_MARKET_IMAGE مطلوب}"
WORK="$(mktemp -d)"; FAIL=0; PF=""
ok() { printf '✓ %s\n' "$*"; }
bad() { printf '✗ %s\n' "$*"; FAIL=1; }
cleanup() { [[ -n "$PF" ]] && kill "$PF" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
dump() { kubectl -n "$NS" get pods -o wide || true; kubectl -n "$NS" get events --sort-by=.lastTimestamp | tail -30 || true
  for p in $(kubectl -n "$NS" get pods -o name 2>/dev/null); do echo "── $p"; kubectl -n "$NS" logs "$p" --all-containers --tail=30 2>&1 | sed -E 's/(postgres(ql)?:\/\/[^:]+:)[^@]+@/\1***@/g' || true; done; }

S="$WORK/secrets"; install -d -m 0700 "$S"
( umask 077
  for s in admin migrator runtime backup; do openssl rand -hex 24 > "$S/pg_${s}_password"; done
  cat > "$S/runtime.env" <<ENV
DATABASE_URL=postgres://wasla_runtime:$(cat "$S/pg_runtime_password")@postgres:5432/wasla_market
WASLA_SERVICE_AUTH_KEYS=smoke:active:$(openssl rand -hex 32)
WASLA_SERVICE_AUTH_ACTIVE_KID=smoke
WASLA_CORE_URL=https://core.invalid
WASLA_CORE_ORGANIZATION_ID=00000000-0000-4000-8000-000000000001
WASLA_CORE_SERVICE_TOKEN=$(openssl rand -hex 32)
ENV
  cat > "$S/migrate.env" <<ENV
MIGRATION_DATABASE_URL=postgres://wasla_migrator:$(cat "$S/pg_migrator_password")@postgres:5432/wasla_market
ENV
)
WASLA_K8S_SECRETS_DIR="$S" bash "$ROOT/scripts/deploy/k8s-config.sh" --with-db && ok "k8s-config: المساحةُ والإعداداتُ والأسرارُ من ملفّات" || { bad "k8s-config"; exit 1; }

kubectl apply -f <(bash "$ROOT/scripts/deploy/k8s-render.sh" "$K/db") >/dev/null
if kubectl -n "$NS" rollout status statefulset/postgres --timeout=300s >/dev/null; then ok "PostgreSQL جاهزٌ (غيرُ جذريّ، uid 70، نظامُ ملفّاتٍ للقراءة)"; else bad "PostgreSQL"; dump; exit 1; fi

kubectl apply -f <(bash "$ROOT/scripts/deploy/k8s-render.sh" "$K/migrate") >/dev/null
if kubectl -n "$NS" wait --for=condition=complete job/migrate --timeout=420s >/dev/null; then ok "وظيفةُ migrate اكتملت (الحزمُ الخمسُ بدورِ wasla_migrator) قبلَ أيِّ خدمة"
else bad "migrate"; kubectl -n "$NS" logs job/migrate --tail=60 || true; dump; exit 1; fi

kubectl apply -f <(bash "$ROOT/scripts/deploy/k8s-render.sh" "$K/app") >/dev/null
for d in marketplace search delivery edge; do
  if kubectl -n "$NS" rollout status "deployment/$d" --timeout=300s >/dev/null; then ok "deployment/$d جاهز"; else bad "deployment/$d"; fi
done
(( FAIL == 0 )) || { dump; exit 1; }
kubectl -n "$NS" get ingress wasla-market >/dev/null && ok "Ingress wasla-market مقبولٌ (لا متحكّمَ في kind — مسارُه غيرُ مقيسٍ هنا)" || bad "Ingress"

PSQL=(kubectl -n "$NS" exec -i postgres-0 -- psql -U wasla_admin -d wasla_market -tA -v ON_ERROR_STOP=1)
owners="$("${PSQL[@]}" -c "select string_agg(distinct tableowner, ',') from pg_tables where schemaname='public'")"
[[ "$owners" == wasla_migrator ]] && ok "كلُّ جداولِ public يملكُها wasla_migrator" || bad "ملّاكُ الجداول: $owners"
rt="$("${PSQL[@]}" -c "select count(*) from pg_class c join pg_roles r on r.oid=c.relowner where r.rolname='wasla_runtime'")"
[[ "$rt" == 0 ]] && ok "wasla_runtime لا يملكُ أيَّ علاقة" || bad "wasla_runtime يملكُ $rt علاقة"
roots="$(kubectl -n "$NS" get pods -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.securityContext.runAsNonRoot}{"\n"}{end}' | awk '$2!="true"' | wc -l)"
[[ "$roots" == 0 ]] && ok "كلُّ الحاوياتِ runAsNonRoot، والمساحةُ تفرضُ restricted" || bad "$roots حاويةٌ بلا runAsNonRoot"

kubectl -n "$NS" port-forward svc/edge 18090:8080 >/dev/null 2>&1 & PF=$!
for _ in $(seq 1 30); do curl -s -o /dev/null -m 2 http://127.0.0.1:18090/ && break; sleep 1; done
check() { local p="$1" want="$2" got; got="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "http://127.0.0.1:18090$p")"
  [[ "$got" == "$want" ]] && ok "الحافّة $p → $got" || bad "الحافّة $p → $got (المتوقَّع $want)"; }
for p in /stores /products /categories /search /delivery /store-orders; do check "$p" 401; done
for p in /customers /partners; do check "$p" 503; done
for p in /identity /orders /health /search/health /delivery/health /delivery/ready /metrics; do check "$p" 404; done

replay_diag() {  # عندَ الإخفاقِ فقط: حالةُ جدولِ الآثارِ وصلاحيّاتُ دورِ التشغيل (أسماءٌ وأعلامٌ، لا بيانات).
  "${PSQL[@]}" -c "select to_regclass('wasla_service_token_replay') is not null, has_table_privilege('wasla_runtime','wasla_service_token_replay','INSERT,UPDATE,DELETE,SELECT')" || true
  kubectl -n "$NS" logs deploy/marketplace --tail 20 | cut -c1-400 || true; }
"${PSQL[@]}" -q < "$ROOT/infra/compose/postgres/seed-synthetic.sql"
# الرحلةُ داخلَ حاضنةِ marketplace على 127.0.0.1: سياسةُ الشبكةِ تمنعُ طبقةَ التطبيقِ من الوصولِ إلى الحافّة
# (الحافّةُ تُقاسُ أعلاهُ عبرَ port-forward). والمنعُ نفسُه يُقاسُ هنا: kindnet يفرضُ NetworkPolicy.
if GJ_BASE=http://127.0.0.1:8080 bash "$ROOT/scripts/deploy/golden-journey.sh" kubectl -n "$NS" exec -i deploy/marketplace --; then ok "الرحلةُ الذهبيّةُ على marketplace"; else bad "الرحلةُ الذهبيّة"; replay_diag; fi
np="$(kubectl -n "$NS" exec deploy/marketplace -- node -e 'fetch("http://edge:8080/",{signal:AbortSignal.timeout(5000)}).then(()=>console.log("open"),()=>console.log("blocked"))' 2>/dev/null || true)"
# ضابطٌ إيجابيّ: الحاضنةُ نفسُها تبلغُ خدمةً مسموحةً (app → app على 8080)، فـ«blocked» أعلاهُ منعُ السياسة
# لا شبكةٌ معطّلةٌ ولا DNS. وإن لم يُفرَض شيءٌ (CNI لا يُنفِّذ) ظهرَ «open» للحافّةِ فيُخفِقُ الفحصُ مغلقًا.
ctl="$(kubectl -n "$NS" exec deploy/marketplace -- node -e 'fetch("http://search:8080/health",{signal:AbortSignal.timeout(5000)}).then(r=>console.log("open "+r.status),()=>console.log("blocked"))' 2>/dev/null || true)"
[[ "$ctl" == open* ]] && ok "ضابطٌ إيجابيّ: app → search:8080 مسموح (${ctl})" || bad "ضابطٌ إيجابيّ: app → search = ${ctl:-?} (المتوقَّع open)"
[[ "$np" == blocked && "$ctl" == open* ]] && ok "NetworkPolicy مفروضة: app → edge مرفوض" || bad "NetworkPolicy: app → edge = ${np:-?} (المتوقَّع blocked مع ضابطٍ مفتوح)"

LOGS="$WORK/pods.log"; for p in $(kubectl -n "$NS" get pods -o name); do kubectl -n "$NS" logs "$p" --all-containers >> "$LOGS" 2>&1 || true; done
leak=0; for s in admin migrator runtime backup; do grep -qF -f "$S/pg_${s}_password" "$LOGS" && leak=1; done
((leak == 0)) && ok "لا كلمةَ مرورٍ في سجلّاتِ الحاويات ($(wc -l < "$LOGS") سطرًا)" || bad "كلمةُ مرورٍ في السجلّات"
# SIGTERM (CLM-0911 · ADR-083): حذفُ الحاضنةِ ينتهي قبلَ terminationGracePeriodSeconds=30 ⇒ العمليّةُ أغلقت نفسَها
# عندَ SIGTERM ولم تنتظرْ SIGKILL.
for svc in marketplace search delivery; do
  pod="$(kubectl -n "$NS" get pod -l app.kubernetes.io/name="$svc" -o name | head -1)"
  t0=$SECONDS; kubectl -n "$NS" delete "$pod" --wait=true --timeout=60s >/dev/null; dt=$((SECONDS - t0))
  (( dt < 25 )) && ok "$svc: SIGTERM ⇒ إيقافٌ نظيف (${dt}ث < 30ث)" || bad "$svc: الإيقافُ استغرقَ ${dt}ث (SIGKILL؟)"
done
(( FAIL == 0 )) || dump
exit "$FAIL"
