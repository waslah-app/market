#!/usr/bin/env bash
# verify-image-migrations.sh — الهجراتُ تُشغَّلُ من الصورةِ المنشورةِ نفسِها، بدورِ هجرةٍ
# منفصلٍ عن دورِ التشغيلِ الأقلِّ صلاحيّةً. (M2-02 · مراجعةُ #71 · مراجعةُ #75 · CLM-0779)
#
# ── العيبُ المقيسُ الذي عولِجَ هنا ─────────────────────────────────────────
# بعدَ M2-02 لم تعُدْ الصورةُ تشحنُ `tsx`، وكلُّ `db:migrate` (16 حزمةً على main
# 6546faa4) كانَ `tsx src/db/migrate-cli.ts`. فلم يكنْ في الصورةِ أيُّ طريقٍ
# لتشغيلِ الهجرات. صارَ لكلِّ حزمةٍ `db:migrate:runtime` من `dist` تحتَ بوّابةِ
# الملكيّةِ (يفرضُ شكلَهُ البابُ 11). ومراجعةُ #75 طلبَتْ أن يكونَ هذا **بوّابةَ CI**
# لا قياساً يدويّاً، وأن يُفصَلَ دورُ الهجرةِ عن دورِ التشغيل. فهذا السكربتُ تستدعيهِ
# وظيفةُ `image-supply-chain` على الصورةِ المبنيّةِ نفسِها، ويقيسُ **داخلَ الصورةِ**:
#
#   0) لا `tsx` في الصورة (لا `.bin/tsx` ولا حزمةَ `tsx@*`).
#   1) الأدوارُ: يُنشئُ `wasla_migrator` و`wasla_runtime` بكلمتَي مرورٍ عشوائيّتَينِ
#      (لا تُطبَعانِ ولا تمرّانِ في وسيطِ أيِّ عمليّةٍ)، ثمَّ يُطبِّقُ
#      `infra/db/roles/least-privilege.sql`.
#   1ب) دورٌ **موجودٌ مسبقاً ومُلوَّثٌ عمداً**: `verify-runtime-role-hardening.sh`
#      يُلوّثُ `wasla_runtime` في قاعدةٍ مؤقّتةٍ (ملكيّةُ جدولٍ وتسلسلٍ ومخطّط،
#      وعضويّةٌ في دورٍ أعلى، وامتيازاتٌ زائدةٌ على database وschema وجداولَ
#      وأعمدةٍ وتسلسلات، وامتيازٌ افتراضيٌّ يمنحُ TRUNCATE)، ويلزمُ المسبارَ أن
#      يكشفَ ذلك قبلَ الإعداد، ثمَّ يلزمُ الإعدادَ أن ينظّفَه، ثمَّ يعيدُ القياس.
#      فنجاحُ الحالةِ النظيفةِ وحدَها لا يُثبتُ تنظيفَ دورٍ قائم.
#   2) مكوّنٌ نشطٌ أو مُجمَّدٌ جزئيّاً: الهجرةُ بـ`MIGRATION_DATABASE_URL` (دورُ الهجرة)
#      و`DATABASE_URL` (دورُ التشغيل) و`NODE_ENV=production` تنجحُ (0)، ثمَّ تنجحُ ثانيةً.
#   3) مكوّنٌ مُجمَّدٌ: بوّابةُ الملكيّةِ ترفضُ بـ78 قبلَ أيِّ اتّصالٍ، ولا جدولَ جديدٌ.
#   4) الفصلُ مفروضٌ: `DATABASE_URL` وحدَهُ ⇒ `MIGRATION_DATABASE_URL_REQUIRED`؛
#      `MIGRATION_DATABASE_URL` بمستخدمِ التشغيلِ ⇒ `MIGRATION_ROLE_NOT_SEPARATE`.
#   5) دورُ التشغيلِ يُرفَضُ لهُ CREATE TABLE وTRUNCATE وكلُّ DDL (pg-probe.mjs
#      probe-runtime، SQLSTATE 42501)، ويملكُ DML على كلِّ جدولٍ مُهاجَرٍ.
#   6) فشلٌ صريحٌ: قاعدةٌ لا تُجيبُ، ولا وصلةَ أصلاً.
#
# الاستعمالُ (قاعدةُ اختبارٍ **فارغةٌ مؤقّتةٌ**، ومستخدمٌ فائقٌ فيها فقط):
#   ADMIN_DATABASE_URL=postgres://<superuser>:<pw>@127.0.0.1:5432/<db> \
#     scripts/container/verify-image-migrations.sh <وسمُ الصورة>
# الوصلةُ تُقرأُ من البيئةِ وتُمرَّرُ إلى الحاوياتِ بـ`-e NAME` بلا قيمةٍ، فلا تظهرُ كلمةُ
# مرورٍ في وسائطِ `docker` ولا في السجلّ.
#
# الشبكةُ `host` لأنَّ القاعدةَ على المضيفِ. لا يُشغَّلُ هذا على قاعدةٍ إنتاجيّةٍ
# (موافقةٌ تشغيليّةٌ منفصلةٌ).
#
# حدٌّ مُعلَنٌ: يُثبِتُ طريقَ الهجرةِ من الصورةِ وتكرارَها وفشلَها الصريحَ وفصلَ الدورَينِ
# على PostgreSQL حقيقيٍّ. لا يُثبِتُ ترتيبَ الهجراتِ بينَ الخدماتِ، ولا هجرةً فوقَ بياناتٍ
# إنتاجيّةٍ، ولا إقلاعَ الخدماتِ بدورِ التشغيلِ (انظر MIGRATION_OWNERS.md: حارسُ الإعادةِ
# يُنشئُ جدولَهُ عندَ الإقلاع).
set -uo pipefail

