#!/usr/bin/env bash
# deploy-smoke-scope.sh — هل يمسُّ طلبُ الدمجِ مساراتِ برهانِ النشر؟ (CLM-0924 · R13-GOV-07)
#
# كان `on.pull_request.paths` في deploy-smoke.yml يمنعُ بدءَ سيرِ العملِ على طلبٍ لا يمسُّ هذه المسارات،
# فلا يُبلَّغُ الفحصانِ deploy-compose-smoke وdeploy-k8s-smoke أصلًا، ولو صارا مطلوبَين لعَلِقَ كلُّ طلبٍ
# كهذا منتظرًا فحصًا لا يبدأ. صار سيرُ العملِ يبدأُ على كلِّ طلب، وهذا السكربتُ يقرّرُ داخلَ كلِّ وظيفةٍ
# هل تُشغَّلُ خطواتُ البرهانِ الثقيلة أم تُختَمُ الوظيفةُ ناجحةً بسببٍ مكتوب.
#
# الاستعمال:
#   deploy-smoke-scope.sh <base-ref> <head-ref>   يطبعُ run=true|false ويكتبُه في GITHUB_OUTPUT إن وُجد.
#   deploy-smoke-scope.sh --selftest              حالاتُ المطابقةِ والإغلاقِ عندَ الخطأ.
#
# الإغلاقُ عندَ الخطأ (fail-closed): مرجعٌ مفقود، أو يبدأُ بـ«-»، أو لا يُحَلُّ إلى commit، أو فشلُ git diff،
# أو قائمةٌ فارغة ⇒ run=true. لا يُتخطّى البرهانُ إلّا بقائمةِ ملفّاتٍ مقروءةٍ غيرِ فارغةٍ لا يطابقُ أيٌّ منها.
# المطابقةُ بـ`[[ == ]]` في bash، و`*` فيها يطابقُ «/» أيضًا، فـ`infra/compose/*` تشملُ كلَّ ما تحتَه.
set -uo pipefail

# المساراتُ نفسُها التي كانت في on.pull_request.paths (مصدرٌ واحدٌ الآن).
DEPLOY_SMOKE_PATTERNS=(
  '.github/workflows/deploy-smoke.yml'
  'scripts/checks/deploy-smoke-scope.sh'
  'infra/compose/*'
  'infra/kubernetes/*'
  'infra/edge/*'
  'scripts/local/*'
  'scripts/deploy/*'
  'scripts/checks/validate-local-stack.*'
  'scripts/checks/validate-kubernetes-manifests.*'
  'scripts/container/*'
  'infra/db/roles/*'
  'packages/resilience/*'
  'packages/service-auth/*'
  'Dockerfile'
  # R12-176-03: أيُّ مصدرٍ تشغّلُه الصورة.
  'services/*/src/*'
  'services/*/package.json'
  'packages/*/src/*'
  'packages/*/package.json'
  'bots/*/src/*'
  'bots/*/package.json'
  'pnpm-lock.yaml'
)

# يقرأُ أسماءَ الملفّاتِ من stdin مفصولةً بـNUL، ويطبعُ أوّلَ ملفٍّ مطابقٍ ويخرجُ بـ0، أو يخرجُ بـ1 إن لم يطابقْ شيء.
# يخرجُ بـ2 إن كانت القائمةُ فارغة. R13-182-M1: اسمٌ يبدأُ بـ«"» (اسمٌ مُقتبَسٌ فاتَه quotePath) يُعَدُّ مطابقًا.
first_match() {
  local f p seen=0
  while IFS= read -r -d '' f; do
    [[ -z "$f" ]] && continue
    seen=1
    if [[ "$f" == '"'* ]]; then
      printf '%s\n' "$f"
      return 0
    fi
    for p in "${DEPLOY_SMOKE_PATTERNS[@]}"; do
      # shellcheck disable=SC2053 # المطابقةُ بالنمطِ مقصودة.
      if [[ "$f" == $p ]]; then
        printf '%s\n' "$f"
        return 0
      fi
    done
  done
  [[ $seen -eq 1 ]] && return 1
  return 2
}

