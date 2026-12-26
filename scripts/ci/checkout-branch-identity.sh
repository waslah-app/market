#!/usr/bin/env bash
# checkout-branch-identity.sh — يسمّي الفرعَ المحلّيَّ على الالتزامِ الذي سحبَه CI بـSHA الحدث (CLM-0854 · R3-S1).
#
# كانت وظائفُ `doc-coverage` و`governance-guard` و`verify` تسحبُ بـ`ref: ${{ github.head_ref || github.ref_name }}`
# — أي **باسمِ فرعٍ متحرّك** — لأنّ حرّاسَ الحوكمةِ (`validate-work-claims.sh` و`lib/state_sync.py` و`verify.sh`)
# تقرأُ `git rev-parse --abbrev-ref HEAD` وتربطُ التغييرَ بفرعٍ مُسمّى. والاسمُ قد يتقدّمُ بعدَ إطلاقِ الحدث،
# فيُفحَصُ التزامٌ غيرُ الذي أُطلقَ عليه الحدث (وهذا ما رصدَه CodeQL في `actions/untrusted-checkout`
# و`actions/cache-poisoning/poisonable-step` على `ci.yml`).
#
# الآن يُسحَبُ الالتزامُ بـSHA الحدثِ الثابت (`github.event.pull_request.head.sha || github.sha`)، وهذا السكربتُ
# **يسمّي الفرعَ المحلّيَّ** فقط على الالتزامِ نفسِه — لا جلبَ ولا سحبَ ولا تغييرَ للشجرة. فيبقى ما يراه
# الحرّاسُ كما كان (فرعٌ مُسمّى)، ويصيرُ ما يُفحَصُ هو التزامَ الحدثِ بعينِه. كلُّ تناقضٍ إخفاقٌ مغلق (خروج 1).
#
# المدخلات (من سيرِ العمل): CI_BRANCH (اسمُ الفرع: `github.head_ref || github.ref_name`) ·
#   CI_EXPECTED_SHA (الالتزامُ المتوقَّع: `github.event.pull_request.head.sha || github.sha`).
# لا يعملُ على `merge_group`: هناك يسمّي `scripts/ci/merge-queue-identity.sh` الفرعَ بعدَ قراءةِ الطلبِ المصطفّ.
set -euo pipefail

fail() { printf '::error::checkout-branch-identity: %s\n' "$1" >&2; exit 1; }

for v in CI_BRANCH CI_EXPECTED_SHA; do
  [[ -n "${!v:-}" ]] || fail "المتغيّرُ $v فارغ."
done

branch="${CI_BRANCH#refs/heads/}"
[[ "$CI_EXPECTED_SHA" =~ ^[0-9a-f]{40}$ ]] || fail "SHA المتوقَّعُ غيرُ صالح («$CI_EXPECTED_SHA»)."
git check-ref-format --branch "$branch" >/dev/null 2>&1 || fail "اسمُ الفرع «$branch» غيرُ صالح."
[[ "$branch" != -* ]] || fail "اسمُ الفرع «$branch» يبدأُ بشَرطة."
[[ "$branch" != gh-readonly-queue/* ]] || fail "مرجعُ طابورٍ («$branch») تسمّيه merge-queue-identity لا هذا السكربت."

head_now="$(git rev-parse HEAD)"
[[ "$head_now" == "$CI_EXPECTED_SHA" ]] || fail "HEAD المسحوبُ ($head_now) ليسَ التزامَ الحدث ($CI_EXPECTED_SHA)."

git checkout -q -B "$branch"
[[ "$(git rev-parse HEAD)" == "$CI_EXPECTED_SHA" ]] || fail "تغيّرَ الالتزامُ بعدَ التسمية."
[[ "$(git rev-parse --abbrev-ref HEAD)" == "$branch" ]] || fail "لم يُسمَّ الفرعُ المحلّيّ."

printf '✓ checkout-branch-identity: «%s» على %s\n' "$branch" "$CI_EXPECTED_SHA"