TAG="${1:?وسمُ الصورةِ مطلوبٌ}"
: "${ADMIN_DATABASE_URL:?ADMIN_DATABASE_URL مطلوبٌ (مستخدمٌ فائقٌ في قاعدةِ اختبارٍ فارغةٍ مؤقّتةٍ)}"
export ADMIN_DATABASE_URL
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
read -ra DOCKER <<<"${DOCKER:-docker}"  # يقبلُ "sudo docker"
GRN=$'\033[32m'; RED=$'\033[31m'; RST=$'\033[0m'
FAILURES=()
MIGRATOR=wasla_migrator
RUNTIME=wasla_runtime

# ── الوصلاتُ المشتقّةُ: المضيفُ والقاعدةُ من وصلةِ المشرفِ، والمستخدمُ وكلمةُ المرورِ جديدان.
# كلمتا المرورِ عشوائيّتانِ لهذا التشغيلِ وحدَه ولا تُطبَعان.
MIGRATOR_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_hex(24))')"
RUNTIME_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_hex(24))')"
derive() { # derive <user> <password-var-name> → وصلةٌ على stdout (تُلتقَطُ في متغيّرٍ، لا تُطبَع)
  WASLA_U="$1" WASLA_P="${!2}" python3 - <<'PY'
import os, urllib.parse as u
p = u.urlsplit(os.environ["ADMIN_DATABASE_URL"])
host = p.hostname or "127.0.0.1"
netloc = f"{u.quote(os.environ['WASLA_U'])}:{u.quote(os.environ['WASLA_P'])}@{host}" + (f":{p.port}" if p.port else "")
print(u.urlunsplit((p.scheme, netloc, p.path, p.query, p.fragment)))
PY
}
MIGRATOR_URL="$(derive "$MIGRATOR" MIGRATOR_PASSWORD)"
RUNTIME_URL="$(derive "$RUNTIME" RUNTIME_PASSWORD)"