emit() {
  local run="$1" reason="$2"
  printf 'run=%s\n' "$run"
  printf 'deploy-smoke-scope: %s\n' "$reason" >&2
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    # R13-182-M2: كتابةٌ فاشلةٌ خطأٌ صريح، لا صمت.
    if ! printf 'run=%s\n' "$run" >>"$GITHUB_OUTPUT"; then
      printf 'deploy-smoke-scope: تعذّرت الكتابةُ إلى GITHUB_OUTPUT\n' >&2
      exit 1
    fi
  fi
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '**deploy-smoke-scope:** run=%s — %s\n' "$run" "$reason" >>"$GITHUB_STEP_SUMMARY"
  fi
}

decide() {
  local base="${1:-}" head="${2:-}" b h files rc hit
  if [[ -z "$base" || -z "$head" ]]; then
    emit true "مرجعٌ مفقود؛ يُشغَّلُ البرهانُ كاملًا (fail-closed)."
    return 0
  fi
  if [[ "$base" == -* || "$head" == -* ]]; then
    emit true "مرجعٌ يبدأُ بـ«-» مرفوض؛ يُشغَّلُ البرهانُ كاملًا (fail-closed)."
    return 0
  fi
  if ! b=$(git rev-parse --verify --quiet --end-of-options "${base}^{commit}") ||
    ! h=$(git rev-parse --verify --quiet --end-of-options "${head}^{commit}"); then
    emit true "تعذّرَ حلُّ المرجعَين إلى commit؛ يُشغَّلُ البرهانُ كاملًا (fail-closed)."
    return 0
  fi
  # R13-182-M1: بلا اقتباس (quotePath=false) ومفصولةً بـNUL، فاسمٌ عربيٌّ أو فيه TAB يُطابَقُ كما هو.
  local list
  list=$(mktemp) || {
    emit true "تعذّرَ إنشاءُ ملفٍّ مؤقّت؛ يُشغَّلُ البرهانُ كاملًا (fail-closed)."
    return 0
  }
  if ! git -c core.quotePath=false diff --name-only --no-renames -z "$b" "$h" -- >"$list"; then
    rm -f "$list"
    emit true "فشلَ git diff؛ يُشغَّلُ البرهانُ كاملًا (fail-closed)."
    return 0
  fi
  hit=$(first_match <"$list")
  rc=$?
  rm -f "$list"
  case $rc in
    0) emit true "الطلبُ يمسُّ ${hit}؛ يُشغَّلُ البرهانُ كاملًا." ;;
    1) emit false "لا ملفَّ في الطلبِ يطابقُ مساراتِ البرهان؛ تُختَمُ الوظيفةُ ناجحةً دونَ بناء." ;;
    *) emit true "قائمةُ الملفّاتِ فارغة؛ يُشغَّلُ البرهانُ كاملًا (fail-closed)." ;;
  esac
  return 0
}

