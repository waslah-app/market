#!/usr/bin/env bash
# validate-work-claims.sh — منع تكرار العمل بين جهتين عبر حجز النطاق.
# القاعدة: docs/00-rules/WORK_CLAIM_RULE.md · السجل: docs/16-progress/WORK_CLAIMS.md
#
# الاستخدام:
#   bash scripts/checks/validate-work-claims.sh [OLD_REF] [NEW_REF]
# بلا وسائط: يتحقق من سلامة السجل فقط (بنية + تقاطع + انتهاء)، بلا فحص الملفات المُعدّلة.
#
# fail-closed: أي خطأ غير متوقع = رفض.
set -euo pipefail

CLAIMS="docs/16-progress/WORK_CLAIMS.md"
BOARD="docs/16-progress/LAUNCH_EXECUTION_BOARD.md"
MAX_TTL_DAYS=14

# سجلات مشتركة يكتب فيها الجميع بحكم القاعدة — مستثناة من فحص التقاطع والاحتواء.
#
# هذه القائمة **واحدة في ثلاثة مواضع** ويجب أن تبقى متطابقة حرفاً بحرف:
#   1) هذا المصفوف
#   2) LEDGER_ONLY_PATHS في scripts/checks/require-doc-update.sh
#   3) كتلة «مسارات مستثناة من فحص التقاطع» في docs/16-progress/WORK_CLAIMS.md
# قبل M0-12 كانت الثلاثةُ بثلاثِ قوائم: هذا المصفوف يستثني WORK_INDEX ولا يستثني
# MASTER_PROGRESS، والوثيقةُ تفعل العكس، و`require-doc-update.sh` يستثني الخمسةَ.
# فمَن اتَّبع الوثيقةَ وحدَّث MASTER_PROGRESS.md رُفض دفعُه بتقاطعٍ لا ذنبَ له فيه.
# القرار (مالك البرنامج · M0-12): الخمسةُ كلُّها مستثناة، لأنّ القاعدةَ نفسَها تُلزم
# الجميعَ بتحديثها، ومنعُ ما تُلزم به يعني منعَ الالتزام بالقاعدة.
SHARED_LEDGERS=(
  "docs/16-progress/TASK_LOG.md"
  "docs/16-progress/LAUNCH_EXECUTION_BOARD.md"
  "docs/16-progress/WORK_CLAIMS.md"
  "docs/16-progress/WORK_INDEX.md"
  "docs/16-progress/MASTER_PROGRESS.md"
)

# مرشِّحُ «التغييراتِ التي تُوجب حجزاً» — **مصدرُه واحدٌ** في lib/meaningful-paths.sh (M0-15).
#
# M0-14: كان المرشِّحُ **لا يشمل `docs/` إطلاقاً**، فتعديلٌ يقتصر على وثائقَ يخرج
# المدقِّقُ فيه بـ«لا تغييرات ذات معنى تُوجب حجزاً» **قبلَ أن يبحثَ عن حجزٍ للفرعِ
# أصلاً** — مُثبَتٌ بالسبر: فرعٌ بلا أيِّ حجزٍ يُعدِّل `WORK_CLAIM_RULE.md` مرَّ برمزِ
# خروجٍ `0`. أي أنّ منعَ التكرارِ كان يحمي `services/` و`scripts/` ولا يحمي `docs/`.
#
# M0-15: وكان مكتوباً **مرتَّينِ حرفيّاً** هنا وفي require-doc-update.sh بلا حارسِ
# تطابقٍ — وذلك عينُ سببِ انحرافِ `docs/` أعلاه. فصار المصدرُ واحداً يُستدعى بـsource،
# والحالةُ التي تُثبت أنّ المدقِّقَين يحكمان الحكمَ نفسَه في test-governance.sh.
#
# والاستثناءُ الذي لا يجوز أن يسقط: السجلاتُ المشتركةُ الخمسةُ (`SHARED_LEDGERS`).
# القاعدةُ نفسُها تُلزم **كلَّ** دافعٍ بتحديثِها، فلو أوجبت حجزاً لَصار كلُّ توثيقٍ
# مستحيلاً بلا حجزٍ سابق. ولا تُكتب هنا قائمةٌ ثانيةٌ لها: يُرشَّح بـ`is_shared()`
# على المصفوفِ الواحدِ أعلاه، فلا يُخلَق موضعُ انحرافٍ خامس.
# shellcheck source=lib/meaningful-paths.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/meaningful-paths.sh"
MEANINGFUL="$MEANINGFUL_PATHS"

