#!/usr/bin/env bash
# validate-tick-scheduler.sh — حارسُ مُجدوِلِ النبضاتِ (G8 · CLM-0328 · أُعيدَ بناؤهُ CLM-0330)
#
# ── لماذا أُعيدَ بناؤهُ ──────────────────────────────────────────────────────
# النسخةُ الأولى (CLM-0328) فحصتْ **وجودَ نصوصٍ** (`grep mintServiceToken`
# · `grep 503` · `grep AbortController`) في `scripts/tick-scheduler.mjs` فمرّتْ
# 14/14 بينما الملفُّ لا يُقلِعُ أصلًا (`SyntaxError: Unexpected identifier 'as'`).
# وجودُ الكلمةِ ليسَ إثباتًا. فصارَ الحارسُ يقيسُ ما يُنفَّذُ فعلًا:
#   1. الحزمةُ `@wasla/tick-scheduler` يحلُّها مدخلُ الصورةِ نفسُهُ
#      (`scripts/container/resolve-package.mjs`) إلى أمرِ `start` — لا مسارَ مكتوبًا.
#   2. مواصفةُ الوظائفِ المحايدةُ (`infra/schedule/tick-jobs.json`، CLM-0910) تُقلِعُها
#      بـ`WASLA_SERVICE` وحدَهُ ولا تطغى على المدخلِ (الطغيانُ يُسقِطُ الحلَّ ويُعيدُ عيبَ السلفِ).
#   3. كلُّ مساراتِ النبضةِ الخمسةِ مغطّاةٌ في المواصفةِ بمتغيّراتِها، مع اختبارٍ سلبيّ.
#   4. لا بقايا للسلفِ غيرِ القابلِ للتشغيلِ.
# واختبارُ السلوكِ (الرمزُ · 503 · المهلةُ · القفلُ) في اختباراتِ الحزمةِ نفسِها
# التي تستوردُ الشيفرةَ وتتحقّقُ من الرمزِ بـ`verifyServiceToken` — لا هنا.
#
# المرجع: docs/08-infrastructure/M2-07_OUTBOX_TICK_DLQ_INVENTORY.md §4 (G8)
#          docs/12-testing/M2-07_GATE.md البندُ 9

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
cd "$ROOT" || exit 1

BOLD=$'\033[1m'; RED=$'\033[31m'; GRN=$'\033[32m'; RST=$'\033[0m'
SPEC="infra/schedule/tick-jobs.json"
PKG="packages/tick-scheduler"

fail=0
check() {
  local name="$1"; local result="$2"
  if [ "$result" = "0" ]; then
    printf '  %s✓%s %s\n' "$GRN" "$RST" "$name"
  else
    printf '  %s✗%s %s\n' "$RED" "$RST" "$name"
    fail=$((fail + 1))
  fi
}

printf '%s── حارسُ مُجدوِلِ النبضاتِ (G8 · CLM-0330) ──%s\n' "$BOLD" "$RST"

# 1) مدخلُ الصورةِ يحلُّ الحزمةَ إلى أمرِ start
RESOLVED="$(node scripts/container/resolve-package.mjs @wasla/tick-scheduler 2>&1)"
rc=$?
[ "$rc" = "0" ] && [ "${RESOLVED%%$'\t'*}" = "$ROOT/$PKG" ]
check "مدخلُ الصورةِ يحلُّ @wasla/tick-scheduler إلى $PKG (rc=$rc)" "$?"

START="${RESOLVED#*$'\t'}"
[ "$START" = "node --import tsx src/main.ts" ]
check "أمرُ start هوَ «node --import tsx src/main.ts» (وُجِد: ${START})" "$?"

[ -f "$PKG/src/main.ts" ] && [ -f "$PKG/src/scheduler.ts" ]
check "ملفّا المدخلِ والمنطقِ موجودانِ" "$?"

