# gov-cases-checkout-identity.sh — حالاتُ طفرةٍ للسحبِ بـSHA الحدث (CLM-0854 · R3-S1 · CodeQL).
#
# تُستدعى من `scripts/checks/test-governance.sh` وتعتمدُ على `t()` المُعرَّفةِ هناك.
# بابان: (1) `validate-checkout-ref.py` يرفضُ أيَّ `actions/checkout` بـ`ref:` باسمِ فرعٍ متحرّك
# (وهو ما رصدَه CodeQL في `ci.yml`: `actions/untrusted-checkout/medium` و`cache-poisoning/poisonable-step`)،
# والمستودعُ كما هو يمرّ؛ (2) `checkout-branch-identity.sh` يسمّي الفرعَ على التزامِ الحدثِ نفسِه
# ويرفضُ كلَّ تناقض. الأصلُ يمرُّ ويُسمّي فعلًا — وإلّا فقد يكونُ ساقطًا دائمًا لا عاضًّا.

printf '\n\033[1m[CK] السحبُ بـSHA الحدثِ لا باسمِ فرعٍ متحرّك (CLM-0854)\033[0m\n'

CKV="$REPO_ROOT/scripts/checks/validate-checkout-ref.py"
CKI="$REPO_ROOT/scripts/ci/checkout-branch-identity.sh"
for f in "$CKV" "$CKI"; do
  if [[ ! -f "$f" ]]; then
    printf '  \033[31m✗\033[0m %s مفقودٌ\n' "$f"; ((FAIL++))
    return 0 2>/dev/null || exit 1
  fi
done

t "CK1: سيرُ العملِ في المستودعِ كما هو بلا checkout باسمِ فرعٍ متحرّك" pass python3 "$CKV" "$REPO_ROOT"

CK_DIR="$(mktemp -d)"
mkdir -p "$CK_DIR/wf/.github/workflows"
_ck_wf() {  # $1 = قيمةُ ref
  cat > "$CK_DIR/wf/.github/workflows/ci.yml" <<YML
jobs:
  verify:
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          ref: $1
          fetch-depth: 0
      - name: next
        env:
          CI_BRANCH: \${{ github.head_ref || github.ref_name }}
        run: bash scripts/ci/checkout-branch-identity.sh
YML
}
_ck_wf '${{ github.event.pull_request.head.sha || github.sha }}'
t "CK2: ref بـSHA الحدثِ يمرُّ (واسمُ الفرعِ في env خطوةٍ لاحقةٍ لا يُحتسَب)" pass python3 "$CKV" "$CK_DIR/wf"
_ck_wf '${{ github.head_ref || github.ref_name }}'
t "CK3: ref بـgithub.head_ref || github.ref_name يُسقِط (الطفرةُ التي رصدَها CodeQL)" fail python3 "$CKV" "$CK_DIR/wf"
_ck_wf '${{ github.ref_name }}'
t "CK4: ref بـgithub.ref_name وحدَه يُسقِط" fail python3 "$CKV" "$CK_DIR/wf"
_ck_wf '${{ github.event.pull_request.head.ref }}'
t "CK5: ref بـpull_request.head.ref يُسقِط" fail python3 "$CKV" "$CK_DIR/wf"

git -C "$CK_DIR" init -q -b main
git -C "$CK_DIR" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
CK_A="$(git -C "$CK_DIR" rev-parse HEAD)"
git -C "$CK_DIR" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
CK_B="$(git -C "$CK_DIR" rev-parse HEAD)"
_ck_run() {  # $1 = CI_BRANCH · $2 = CI_EXPECTED_SHA · $3 = الفرعُ المتوقَّعُ بعدَ التسمية
  git -C "$CK_DIR" checkout -q --detach "$CK_B"
  ( cd "$CK_DIR" && env CI_BRANCH="$1" CI_EXPECTED_SHA="$2" bash "$CKI" ) || return 1
  [[ "$(git -C "$CK_DIR" rev-parse --abbrev-ref HEAD)" == "$3" ]] || return 1
  [[ "$(git -C "$CK_DIR" rev-parse HEAD)" == "$CK_B" ]]
}
t "CK6: الأصلُ يمرُّ — الفرعُ feat/x يُسمّى على التزامِ الحدثِ نفسِه" pass _ck_run feat/x "$CK_B" feat/x
t "CK7: refs/heads/ تُنزَعُ والفرعُ يُسمّى" pass _ck_run refs/heads/fix/y "$CK_B" fix/y
t "CK8: HEAD ليسَ التزامَ الحدثِ يُسقِط (الفرعُ تقدّمَ بعدَ الحدث)" fail _ck_run feat/x "$CK_A" feat/x
t "CK9: SHA غيرُ صالحٍ يُسقِط" fail _ck_run feat/x "${CK_B:0:12}" feat/x
t "CK10: اسمُ فرعٍ غيرُ صالحٍ يُسقِط" fail _ck_run 'bad..name' "$CK_B" 'bad..name'
t "CK11: اسمٌ يبدأُ بشَرطةٍ يُسقِط (لا يُقرأُ خيارًا لـgit)" fail _ck_run '-f' "$CK_B" '-f'
t "CK12: مرجعُ طابورٍ يُسقِط (مكانُه merge-queue-identity)" fail _ck_run "gh-readonly-queue/main/pr-1-$CK_B" "$CK_B" x
t "CK13: متغيّرٌ ناقصٌ يُسقِط" fail _ck_run "" "$CK_B" ""

rm -rf "$CK_DIR"