# الحِزَمُ وحالتُها من المستودعِ نفسِهِ: البيانُ وسجلُّ الملكيّة — لا قائمةَ مكتوبةً هنا.
mapfile -t ROWS < <(python3 - "$ROOT" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
reg = json.loads((root / "packages/ownership/component-ownership.json").read_text(encoding="utf-8"))
status = {c.get("package"): c.get("status") for c in reg["components"] if c.get("package")}
for m in sorted(root.glob("services/*/package.json")):
    d = json.loads(m.read_text(encoding="utf-8"))
    if "db:migrate:runtime" in (d.get("scripts") or {}):
        print(f"{d['name']}\t{status.get(d['name'], 'unregistered')}")
PY
)
((${#ROWS[@]} > 0)) || { echo "لا حزمةَ لها db:migrate:runtime" >&2; exit 1; }

# run <pkg> <migration-url|-> <runtime-url|-> → يطبعُ رمزَ الخروجِ في آخرِ سطر.
# القيمُ في بيئةِ عمليّةِ docker وحدَها، و`-e NAME` بلا قيمةٍ ينقلُها إلى الحاوية.
run() {
  local env=(-e WASLA_START_SCRIPT=db:migrate:runtime)
  local mig="" rt=""
  [[ "$2" != "-" ]] && { env+=(-e MIGRATION_DATABASE_URL); mig="$2"; }
  [[ "$3" != "-" ]] && { env+=(-e DATABASE_URL); rt="$3"; }
  MIGRATION_DATABASE_URL="$mig" DATABASE_URL="$rt" \
    timeout 120 "${DOCKER[@]}" run --rm --network host "${env[@]}" "$TAG" "$1" 2>&1
  echo "exit=$?"
}
# probe <url> <args…> → pg-probe.mjs داخلَ الصورةِ بالوصلةِ في البيئة.
probe() {
  local url="$1"; shift
  PGX_URL="$url" timeout 120 "${DOCKER[@]}" run --rm --network host -e PGX_URL -e PGX_ROLE_PASSWORD \
    -v "$ROOT/scripts/container:/wasla-probe:ro" -v "$ROOT/infra/db/roles:/wasla-roles:ro" \
    --entrypoint node "$TAG" /wasla-probe/pg-probe.mjs "$@"
}
tables() { probe "$ADMIN_DATABASE_URL" count-tables 2>/dev/null || echo "?"; }
fail() { FAILURES+=("$1"); }

# ── 0) لا tsx في الصورة ───────────────────────────────────────────────────
tsx_hits="$("${DOCKER[@]}" run --rm --entrypoint sh "$TAG" -c \
  "find /app -path '*/node_modules/.bin/tsx' 2>/dev/null; find /app/node_modules/.pnpm -maxdepth 1 -name 'tsx@*' 2>/dev/null" | head -5)"
if [[ -z "$tsx_hits" ]]; then printf '%s✓%s لا tsx في الصورة\n' "$GRN" "$RST"
else fail "tsx في الصورةِ المنشورة: $(tr '\n' ' ' <<<"$tsx_hits")"; fi

# ── 1) الأدوار ───────────────────────────────────────────────────────────
if PGX_ROLE_PASSWORD="$MIGRATOR_PASSWORD" probe "$ADMIN_DATABASE_URL" ensure-role "$MIGRATOR" \
  && PGX_ROLE_PASSWORD="$RUNTIME_PASSWORD" probe "$ADMIN_DATABASE_URL" ensure-role "$RUNTIME" \
  && probe "$ADMIN_DATABASE_URL" sql-file /wasla-roles/least-privilege.sql; then
  printf '%s✓%s الدورانِ %s و%s، وleast-privilege.sql مُطبَّقٌ\n' "$GRN" "$RST" "$MIGRATOR" "$RUNTIME"
else
  printf '%s✗ تعذّرَ إعدادُ الدورَين — لا قياسَ بعدَهُ%s\n' "$RED" "$RST"; exit 1
fi

# ── 1ب) دورٌ ملوّثٌ موجودٌ مسبقاً: كشفٌ ثمَّ تنظيفٌ ثمَّ إعادةُ قياس ───────────
# قبلَ أيِّ هجرةٍ: لو كان الإعدادُ لا ينظّفُ دوراً قائماً، فهذا أوّلُ ما يجبُ أن يسقط.
if WASLA_IMAGE="$TAG" WASLA_RUNTIME_URL="$RUNTIME_URL" \
  bash "$ROOT/scripts/container/verify-runtime-role-hardening.sh"; then
  printf '%s✓%s التحصينُ: دورٌ ملوّثٌ موجودٌ مسبقاً كُشِفَ ونُظِّفَ وأُعيدَ قياسُه\n' "$GRN" "$RST"
else
  fail "التحصينُ: دورُ التشغيلِ الملوّثُ لم يُنظَّفْ (انظر [role-hardening:*] أعلاه)"
fi

# ── 2) و3) الهجرةُ لكلِّ حزمة ─────────────────────────────────────────────
for row in "${ROWS[@]}"; do
  pkg="${row%%$'\t'*}"; st="${row#*$'\t'}"
  case "$st" in
    active|partially-frozen)
      for attempt in 1 2; do
        out="$(run "$pkg" "$MIGRATOR_URL" "$RUNTIME_URL")"; code="${out##*exit=}"
        if [[ "$code" == 0 ]]; then
          printf '%s✓%s %s (%s): الهجرةُ من الصورةِ بدورِ الهجرةِ نجحَتْ — المحاولةُ %s\n' "$GRN" "$RST" "$pkg" "$st" "$attempt"
        else
          fail "$pkg ($st): المحاولةُ $attempt خرجَتْ بـ$code — $(tail -3 <<<"$out" | head -2 | tr '\n' ' ' | cut -c1-200)"
        fi
      done
      ;;
    *)
      before="$(tables)"
      out="$(run "$pkg" "$MIGRATOR_URL" "$RUNTIME_URL")"; code="${out##*exit=}"
      after="$(tables)"
      if [[ "$code" == 78 && "$before" =~ ^[0-9]+$ && "$before" == "$after" ]]; then
        printf '%s✓%s %s (%s): بوّابةُ الملكيّةِ رفضَتْ بـ78 ولا جدولَ جديدٌ (%s)\n' "$GRN" "$RST" "$pkg" "$st" "$after"
      else
        fail "$pkg ($st): المتوقَّعُ 78 بلا كتابةٍ، والمقيسُ خروجُ $code والجداولُ $before→$after"
      fi
      ;;
  esac
done

# خروجٌ «غيرُ صفريٍّ» لا يكفي: 124 مهلةٌ و125–127 فشلُ Docker أو أمرٌ غيرُ موجودٍ،
# وكلُّها تُخفي أنَّ الهجرةَ لم تُجرَّبْ أصلاً.
explicit_failure() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 != 0 && ($1 < 124 || $1 > 127) )); }
expect_refusal() { # expect_refusal <label> <pkg> <mig|-> <rt|-> <needle>
  local out code
  out="$(run "$2" "$3" "$4")"; code="${out##*exit=}"
  if explicit_failure "$code" && grep -q "$5" <<<"$out"; then
    printf '%s✓%s %s: %s ⇒ خروجُ %s (%s)\n' "$GRN" "$RST" "$2" "$1" "$code" "$5"
  else
    fail "$2: $1 ⇒ خروجُ $code بلا «$5»، والمطلوبُ رفضٌ صريحٌ"
  fi
}

