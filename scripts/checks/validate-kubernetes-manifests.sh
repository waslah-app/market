#!/usr/bin/env bash
# validate-kubernetes-manifests.sh — حارسُ infra/kubernetes (CLM-0911 · ADR-083). المنطقُ والطفراتُ في
# scripts/checks/lib/kubernetes_manifests_guard.py. يحتاجُ kubectl (مُثبَّتٌ على مُشغِّلاتِ CI)؛ وفي CI
# غيابُه فشل، ومحليًّا يُعلَنُ التخطّي صراحةً (لا نجاحَ صامت).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if ! command -v kubectl >/dev/null 2>&1; then
  if [[ -n "${CI:-}" ]]; then echo "  ✗ kubernetes: kubectl غائبٌ في CI" >&2; exit 1; fi
  echo "  • kubernetes: kubectl غيرُ متاحٍ محليًّا — تخطٍّ مُعلَن (يُفرَضُ في CI)"; exit 0
fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
args=()
for l in home/db home/migrate home/app cloud/migrate cloud/app; do
  f="$T/${l//\//_}.yaml"
  kubectl kustomize "$ROOT/infra/kubernetes/overlays/$l" > "$f" || { echo "  ✗ kubernetes: تعذّرَ إخراجُ overlays/$l" >&2; exit 1; }
  args+=("overlays/$l=$f")
done
python3 "$ROOT/scripts/checks/lib/kubernetes_manifests_guard.py" "$ROOT" "${args[@]}" || exit 1
# R1–R4 (R12-176-01): k8s-render.sh يرفضُ طبقةَ cloud بلا WASLA_DB_CIDR أو بـ0.0.0.0/0، ويُخرِجُها بالشبكةِ المُعطاةِ وحدَها.
IMG="x/wasla-market@sha256:$(printf '0%.0s' $(seq 64))"; R="$ROOT/scripts/deploy/k8s-render.sh"; rf=0
for l in cloud/app cloud/migrate; do
  D="$ROOT/infra/kubernetes/overlays/$l"
  env -u WASLA_DB_CIDR WASLA_MARKET_IMAGE="$IMG" bash "$R" "$D" >/dev/null 2>&1 && { echo "  ✗ R1 $l: أُخرِجَت بلا WASLA_DB_CIDR" >&2; rf=1; }
  WASLA_DB_CIDR=0.0.0.0/0 WASLA_MARKET_IMAGE="$IMG" bash "$R" "$D" >/dev/null 2>&1 && { echo "  ✗ R2 $l: قُبِلَت 0.0.0.0/0" >&2; rf=1; }
  WASLA_DB_CIDR=10.0.0.0/4 WASLA_MARKET_IMAGE="$IMG" bash "$R" "$D" >/dev/null 2>&1 && { echo "  ✗ R3 $l: قُبِلَت بادئةٌ أقصرُ من /8" >&2; rf=1; }
  out="$(WASLA_DB_CIDR=10.0.0.0/24 WASLA_MARKET_IMAGE="$IMG" bash "$R" "$D")" || { echo "  ✗ R4 $l: رُفِضَت 10.0.0.0/24" >&2; rf=1; }
  c="$(grep -o 'cidr: .*' <<<"$out" | sort -u | tr '\n' ' ')"
  [[ "$c" == "cidr: 10.0.0.0/24 " ]] || { echo "  ✗ R4 $l: الشبكاتُ المُخرَجة [$c]" >&2; rf=1; }
done
[[ $rf == 0 ]] && echo "  ✓ k8s-render: طبقتا cloud تُرفضانِ بلا WASLA_DB_CIDR وبـ0.0.0.0/0 و/4، وتُخرَجانِ بـ10.0.0.0/24 وحدَها (R1–R4)"
exit $rf
