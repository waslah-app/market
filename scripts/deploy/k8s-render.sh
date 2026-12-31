#!/usr/bin/env bash
# k8s-render.sh — يُخرِجُ طبقةَ Kustomize بالصورةِ المُثبَّتة (CLM-0911 · ADR-083).
#
#   WASLA_MARKET_IMAGE=<registry/wasla-market@sha256:…> bash scripts/deploy/k8s-render.sh infra/kubernetes/overlays/home/app | kubectl apply -f -
#
# العنصرُ النائبُ WASLA_MARKET_IMAGE في base يُستبدَلُ بصورةٍ **ببصمة** (ما بنَتْه وفحصَتْه image-supply-chain)،
# ويُرفَضُ الوسمُ المتحرّك. الاستثناءُ الوحيد WASLA_ALLOW_UNPINNED_IMAGE=1 لبرهانِ kind في CI، حيث تُحمَّلُ
# الصورةُ المبنيّةُ في الوظيفةِ نفسِها بلا سجلٍّ فلا بصمةَ سجلٍّ لها.
set -euo pipefail
DIR="${1:?usage: k8s-render.sh <kustomize dir>}"
IMG="${WASLA_MARKET_IMAGE:?WASLA_MARKET_IMAGE مطلوبٌ — وسمٌ ببصمةٍ من image-supply-chain}"
if [[ ! "$IMG" =~ @sha256:[0-9a-f]{64}$ ]] && [[ "${WASLA_ALLOW_UNPINNED_IMAGE:-0}" != 1 ]]; then
  echo "k8s-render: WASLA_MARKET_IMAGE ليست مُثبَّتةً ببصمة (@sha256:…) — رفض" >&2; exit 1
fi
[[ "$IMG" =~ ^[A-Za-z0-9./:@_-]+$ ]] || { echo "k8s-render: اسمُ صورةٍ غيرُ صالح" >&2; exit 1; }
OUT="$(kubectl kustomize "$DIR")"
grep -q 'image: WASLA_MARKET_IMAGE' <<<"$OUT" || [[ "$DIR" == */db ]] || { echo "k8s-render: لا عنصرَ نائبَ في $DIR" >&2; exit 1; }
printf '%s\n' "${OUT//image: WASLA_MARKET_IMAGE/image: $IMG}"
