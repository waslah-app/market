#!/usr/bin/env bash
# k8s-render.sh — يُخرِجُ طبقةَ Kustomize بالصورةِ المُثبَّتة (CLM-0911 · ADR-083).
#
#   WASLA_MARKET_IMAGE=<registry/wasla-market@sha256:…> bash scripts/deploy/k8s-render.sh infra/kubernetes/overlays/home/app | kubectl apply -f -
#
# العنصرُ النائبُ WASLA_MARKET_IMAGE في base يُستبدَلُ بصورةٍ **ببصمة** (ما بنَتْه وفحصَتْه image-supply-chain)،
# ويُرفَضُ الوسمُ المتحرّك. الاستثناءُ الوحيد WASLA_ALLOW_UNPINNED_IMAGE=1 لبرهانِ kind في CI، حيث تُحمَّلُ
# الصورةُ المبنيّةُ في الوظيفةِ نفسِها بلا سجلٍّ فلا بصمةَ سجلٍّ لها.
#
# طبقاتُ cloud تحملُ العنصرَ النائبَ WASLA_DB_CIDR في NetworkPolicy (خروجُ 5432 إلى القاعدةِ المُدارة):
#   WASLA_DB_CIDR=10.0.0.0/24 WASLA_MARKET_IMAGE=… bash scripts/deploy/k8s-render.sh infra/kubernetes/overlays/cloud/app
# يُرفَضُ الإخراجُ إن غابَ، أو لم يكن شبكةَ IPv4/IPv6 صالحة، أو كانت بادئتُه أقصرَ من /8 (ومنها 0.0.0.0/0) — R12-176-01.
set -euo pipefail
DIR="${1:?usage: k8s-render.sh <kustomize dir>}"
IMG="${WASLA_MARKET_IMAGE:?WASLA_MARKET_IMAGE مطلوبٌ — وسمٌ ببصمةٍ من image-supply-chain}"
if [[ ! "$IMG" =~ @sha256:[0-9a-f]{64}$ ]] && [[ "${WASLA_ALLOW_UNPINNED_IMAGE:-0}" != 1 ]]; then
  echo "k8s-render: WASLA_MARKET_IMAGE ليست مُثبَّتةً ببصمة (@sha256:…) — رفض" >&2; exit 1
fi
[[ "$IMG" =~ ^[A-Za-z0-9./:@_-]+$ ]] || { echo "k8s-render: اسمُ صورةٍ غيرُ صالح" >&2; exit 1; }
OUT="$(kubectl kustomize "$DIR")"
grep -q 'image: WASLA_MARKET_IMAGE' <<<"$OUT" || [[ "$DIR" == */db ]] || { echo "k8s-render: لا عنصرَ نائبَ في $DIR" >&2; exit 1; }
if grep -q 'cidr: WASLA_DB_CIDR' <<<"$OUT"; then
  CIDR="${WASLA_DB_CIDR:-}"
  [[ -n "$CIDR" ]] || { echo "k8s-render: $DIR يحتاجُ WASLA_DB_CIDR (شبكةَ القاعدةِ المُدارة) — رفض" >&2; exit 1; }
  python3 -c 'import ipaddress,sys
n=ipaddress.ip_network(sys.argv[1],strict=True)
sys.exit(0 if n.prefixlen>=8 and not n.is_unspecified else 1)' "$CIDR" 2>/dev/null \
    || { echo "k8s-render: WASLA_DB_CIDR ليست شبكةً ضيّقةً صالحة (البادئةُ ≥ /8، ولا 0.0.0.0/0) — رفض" >&2; exit 1; }
  OUT="${OUT//cidr: WASLA_DB_CIDR/cidr: $CIDR}"
fi
grep -q 'WASLA_DB_CIDR' <<<"$OUT" && { echo "k8s-render: بقيَ عنصرٌ نائبٌ WASLA_DB_CIDR — رفض" >&2; exit 1; }
printf '%s\n' "${OUT//image: WASLA_MARKET_IMAGE/image: $IMG}"