active="$(printf '%s\n' "${ROWS[@]}" | awk -F'\t' '$2=="active"{print $1; exit}')"
if [[ -z "$active" ]]; then
  fail "لا حزمةَ نشطةً — لا قياسَ للفصلِ ولا للفشلِ الصريح"
else
  # ── 4) الفصلُ مفروضٌ تحتَ NODE_ENV=production (طبقةُ تشغيلِ الصورة)
  expect_refusal "DATABASE_URL وحدَهُ" "$active" - "$RUNTIME_URL" MIGRATION_DATABASE_URL_REQUIRED
  expect_refusal "MIGRATION_DATABASE_URL بمستخدمِ التشغيل" "$active" "$RUNTIME_URL" "$RUNTIME_URL" MIGRATION_ROLE_NOT_SEPARATE
  # ── 6) الفشلُ الصريح
  expect_refusal "قاعدةٌ لا تُجيبُ" "$active" "postgres://nobody:none@127.0.0.1:1/none" - "ECONNREFUSED\|connect"
  expect_refusal "بلا وصلةٍ أصلاً" "$active" - - MIGRATION_DATABASE_URL_REQUIRED
fi

# ── 5) دورُ التشغيلِ: DML نعم، DDL لا ───────────────────────────────────────
if probe "$RUNTIME_URL" probe-runtime; then
  printf '%s✓%s دورُ التشغيلِ %s: لا DDL ولا TRUNCATE، وDML على كلِّ جدولٍ مُهاجَرٍ\n' "$GRN" "$RST" "$RUNTIME"
else
  fail "دورُ التشغيلِ $RUNTIME: صلاحيّةٌ زائدةٌ أو ناقصةٌ (انظر ✗ أعلاه)"
fi

if ((${#FAILURES[@]})); then
  printf '%s✗ هجراتُ الصورة:%s\n' "$RED" "$RST"
  printf '  ✗ %s\n' "${FAILURES[@]}"
  exit 1
fi
printf '%s✓ هجراتُ الصورة: %s حزمةً — بدورِ هجرةٍ منفصلٍ، النشطةُ تُهاجِرُ مرّتينِ، والمُجمَّدةُ تُرفَضُ بـ78، ودورُ التشغيلِ بلا DDL، والفشلُ صريحٌ.%s\n' "$GRN" "${#ROWS[@]}" "$RST"