ls "$PKG"/src/__tests__/*.test.ts >/dev/null 2>&1
check "للحزمةِ اختباراتٌ داخلَها (يجريها pnpm -r test)" "$?"

# 2+3) مواصفةُ الوظائفِ المحايدةُ (CLM-0910 · ADR-082): تُقلِعُ بالمدخلِ لا بطغيانٍ
# عليه، وتغطّي كلَّ مساراتِ النبضةِ بمتغيّراتِها، وتمرِّرُ مفاتيحَ هويّةِ الخدمة.
# كانت هذه الخاصّيّةُ في جذرِ Terraform لمزوِّدٍ أُزيل؛ وهي خاصّيّةٌ عامّةٌ فنُقلت.
spec_check() {  # $1 = ملفُّ المواصفة → يطبعُ سطرًا لكلِّ إخفاق
  python3 - "$1" "$EXPECTED_SERVICES" <<'PY'
import json, sys
p, expected = sys.argv[1], sys.argv[2].split()
try:
    d = json.load(open(p, encoding="utf-8"))
except Exception as e:
    print(f"spec unreadable: {e}"); sys.exit(0)
if d.get("image_entry", {}).get("WASLA_SERVICE") != "@wasla/tick-scheduler":
    print("WASLA_SERVICE is not @wasla/tick-scheduler")
def walk(o):
    if isinstance(o, dict):
        for k, v in o.items():
            if k in ("start_command", "docker_command", "command", "args", "entrypoint"):
                print(f"entrypoint override key: {k}")
            walk(v)
    elif isinstance(o, list):
        for v in o: walk(v)
walk(d)
import re as _re
_CRON_RANGES = ((0, 59), (0, 23), (1, 31), (1, 12), (0, 7))
def cron_ok(expr):
    f = expr.split()
    if len(f) != 5:
        return False
    for field, (lo, hi) in zip(f, _CRON_RANGES):
        for item in field.split(","):
            m = _re.fullmatch(r"(\*|(\d+)(?:-(\d+))?)(?:/(\d+))?", item)
            if not m:
                return False
            a, b, step = m.group(2), m.group(3), m.group(4)
            if step is not None and int(step) < 1:
                return False
            if a is not None:
                a = int(a); b = int(b) if b is not None else a
                if not (lo <= a <= hi and lo <= b <= hi and a <= b):
                    return False
    return True
jobs = {j.get("service"): j for j in d.get("jobs", []) if isinstance(j, dict)}
for svc in expected:
    j = jobs.get(svc)
    if not j:
        print(f"no job for {svc}"); continue
    if j.get("base_url_env") != f"WASLA_TICK_BASE_URL_{svc.upper()}":
        print(f"{svc}: base_url_env is not WASLA_TICK_BASE_URL_{svc.upper()}")
    sch = str(j.get("schedule", "")).strip()
    if not sch:
        print(f"{svc}: no schedule")
    elif not cron_ok(sch):
        # R12-175-03: five numeric fields within range (minute hour day-of-month month day-of-week).
        print(f"{svc}: schedule is not a valid 5-field cron expression")
    # R12-175: the per-job filter is part of the spec — without it runTicks hits all five routes.
    if (j.get("env") or {}).get("WASLA_TICK_SERVICES") != svc:
        print(f"{svc}: env.WASLA_TICK_SERVICES is not {svc}")
sec = set(d.get("env_from_secrets", []))
for k in ("WASLA_SERVICE_AUTH_KEYS", "WASLA_SERVICE_AUTH_ACTIVE_KID"):
    if k not in sec:
        print(f"secret not passed: {k}")
PY
}

EXPECTED_SERVICES="dispatch negotiations reputation subscriptions drivers"
[ -f "$SPEC" ]
check "مواصفةُ الوظائفِ المحايدةُ موجودةٌ ($SPEC)" "$?"
OUT="$(spec_check "$SPEC")"
[ -z "$OUT" ]
check "المواصفةُ: المدخلُ @wasla/tick-scheduler · لا طغيان · ${EXPECTED_SERVICES// /،} بمتغيّراتِها · مفاتيحُ الهويّة${OUT:+ — $OUT}" "$?"

# اختبارٌ سلبيٌّ: كلُّ طفرةٍ يجبُ أن تُلتقط
TMPD="$(mktemp -d)"; trap 'rm -rf "$TMPD"' EXIT
caught=0; total=0
mutate() {  # $1 = وصف · $2 = تعبيرُ python يعدّلُ d
  total=$((total + 1))
  python3 - "$SPEC" "$TMPD/m.json" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8")); exec(sys.argv[3])
json.dump(d, open(sys.argv[2], "w"))
PY
  if [ -n "$(spec_check "$TMPD/m.json")" ]; then caught=$((caught + 1)); else printf '    طفرةٌ لم تُلتقط: %s\n' "$1"; fi
}
mutate "طغيانُ start_command" 'd["jobs"][0]["start_command"]="node x.js"'
mutate "حذفُ وظيفةِ drivers" 'd["jobs"]=[j for j in d["jobs"] if j["service"]!="drivers"]'
mutate "متغيّرُ عنوانٍ خاطئ" 'd["jobs"][1]["base_url_env"]="WASLA_TICK_BASE_URL_X"'
mutate "حذفُ مفتاحِ الهويّة" 'd["env_from_secrets"]=["WASLA_SERVICE_AUTH_KEYS"]'
mutate "مدخلٌ آخر" 'd["image_entry"]["WASLA_SERVICE"]="@wasla/other"'
mutate "جدولٌ فارغ" 'd["jobs"][2]["schedule"]=""'
mutate "جدولٌ بأربعةِ حقول" 'd["jobs"][0]["schedule"]="*/5 * * *"'
mutate "دقيقةٌ خارجَ النطاق" 'd["jobs"][1]["schedule"]="61 * * * *"'
mutate "خطوةٌ صفريّة" 'd["jobs"][2]["schedule"]="*/0 * * * *"'
mutate "حقلٌ غيرُ رقميّ" 'd["jobs"][3]["schedule"]="every 5 min * * *"'
mutate "وظيفةٌ بلا مرشِّحِ WASLA_TICK_SERVICES" 'd["jobs"][3].pop("env")'
mutate "مرشِّحٌ يسمّي كلَّ الخدمات" 'd["jobs"][0]["env"]["WASLA_TICK_SERVICES"]="dispatch,negotiations,reputation,subscriptions,drivers"'
[ "$caught" = "$total" ]
check "اختبارٌ سلبيّ: ${caught}/${total} طفراتٍ مُلتقَطة" "$?"

# 4) لا بقايا للسلفِ
[ ! -e scripts/tick-scheduler.mjs ] && [ ! -e scripts/__tests__/tick-scheduler.test.ts ]
check "لا بقايا لـscripts/tick-scheduler.mjs واختباراتِه غيرِ المُشغَّلةِ" "$?"

printf '%s── الخلاصة: %s%d فحصاً فاشلاً.%s\n' "$BOLD" "$([ "$fail" -eq 0 ] && echo "$GRN" || echo "$RED")" "$fail" "$RST"

exit $fail