fail() { printf '\n\033[31m✗ رفض حجز العمل:\033[0m %s\n' "$1" >&2; exit 1; }
info() { printf '  %s\n' "$1"; }
ok()   { printf '\033[32m✓\033[0m %s\n' "$1"; }

[[ -f "$CLAIMS" ]] || fail "السجل غير موجود: $CLAIMS — راجع docs/00-rules/WORK_CLAIM_RULE.md"
[[ -f "$BOARD"  ]] || fail "اللوحة غير موجودة: $BOARD"

printf '\n\033[1m=== فحص حجوزات العمل ===\033[0m\n'

TODAY="$(date -u +%Y-%m-%d)"

# ── استخراج الحجوزات النشطة ─────────────────────────────────────────────
# صيغة الصف: | CLM-#### | Work Item | Owner | Branch | Scope Paths | Started | Expires | Status |
# القارئُ **واحدٌ** لا اثنانِ (M0-38): `lib/claims_rows.sh` يُستعملُ هنا وفي
# `validate-claim-freshness.sh` — فلا يفترقُ مدقِّقانِ في قراءةِ سجلٍّ واحدٍ.
# shellcheck source=lib/claims_rows.sh
_ROWS_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/claims_rows.sh"
[[ -r "$_ROWS_LIB" ]] || fail "قارئُ صفوفِ الحجوزاتِ غيرُ موجودٍ: $_ROWS_LIB (fail-closed)"
source "$_ROWS_LIB"
declare -F claims_active_rows >/dev/null || fail "قارئُ الحجوزاتِ لم يُعرِّفْ claims_active_rows (fail-closed)"
ACTIVE_TSV="$(mktemp)"; trap 'rm -f "$ACTIVE_TSV"' EXIT
claims_active_rows "$CLAIMS" | cut -f1-7 > "$ACTIVE_TSV"

ACTIVE_COUNT="$(wc -l < "$ACTIVE_TSV" | tr -d ' ')"
info "حجوزات نشطة: $ACTIVE_COUNT"

# M0-13 + M0-20: تطبيعُ المالكِ إلى **الجهةِ المسؤولة**.
#
# الشرطُ 6 في WORK_CLAIM_RULE.md يُلزم الوكيلَ الآليَّ بمسؤولٍ بشريٍّ بصيغة
# `@handle (agent:<name>)`. وكان فحصُ التقاطعِ يقارن عمودَ المالكِ **حرفيّاً**،
# فيُقرأ `@uxxxu (agent:computer)` جهةً مختلفةً عن `@uxxxu` ويُرفض تقاطعُ نطاقِ الوكيلِ
# مع نطاقِ صاحبِه — أي أنّ **القاعدةَ تُلزم بصيغةٍ يُعاقب عليها الفحص**. والأثرُ المرصود:
# CLM-0005 و CLM-0006 اضطُرّا إلى تسميةِ السجلاتِ المشتركةِ فرداً فرداً بدلَ
# `docs/16-progress/`، وكلُّ حجزِ وكيلٍ لاحقٍ يتعثّر في الشيءِ نفسِه.
#
# الجهةُ المسؤولةُ هي المقبضُ البشريُّ: ما قبل ` (agent:`. الوكيلُ يعمل **باسمِ** صاحبِه
# لا بصفتِه جهةً ثانية، فتقاطعُهما مسؤوليّةُ صاحبِ المقبضِ الواحد — وهي نفسُ عِلّةِ
# استثناءِ «نفس المالك» أصلاً.
#
# M0-20: التطبيعُ نفسُه صار يُستعمل أيضًا في فحصِ الحجزِ المزدوجِ (أدناه) — فلا
# يُرفضُ عنصرُ العملِ نفسُه لحملِه على فرعَينِ مُكدَّسَينِ **إلّا إنِ اختلفتِ الجهةُ**.
# كان الفحصُ يرفضُ أيَّ عنصرَينِ متطابقَينِ بلا نظرٍ للمالكِ، فيمنعُ جهةً واحدةً من
# عملٍ متفرّع، فصار يقرأ الجهةَ بعدَ تطبيعِها: نفسُ العنصرِ + نفسُ الجهةِ = مسموح،
# ونفسُ العنصرِ + جهتُانِ مختلفتُانِ = مرفوض.
#
# ما لم يتغيّر: التحقّقُ من صيغةِ المالكِ (أدناه) يبقى على النصِّ الكاملِ، فالصيغةُ
# ما زالت إلزاميّةً ولا يُقبل مالكٌ بلا `@`. والتطبيعُ **في مقارنةِ الجهتَينِ وحدَه**
# ولا يُوسَّع إلى غيره. ويُثبت الاتّجاهَين في test-governance.sh: أنّ الوكيلَ وصاحبَه
# جهةٌ واحدة، **وأنّ مالكَينِ مختلفَينِ حقّاً ما زال تقاطعُهما مرفوضاً** — لئلّا يكون هذا
# تعطيلاً للفحصِ في ثوبِ تطبيع.
owner_party() {
  local o="$1"
  o="${o%% (agent:*}"          # يقصُّ من أوّلِ ' (agent:' إلى آخرِ النصّ
  printf '%s' "$(echo "$o" | xargs)"
}