selftest() {
  local fails=0 got
  expect_match() { # $1 وصف, $2 متوقَّع (0|1|2), بقيّةُ الأسطرِ ملفّات
    local desc="$1" want="$2"
    shift 2
    printf '%s\0' "$@" | first_match >/dev/null
    got=$?
    if [[ "$got" == "$want" ]]; then
      printf 'ok   %s\n' "$desc"
    else
      printf 'FAIL %s (want %s got %s)\n' "$desc" "$want" "$got"
      fails=$((fails + 1))
    fi
  }
  expect_match "وثيقةٌ وحدَها لا تُشغِّل" 1 "docs/16-progress/TASK_LOG.md" "ROADMAP.md"
  expect_match "سكربتُ حوكمةٍ لا يمسُّ الصورةَ لا يُشغِّل" 1 "scripts/check-roadmap.mjs"
  expect_match "compose متداخلٌ يُشغِّل" 0 "docs/x.md" "infra/compose/sub/dir/compose.yaml"
  expect_match "مصدرُ خدمةٍ يُشغِّل" 0 "services/orders/src/http/server.ts"
  expect_match "اختبارُ خدمةٍ خارجَ src لا يُشغِّل" 1 "services/orders/tests/a.test.ts"
  expect_match "Dockerfile يُشغِّل" 0 "Dockerfile"
  expect_match "Dockerfile.dev لا يُشغِّل (مطابقةٌ تامّة)" 1 "Dockerfile.dev"
  expect_match "pnpm-lock يُشغِّل" 0 "pnpm-lock.yaml"
  expect_match "سيرُ العملِ نفسُه يُشغِّل" 0 ".github/workflows/deploy-smoke.yml"
  expect_match "هذا السكربتُ يُشغِّل" 0 "scripts/checks/deploy-smoke-scope.sh"
  expect_match "قائمةٌ فارغةٌ رمزُها 2" 2 ""
  expect_match "اسمٌ عربيٌّ تحتَ compose يُشغِّل" 0 "infra/compose/ملف.yaml"
  expect_match "اسمٌ مُقتبَسٌ يُعَدُّ مطابقًا" 0 '"infra/compose/\331\205.yaml"'

  # decide: الإغلاقُ عندَ الخطأ، ثم قرارٌ حقيقيٌّ على مستودعٍ مؤقّت.
  local tmp out
  tmp=$(mktemp -d)
  (
    cd "$tmp" || exit 1
    git init -q . && git config user.email t@t && git config user.name t
    mkdir -p docs infra/compose && echo a >docs/a.md && git add -A && git commit -qm base
    echo b >>docs/a.md && git commit -qam docs
    echo c >infra/compose/compose.yaml && git add -A && git commit -qm compose
    echo d >infra/compose/ملف.yaml && git add -A && git commit -qm arabic
    mkdir -p services/x/src && echo e >"services/x/src/a$(printf '\t')b.ts" && git add -A && git commit -qm tab
  ) || fails=$((fails + 1))
  check_decide() { # $1 وصف, $2 متوقَّع, بقيّةُ المعاملات
    local desc="$1" want="$2"
    shift 2
    out=$(cd "$tmp" && GITHUB_OUTPUT='' GITHUB_STEP_SUMMARY='' decide "$@" 2>/dev/null)
    if [[ "$out" == "run=$want" ]]; then
      printf 'ok   %s\n' "$desc"
    else
      printf 'FAIL %s (want run=%s got %s)\n' "$desc" "$want" "$out"
      fails=$((fails + 1))
    fi
  }
  check_decide "طلبُ وثائقَ فقط ⇒ false" false HEAD~4 HEAD~3
  check_decide "طلبٌ يمسُّ compose ⇒ true" true HEAD~3 HEAD~2
  check_decide "اسمٌ عربيٌّ وحدَه تحتَ compose ⇒ true (R13-182-M1)" true HEAD~2 HEAD~1
  check_decide "اسمٌ فيه TAB وحدَه تحتَ services/*/src ⇒ true (R13-182-M1)" true HEAD~1 HEAD
  check_decide "مرجعٌ مفقود ⇒ true" true "" HEAD
  check_decide "مرجعٌ يبدأُ بـ- ⇒ true" true --output=/tmp/x HEAD
  check_decide "مرجعٌ لا يُحَلّ ⇒ true" true deadbeefdeadbeef HEAD
  check_decide "بلا فرق ⇒ true (قائمةٌ فارغة)" true HEAD HEAD
  # R13-182-M2: كتابةٌ فاشلةٌ إلى GITHUB_OUTPUT تُسقِطُ السكربت.
  if (cd "$tmp" && GITHUB_OUTPUT="$tmp/no-such-dir/out" GITHUB_STEP_SUMMARY='' decide HEAD~4 HEAD~3 >/dev/null 2>&1); then
    printf 'FAIL %s\n' "كتابةٌ فاشلةٌ إلى GITHUB_OUTPUT ⇒ خروجٌ غيرُ صفريّ"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "كتابةٌ فاشلةٌ إلى GITHUB_OUTPUT ⇒ خروجٌ غيرُ صفريّ (R13-182-M2)"
  fi
  rm -rf "$tmp"

  if [[ $fails -ne 0 ]]; then
    printf 'deploy-smoke-scope selftest: %d FAIL\n' "$fails"
    return 1
  fi
  printf 'deploy-smoke-scope selftest: all pass\n'
}

if [[ "${1:-}" == "--selftest" ]]; then
  selftest
  exit $?
fi
decide "${1:-}" "${2:-}"
