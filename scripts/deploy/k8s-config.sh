#!/usr/bin/env bash
# k8s-config.sh — يُنشئُ ما لا يُكتَبُ في المستودع: المساحةَ، وإعداداتِ الحافّةِ والتهيئةِ من الملفّاتِ
# المرجعيّةِ نفسِها، والأسرارَ من مجلّدٍ على جهازِ المشغِّل (CLM-0911 · ADR-083).
#
#   WASLA_K8S_SECRETS_DIR=<مجلّد> bash scripts/deploy/k8s-config.sh [--with-db]
#   bash scripts/deploy/k8s-config.sh --external-secrets [--with-db]
#
# --external-secrets: الأسرارُ يضعُها مديرُ أسرارٍ خارجيٌّ بالأسماءِ نفسِها، فلا يُقرأُ مجلّدٌ ولا يُكتَبُ Secret
#   أبدًا (حتّى لا تُطغى قيمٌ محلّيّةٌ على كائنٍ يملكُه غيرُه). تُنشأُ المساحةُ والـConfigMap وحدَها، ثمَّ يُفحَصُ
#   وجودُ الأسرارِ المطلوبةِ بالاسمِ فقط، ويخرجُ بغيرِ صفرٍ إن غابَ أحدُها.
#
# المجلّد (خارجَ المستودع، 0700):
#   runtime.env   → Secret wasla-market-runtime  (DATABASE_URL · WASLA_SERVICE_AUTH_* · WASLA_CORE_*)
#   migrate.env   → Secret wasla-market-migrate  (MIGRATION_DATABASE_URL وحدَه)
#   pg_admin_password · pg_migrator_password · pg_runtime_password · pg_backup_password
#                 → Secret wasla-postgres (مع --with-db فقط: overlays/home/db)
# لا يطبعُ قيمةً: kubectl يقرأُ الملفّاتِ مباشرةً، والمُخرَجُ أسماءُ الكائناتِ وحدَها.
# ConfigMap wasla-edge من infra/compose/Caddyfile، وwasla-postgres-init من infra/compose/postgres/10-roles.sh
# وinfra/db/roles/least-privilege.sql — مصدرٌ واحدٌ لكلِّ هدف، لا نسخةَ ثانية.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NS=wasla-market  # ثابتٌ كما في base/app/namespace.yaml
WITH_DB=0; EXTERNAL=0
for a in "$@"; do case "$a" in
  --with-db) WITH_DB=1 ;;
  --external-secrets) EXTERNAL=1 ;;
  *) echo "k8s-config: وسيطٌ مجهول: $a" >&2; exit 2 ;;
esac; done
if (( EXTERNAL )); then
  [[ -z "${WASLA_K8S_SECRETS_DIR:-}" ]] || { echo "k8s-config: --external-secrets مع WASLA_K8S_SECRETS_DIR متناقضان — لا يُكتَبُ Secret في هذا الوضع" >&2; exit 2; }
else S="${WASLA_K8S_SECRETS_DIR:?WASLA_K8S_SECRETS_DIR مطلوب (أو --external-secrets)}"; fi
apply() { kubectl apply -f - >/dev/null; }
need() { [[ -s "$S/$1" ]] || { echo "k8s-config: $S/$1 غائبٌ أو فارغ" >&2; exit 1; }; }
if (( EXTERNAL )); then
  kubectl apply -f "$ROOT/infra/kubernetes/base/app/namespace.yaml" >/dev/null
  kubectl -n "$NS" create configmap wasla-edge --from-file=Caddyfile="$ROOT/infra/compose/Caddyfile" --dry-run=client -o yaml | apply
  want=(wasla-market-runtime wasla-market-migrate)
  if (( WITH_DB )); then
    kubectl -n "$NS" create configmap wasla-postgres-init \
      --from-file=10-roles.sh="$ROOT/infra/compose/postgres/10-roles.sh" \
      --from-file=least-privilege.sql="$ROOT/infra/db/roles/least-privilege.sql" --dry-run=client -o yaml | apply
    want+=(wasla-postgres)
  fi
  missing=(); for n in "${want[@]}"; do kubectl -n "$NS" get secret "$n" -o name >/dev/null 2>&1 || missing+=("$n"); done
  echo "k8s-config (external-secrets): namespace/$NS · configmap/wasla-edge$( ((WITH_DB)) && echo ' · configmap/wasla-postgres-init') · لم يُكتَبْ Secret"
  ((${#missing[@]} == 0)) || { echo "k8s-config: أسرارٌ غائبةٌ يضعُها مديرُ الأسرار: ${missing[*]}" >&2; exit 1; }
  exit 0
fi
need runtime.env; need migrate.env
grep -q '^MIGRATION_DATABASE_URL=' "$S/migrate.env" || { echo "k8s-config: migrate.env بلا MIGRATION_DATABASE_URL" >&2; exit 1; }
! grep -q '^MIGRATION_DATABASE_URL=' "$S/runtime.env" || { echo "k8s-config: runtime.env يحملُ MIGRATION_DATABASE_URL — رابطُ المهاجِرِ لا يراه التشغيل" >&2; exit 1; }
kubectl apply -f "$ROOT/infra/kubernetes/base/app/namespace.yaml" >/dev/null
kubectl -n "$NS" create configmap wasla-edge --from-file=Caddyfile="$ROOT/infra/compose/Caddyfile" --dry-run=client -o yaml | apply
kubectl -n "$NS" create secret generic wasla-market-runtime --from-env-file="$S/runtime.env" --dry-run=client -o yaml | apply
kubectl -n "$NS" create secret generic wasla-market-migrate --from-env-file="$S/migrate.env" --dry-run=client -o yaml | apply
if (( WITH_DB )); then
  for f in pg_admin_password pg_migrator_password pg_runtime_password pg_backup_password; do need "$f"; done
  kubectl -n "$NS" create configmap wasla-postgres-init \
    --from-file=10-roles.sh="$ROOT/infra/compose/postgres/10-roles.sh" \
    --from-file=least-privilege.sql="$ROOT/infra/db/roles/least-privilege.sql" --dry-run=client -o yaml | apply
  kubectl -n "$NS" create secret generic wasla-postgres \
    --from-file="$S/pg_admin_password" --from-file="$S/pg_migrator_password" \
    --from-file="$S/pg_runtime_password" --from-file="$S/pg_backup_password" --dry-run=client -o yaml | apply
fi
echo "k8s-config: namespace/$NS · configmap/wasla-edge · secret/wasla-market-runtime · secret/wasla-market-migrate$( ((WITH_DB)) && echo ' · configmap/wasla-postgres-init · secret/wasla-postgres')"