# ── 1) سلامة كل سطر نشط ─────────────────────────────────────────────────
declare -A seen_party=()
while IFS=$'\t' read -r cid item owner branch scope started expires; do
  [[ -n "${cid:-}" ]] || continue

  # 2) عنصر عمل صالح وموجود في اللوحة
  [[ "$item" =~ ^M[0-9]+-[0-9A-Za-z]+$ ]] \
    || fail "$cid: عنصر العمل «$item» لا يطابق الصيغة M<رقم>-<معرّف> (مثل M5-12)."
  grep -qE "^\| *${item} *\|" "$BOARD" \
    || fail "$cid: عنصر العمل «$item» غير موجود في $BOARD — أضف الصف قبل الحجز."

  # 6) مالك بشري
  [[ -n "$owner" && "$owner" != "—" ]] || fail "$cid: عمود المالك فارغ. لا حجز بلا مالك."
  [[ "$owner" == @* ]] || fail "$cid: المالك «$owner» يجب أن يبدأ بـ@ (وللوكيل: '@handle (agent:<name>)')."

  [[ -n "$branch" && "$branch" != "—" ]] || fail "$cid: عمود الفرع فارغ."
  [[ -n "$scope"  && "$scope"  != "—" ]] || fail "$cid: عمود مسارات النطاق فارغ."

  # 5) التاريخ والمهلة
  [[ "$started" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "$cid: تاريخ البدء «$started» ليس YYYY-MM-DD."
  [[ "$expires" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "$cid: تاريخ الانتهاء «$expires» ليس YYYY-MM-DD."
  s_ep="$(date -u -d "$started" +%s 2>/dev/null || fail "$cid: تاريخ بدء غير صالح: $started")"
  e_ep="$(date -u -d "$expires" +%s 2>/dev/null || fail "$cid: تاريخ انتهاء غير صالح: $expires")"
  t_ep="$(date -u -d "$TODAY"   +%s)"
  (( e_ep > s_ep )) || fail "$cid: تاريخ الانتهاء ليس بعد تاريخ البدء."
  ttl=$(( (e_ep - s_ep) / 86400 ))
  (( ttl <= MAX_TTL_DAYS )) || fail "$cid: المهلة $ttl يوماً تتجاوز الحد الأقصى $MAX_TTL_DAYS يوماً. قسّم العمل."
  (( e_ep >= t_ep )) || fail "$cid: الحجز منتهٍ ($expires < $TODAY). حرّره أو مدّده بإدخال في TASK_LOG.md."

  # 1-مكرر) حجز مزدوج لنفس عنصر العمل لجهة مختلفة (M0-20)
  #
  # كان هذا الفحصُ يرفض أيَّ عنصرَينِ متطابقَينِ بلا نظرٍ للمالكِ، فيمنعُ جهةً واحدةً
  # من حملِ عنصرِ العملِ نفسِه على فرعَينِ مُكدَّسَين (وكيلٌ وصاحبُه، أو نفسُ البشريِّ على
  # أكثرَ من فرعٍ متتالٍ)، وهو عملٌ مشروعٌ. فصار يقرأ **الجهةَ** بعدَ تطبيعِها (M0-13):
  # نفسُ العنصرِ بنفسِ الجهةِ = حجزٌ مسموحٌ (فرعانِ مُكدَّسانِ لمسؤولٍ واحد)، ونفسُ
  # العنصرِ بجهتَينِ مختلفتَينِ = تكرارٌ مرفوضٌ. لا يُلغى الفحصُ بل يُضيَّقُ، ويبقى
  # التحقّقُ من صيغةِ المالكِ (أعلاه) على النصِّ الكاملِ. يُثبتُ الاتّجاهَين في
  # test-governance.sh بطفرةٍ تُسقطُ كلَّ حالٍ وحدَها.
  party="$(owner_party "$owner")"
  if [[ -n "${seen_party[$item]:-}" ]]; then
    # العنصرُ محجوزٌ سلفًا: فإن تطابقتِ الجهةُ فهو عملٌ مُكدَّسٌ مشروعٌ (نفسُ المسؤولِ)،
    # وإن اختلفت فهما جهتُانِ على عنصرٍ واحدٍ — تكرارٌ مرفوضٌ.
    [[ "${seen_party[$item]}" == "$party" ]] \
      || fail "$cid: عنصر العمل «$item» محجوز لجهتين مختلفتين في وقت واحد. جهتان على نفس العنصر = تكرار. راجع docs/00-rules/WORK_CLAIM_RULE.md §6."
  else
    seen_party[$item]="$party"
  fi
done < "$ACTIVE_TSV"
ok "بنية الحجوزات النشطة صالحة (عنصر عمل موجود · مالك · فرع · نطاق · مهلة ≤ ${MAX_TTL_DAYS}د)."

# ── 1-ج) السجلُّ لا يُناقِضُ نفسَه: حجزٌ نشطٌ ولهُ إفراجٌ مُوثَّقٌ (M0-38) ───
#
# **العطبُ المقيسُ لا المُتخيَّلُ (2026-09-14):** صفُّ `CLM-0078` بقيَ `Active`
# **بينما فوقَهُ سطرُ إفراجٍ مُوثَّقٍ بالقياسِ** («حُرِّر (2026-09-05) — دُمج عبر
# PR #34 · `ahead_by: 0`»). فالسجلُّ — وهوَ المصدرُ الوحيدُ لملكيّةِ النطاقاتِ —
# كانَ يقولُ الشيءَ ونقيضَهُ في مكانَينِ، والحارسُ يقرأُ عمودَ الحالةِ **ولا يقرأُ
# سطورَ الإفراجِ إطلاقاً**، فكانَ يعمى عن التناقضِ بنيويّاً لا سهواً.
#
# **والأثرُ ليسَ تجميليّاً:** الحجزُ الشبحُ يُقفِلُ مساراً على فرعٍ **محذوفٍ**
# فلا يستطيعُ أحدٌ العملَ فيهِ، ويُسقِطُ الفحصَ الرابعَ (بياتُ الحجوزاتِ) كلَّما
# كانَ `origin` مسؤولاً، ثمَّ يُصيِّرُ البوّابةَ كلَّها حمراءَ عندَ انقضاءِ مهلتِهِ
# بلا عملٍ جديدٍ — أي عطبٌ **مؤجَّلٌ موقوتٌ** في مصدرِ حقيقةٍ واحدٍ.
#
# **والقياسُ دقيقٌ لا فضفاضٌ:** لا يُعَدُّ إفراجاً إلّا اقترانٌ مباشرٌ بينَ
# المُعرِّفِ وفعلِ التحريرِ في أحدِ اتّجاهَينِ («`CLM-####` حُرِّر» أو
# «حُرِّرَ `CLM-####`») — فذكرُ مُعرِّفٍ في سطرِ إفراجِ **غيرِهِ** (سابقةُ
# `CLM-0148` التي تحكي تحريرَ `CLM-0147`) لا يُحسَبُ عليهِ. والتشكيلُ يُطبَّعُ
# قبلَ المطابقةِ فلا يُفلِتُ الفعلُ باختلافِ حركةٍ.
CONTRADICT="$(python3 - "$CLAIMS" <<'PYC'
import re, sys, unicodedata
raw = open(sys.argv[1], encoding="utf-8").read()
# تطبيعُ التشكيلِ: الفعلُ نفسُه بحركاتٍ مختلفةٍ فعلٌ واحدٌ.
norm = "".join(c for c in unicodedata.normalize("NFD", raw)
                if not unicodedata.combining(c))
released = set()
released |= set(re.findall(r"CLM-(\d{4})`?\s*(?:—|-|:)?\s*حرر", norm))
released |= set(re.findall(r"حرر[تةَ]?\s*`?CLM-(\d{4})", norm))
print(" ".join(sorted(released)))
PYC
)" || fail "تعذّرَ قراءةُ سطورِ الإفراجِ من $CLAIMS (fail-closed)."

while IFS=$'\t' read -r cid item owner branch scope started expires; do
  [[ -n "${cid:-}" ]] || continue
  num="${cid#CLM-}"
  if grep -qw "$num" <<< "$CONTRADICT"; then
    fail "$cid: السجلُّ يُناقِضُ نفسَه — الصفُّ «Active» ولهُ سطرُ إفراجٍ مُوثَّقٌ في $CLAIMS.
     فإن كانَ العملُ قد دُمجَ فانقلِ الصفَّ إلى حالةِ الإفراجِ بدليلِهِ المقيسِ (§8.1)،
     وإن كانَ الحجزُ ما زالَ نافذاً فصحِّحْ سطرَ الإفراجِ بسجلٍّ تدقيقيٍّ — ولا يُمحى دليلٌ.
     وحجزٌ شبحٌ يُقفِلُ نطاقاً على فرعٍ محذوفٍ ويُسقِطُ البوّابةَ عندَ انقضاءِ مهلتِهِ."
  fi
done < "$ACTIVE_TSV"
ok "لا تناقضَ في السجلِّ: لا حجزَ نشطاً ولهُ إفراجٌ مُوثَّقٌ."

# ── 4) تقاطع النطاقات بين مالكين مختلفين ────────────────────────────────
is_shared() {
  local p="$1"
  for l in "${SHARED_LEDGERS[@]}"; do [[ "$p" == "$l" ]] && return 0; done
  return 1
}
overlaps() { # بادئة مسار: أحدهما يحتوي الآخر
  local a="$1" b="$2"
  [[ "$a" == "$b" ]] && return 0
  [[ "$a" == */ && "$b" == "$a"* ]] && return 0
  [[ "$b" == */ && "$a" == "$b"* ]] && return 0
  return 1
}

# owner_party() معرَّفةٌ أعلاه (قبل أوّلِ حلقةٍ) — تُستعمل في فحصَي الحجزِ المزدوجِ (M0-20)
# والتقاطعِ (M0-13) معًا، فلا تُكتب نسختانِ للتطبيعِ.
mapfile -t ROWS < "$ACTIVE_TSV"
for ((i = 0; i < ${#ROWS[@]}; i++)); do
  IFS=$'\t' read -r ci _ oi _ si _ _ <<< "${ROWS[i]}"
  for ((j = i + 1; j < ${#ROWS[@]}; j++)); do
    IFS=$'\t' read -r cj _ oj _ sj _ _ <<< "${ROWS[j]}"
    [[ "$(owner_party "$oi")" == "$(owner_party "$oj")" ]] && continue   # نفس الجهة: مسؤوليتها
    IFS=',' read -r -a PI <<< "$si"
    IFS=',' read -r -a PJ <<< "$sj"
    for pi in "${PI[@]}"; do
      pi="$(echo "$pi" | xargs)"; [[ -n "$pi" ]] || continue
      is_shared "$pi" && continue
      for pj in "${PJ[@]}"; do
        pj="$(echo "$pj" | xargs)"; [[ -n "$pj" ]] || continue
        is_shared "$pj" && continue
        if overlaps "$pi" "$pj"; then
          fail "تقاطع نطاقات: $ci ($oi · $pi) ✕ $cj ($oj · $pj).
     جهتان تعملان في نفس المسار. نسّقا، أو قسّما العنصر إلى عنصرين متسلسلين.
     راجع docs/00-rules/WORK_CLAIM_RULE.md §8"
        fi
      done
    done
  done
done
ok "لا تقاطع في النطاقات بين مالكين مختلفين."

# ── 3) احتواء الملفات المُعدّلة داخل النطاق المحجوز ──────────────────────
if [[ $# -lt 2 ]]; then
  printf '\n\033[33mملاحظة:\033[0m لم تُمرَّر مراجع git — تحقّقتُ من سلامة السجل فقط، بلا فحص الملفات المُعدّلة.\n'
  ok "فحص حجوزات العمل انتهى (وضع السجل فقط)."
  exit 0
fi

OLD_REF="$1"; NEW_REF="$2"
command -v git >/dev/null 2>&1 || fail "git غير متاح، ولا يمكن فحص الملفات المُعدّلة."
git rev-parse --git-dir >/dev/null 2>&1 || fail "لا مستودع git هنا، ولا يمكن فحص الملفات المُعدّلة."

# R14-04: يُقاس ما غيّرَه الفرعُ عن قاعدةِ الشوكةِ لا ما تغيّرَ في main بعدَها.
# المقارنةُ المباشرةُ OLD..NEW (نقطتان) كانت تحسبُ ما دخلَ main بعدَ تفرّعِ الفرعِ
# كأنّه من الطلبِ، فتفشلُ الفروعُ المتأخّرةُ ظلماً وهو ما وقعَ في market#148.
BASE_REF="$(git merge-base "$OLD_REF" "$NEW_REF" 2>/dev/null || true)"
[[ -n "$BASE_REF" ]] || BASE_REF="$OLD_REF"
CHANGED="$(git diff --name-only "$BASE_REF" "$NEW_REF" -- 2>/dev/null || true)"
[[ -n "$CHANGED" ]] || { ok "لا ملفات مُعدّلة بين $BASE_REF و$NEW_REF."; exit 0; }

# لا أنبوبَ إلى grep هنا (مصيدةُ SIGPIPE — M0-11/M0-12): يُرشَّح بحلقةٍ داخل bash،
# والسجلاتُ المشتركةُ تُستثنى بـ`is_shared()` لا بقائمةٍ ثانية (M0-14).
MEANINGFUL_CHANGED=""
while IFS= read -r f; do
  [[ -n "$f" ]] || continue
  is_shared "$f" && continue
  [[ "$f" =~ $MEANINGFUL ]] || continue
  MEANINGFUL_CHANGED+="$f"$'\n'
done <<< "$CHANGED"
MEANINGFUL_CHANGED="${MEANINGFUL_CHANGED%$'\n'}"
if [[ -z "$MEANINGFUL_CHANGED" ]]; then
  ok "لا تغييرات ذات معنى تُوجب حجزاً."
  exit 0
fi

BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '')"
[[ -n "$BRANCH" && "$BRANCH" != "HEAD" ]] || fail "لا يمكن تحديد الفرع الحالي (HEAD منفصل). الحجز يرتبط بفرع مُسمّى."

# ── كلُّ حجوزاتِ الفرعِ لا أوّلُها (M0-19) ─────────────────────────────
# كان هنا `break` عندَ أوّلِ حجزٍ يطابق الفرعَ، فكان الحارسُ يقيس الملفّاتِ على
# نطاقِ حجزٍ واحدٍ ويرفض ما يُغطّيه حجزٌ ثانٍ **نشطٌ على الفرعِ نفسِه** — وهو عينُ
# الحلِّ الذي تأمر به `WORK_CLAIM_RULE.md` §6 وتطبعه رسالةُ الرفضِ أدناه. فالحارسُ
# كان يأمر بحلٍّ لا يقبله. رُصد بدفعةِ `M1-01`+`M0-08` (2026-08-30).
# والاتّحادُ لا يُرخِّص شيئاً جديداً: كلُّ سطرٍ مرَّ على فحصِ البنيةِ وفحصِ التقاطعِ
# أعلاه (عنصرُ عملٍ موجودٌ · مالكٌ · مهلةٌ ≤ 14 يوماً · لا تقاطعَ بينَ مالكَين)،
# فالمجموعُ نطاقٌ **مُعلَنٌ مسبقاً** في السجلِّ لا توسيعٌ صامتٌ بعدَ الكتابة.
MY_SCOPES=""; MY_CID=""
while IFS=$'\t' read -r cid _ _ branch scope _ _; do
  [[ "$branch" == "$BRANCH" ]] || continue
  MY_CID="${MY_CID:+$MY_CID + }$cid"
  MY_SCOPES="${MY_SCOPES:+$MY_SCOPES,}$scope"
done < "$ACTIVE_TSV"

# ── الحجزُ المُقفَلُ في التغييرِ نفسِه (CLM-0467 · M0-52 · STATE_SYNC_RULE.md §4) ──
# في النموذجِ التسلسليِّ يُقفَلُ الحجزُ (`Released`) **داخلَ طلبِ الدمجِ نفسِه**، لأنّ صفَّ
# الحجزِ لا يبلغُ `main` إلّا بالدمجِ — فالدمجُ هوَ التحريرُ، ولا طلبَ إفراجٍ لاحقٌ.
# ولا يُرخِّصُ هذا نطاقاً قديماً: يُحتسَبُ الصفُّ المُقفَلُ **إن كانَ سطرُهُ مُضافاً أو
# مُعدَّلاً في هذا النطاقِ بعينِه** (OLD..NEW) ولفرعِ الدفعِ نفسِه. فصفٌّ `Released` قديمٌ
# لفرعٍ أُعيدَ اسمُهُ لا يُغطّي شيئاً، ونطاقُ الصفِّ هوَ نفسُهُ ما يُقاسُ عليهِ الاحتواءُ أدناه.
CLOSED_IN_RANGE="$(git -c color.ui=false diff --unified=0 "$BASE_REF" "$NEW_REF" -- "$CLAIMS" 2>/dev/null \
  | python3 -c '
import re, sys
branch = sys.argv[1]
for l in sys.stdin:
    if not l.startswith("+") or l.startswith("+++"):
        continue
    cols = [c.strip() for c in l[1:].strip().strip("|").split("|")]
    if len(cols) < 8 or not re.match(r"^CLM-\d+$", cols[0]):
        continue
    if cols[3] == branch and re.match(r"^(Released|Cancelled)\b", cols[7]):
        print(cols[0] + "\t" + cols[4])
' "$BRANCH")"
while IFS=$'\t' read -r cid scope; do
  [[ -n "${cid:-}" ]] || continue
  MY_CID="${MY_CID:+$MY_CID + }$cid (مُقفَلٌ في هذا النطاق)"
  MY_SCOPES="${MY_SCOPES:+$MY_SCOPES,}$scope"
done <<< "$CLOSED_IN_RANGE"

[[ -n "$MY_CID" ]] || fail "لا حجز نشط للفرع «$BRANCH».
     أضف سطراً في $CLAIMS قبل الدفع، وشغّل قبله:
       bash scripts/checks/find-existing-work.sh \"<المجال>\"
     راجع docs/00-rules/WORK_CLAIM_RULE.md"

info "الحجز المطابق: $MY_CID (الفرع $BRANCH)"

IFS=',' read -r -a MS <<< "$MY_SCOPES"
OUTSIDE=""
while IFS= read -r f; do
  [[ -n "$f" ]] || continue
  is_shared "$f" && continue
  inside=0
  for p in "${MS[@]}"; do
    p="$(echo "$p" | xargs)"; [[ -n "$p" ]] || continue
    if [[ "$p" == */ ]]; then [[ "$f" == "$p"* ]] && { inside=1; break; }
    else [[ "$f" == "$p" ]] && { inside=1; break; }; fi
  done
  (( inside )) || OUTSIDE="$OUTSIDE
     - $f"
done <<< "$MEANINGFUL_CHANGED"

[[ -z "$OUTSIDE" ]] || fail "ملفات مُعدّلة خارج نطاق الحجز $MY_CID:$OUTSIDE

     النطاق المحجوز: $MY_SCOPES
     إمّا تُخرج هذه الملفات من الـMR، أو تُنشئ حجزاً ثانياً لعنصر عمل ثانٍ.
     لا يُوسَّع سطر حجز قائم بعد بدء الكتابة — WORK_CLAIM_RULE.md §6"

ok "كل الملفات المُعدّلة داخل النطاق المحجوز."
printf '\n\033[32m✓ فحص حجوزات العمل: نجح.\033[0m\n'
