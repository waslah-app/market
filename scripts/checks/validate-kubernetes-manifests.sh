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
python3 "$ROOT/scripts/checks/lib/kubernetes_manifests_guard.py" "$ROOT" "${args[@]}"
