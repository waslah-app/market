#!/usr/bin/env bash
# verify-runtime-role-hardening.sh — دورٌ موجودٌ مسبقاً ومُلوَّثٌ عمداً يجب أن يُنظَّف، أو أن يفشل
# الإعدادُ مغلقاً. (CLM-0779 · مراجعةُ #75)
#
# ── العيبُ المقيسُ الذي عولِجَ هنا ─────────────────────────────────────────
# `infra/db/roles/least-privilege.sql` كان يمنحُ ولا يسحب: لا `REVOKE` إلا من
# `PUBLIC`، ولا فحصَ `pg_auth_members`، ولا معالجةَ ملكيّةٍ. و`ensure-role` في
# السكربتِ الرئيسيِّ يعيدُ استخدامَ دورٍ موجود. فدورُ تشغيلٍ قديمٌ يحملُ CREATE أو
# TRUNCATE أو ملكيّةَ جدولٍ أو عضويّةً في دورٍ أعلى يبقى كذلك بعدَ «الإعداد»،
# و`NOINHERIT` لا يمنعُ `SET ROLE`. وكلُّ ما كان يُقاسُ دوراً أُنشِئَ نظيفاً.
#
# فهذا السكربتُ يبدأُ من الحالةِ المعاكسة: قاعدةُ اختبارٍ مؤقّتةٌ تُلوَّثُ فيها
# `wasla_runtime` عمداً (ملكيّةُ جدولٍ وتسلسلٍ ومخطّط، وعضويّةٌ في دورٍ أعلى،
# وامتيازاتٌ زائدةٌ على database وschema وجداولَ وأعمدةٍ وتسلسلات، وامتيازٌ
# افتراضيٌّ يمنحُ TRUNCATE لِما يُنشَأُ لاحقاً، ودوالٌّ — إحداها SECURITY DEFINER —
# يستطيعُ دورُ التشغيلِ تنفيذَها بمنحٍ مباشرٍ أو عبرَ PUBLIC، وهي مسارُ DDL لا يصفُهُ
# أيُّ منحِ جدولٍ)، ثمَّ يلزمُ ثلاثةُ أمور بالترتيب:
#
#   1) المسبارُ **قبل** الإعدادِ يرى الدورَ ملوّثاً، ويسمّي أنواعَ العيوبِ المتوقّعة
#      (عضويّة، ملكيّة، TRUNCATE/TRIGGER/REFERENCES). هذا يمنعُ اختباراً فارغاً:
#      لو لم يكشفِ المسبارُ التلوّثَ لكان «النجاحُ بعده» بلا معنى.
#   2) `least-privilege.sql` يكتملُ على الدورِ الملوّث.
#   3) المسبارُ **بعد** الإعدادِ ينجحُ: لا ملكيّة، ولا عضويّة، ولا DDL، ولا
#      TRUNCATE/TRIGGER/REFERENCES، مع بقاءِ DML على الجداولِ وUSAGE/SELECT على
#      التسلسلات. أيُّ مخالفةٍ باقيةٍ تُسقِطُ هذه البوّابة.
#
# ويُنظَّفُ أثرُ التلوّثِ في النهايةِ (دورُ المساعدةِ يُسقَط، وقاعدةُ الاختبارِ
# تُحذَف) حتى يبدأَ كلُّ تشغيلٍ من الحالةِ نفسِها.
#
# الاستعمالُ (يستدعيهِ `verify-image-migrations.sh` بالصورَةِ المبنيّةِ نفسِها):
#   ADMIN_DATABASE_URL=… WASLA_IMAGE=<وسمُ الصورة> WASLA_RUNTIME_URL=… \
#     scripts/container/verify-runtime-role-hardening.sh
# وإن غابَ `WASLA_RUNTIME_URL` — استعمالٌ مفردٌ لطفراتِ الاختبارِ — يُنشَأُ الدورُ
# بكلمةِ مرورٍ عشوائيّةٍ هنا وتُشتَقُّ الوصلةُ من وصلةِ المشرفِ، ولا تُطبَعُ.
# الوصلاتُ تُقرأُ من البيئةِ وتُمرَّرُ إلى الحاوياتِ بـ`-e PGX_URL` بلا قيمةٍ، فلا
# تظهرُ كلمةُ مرورٍ في وسائطِ `docker` ولا في السجلّ. وقاعدةُ الاختبارِ مؤقّتةٌ
# وفارغةٌ، ولا تُستعملُ قاعدةٌ إنتاجيّة.
set -uo pipefail

: "${ADMIN_DATABASE_URL:?ADMIN_DATABASE_URL مطلوبٌ (مستخدمٌ فائقٌ في قاعدةِ اختبارٍ مؤقّتةٍ)}"
: "${WASLA_IMAGE:?WASLA_IMAGE مطلوبٌ (وسمُ الصورةِ المبنيّةِ التي تحملُ مشغّلَ pg)}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
read -ra DOCKER <<<"${DOCKER:-docker}"  # يقبلُ "sudo docker"
GRN=$'\033[32m'; RED=$'\033[31m'; RST=$'\033[0m'
DIRTY_DB=wasla_role_hardening
FAILURES=()

# dirty_url <url> → الوصلةُ نفسُها بقاعدةِ الاختبارِ المؤقّتةِ بدلَ قاعدةِ المشرف.
dirty_url() {
  WASLA_URL="$1" WASLA_DB="$DIRTY_DB" python3 - <<'PY'
import os, urllib.parse as u
p = u.urlsplit(os.environ["WASLA_URL"])
print(u.urlunsplit((p.scheme, p.netloc, "/" + os.environ["WASLA_DB"], p.query, p.fragment)))
PY
}

# probe <url> <args…> → pg-probe.mjs داخلَ الصورةِ، والوصلةُ في البيئةِ وحدَها.
probe() {
  local url="$1"; shift
  PGX_URL="$url" timeout 120 "${DOCKER[@]}" run --rm --network host -e PGX_URL -e PGX_ROLE_PASSWORD \
    -v "$ROOT/scripts/container:/wasla-probe:ro" -v "$ROOT/infra/db/roles:/wasla-roles:ro" \
    --entrypoint node "$WASLA_IMAGE" /wasla-probe/pg-probe.mjs "$@"
}
fail() { FAILURES+=("$1"); }

# الاستعمالُ المفردُ (طفراتُ الاختبار): الدورُ موجودٌ وكلمتُه غيرُ معروفةٍ لنا.
if [[ -z "${WASLA_RUNTIME_URL:-}" ]]; then
  WASLA_RUNTIME_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_hex(24))')"
  if ! PGX_ROLE_PASSWORD="$WASLA_RUNTIME_PASSWORD" probe "$ADMIN_DATABASE_URL" ensure-role wasla_runtime; then
    printf '%s✗ [role-hardening:no-role] تعذّرَ إعدادُ wasla_runtime — لا قياسَ بعده%s\n' "$RED" "$RST" >&2
    exit 1
  fi
  WASLA_RUNTIME_URL="$(WASLA_U=wasla_runtime WASLA_P="$WASLA_RUNTIME_PASSWORD" python3 - <<'PY'
import os, urllib.parse as u
p = u.urlsplit(os.environ["ADMIN_DATABASE_URL"])
host = p.hostname or "127.0.0.1"
netloc = f"{u.quote(os.environ['WASLA_U'])}:{u.quote(os.environ['WASLA_P'])}@{host}" + (f":{p.port}" if p.port else "")
print(u.urlunsplit((p.scheme, netloc, p.path, p.query, p.fragment)))
PY
)"
fi

ADMIN_DIRTY_URL="$(dirty_url "$ADMIN_DATABASE_URL")"
RUNTIME_DIRTY_URL="$(dirty_url "$WASLA_RUNTIME_URL")"

# ── 0) قاعدةُ اختبارٍ مؤقّتةٌ مستقلّةٌ عن قاعدةِ القياسِ الرئيسيّة ────────────
# تُسقَطُ أوّلاً حتى يبدأَ كلُّ تشغيلٍ من الحالةِ نفسِها، لا من بقايا تشغيلٍ فشلَ نصفَ الطريق.
probe "$ADMIN_DATABASE_URL" drop-database "$DIRTY_DB" >/dev/null 2>&1 || true
if ! probe "$ADMIN_DATABASE_URL" ensure-database "$DIRTY_DB"; then
  printf '%s✗ [role-hardening:no-database] تعذّرَ إنشاءُ قاعدةِ الاختبارِ %s — لا قياسَ بعده%s\n' "$RED" "$DIRTY_DB" "$RST" >&2
  exit 1
fi

# ── 1) تلويثٌ متعمَّدٌ لدورٍ موجودٍ مسبقاً ──────────────────────────────────
if ! probe "$ADMIN_DIRTY_URL" sql-file /wasla-probe/fixtures/dirty-runtime-role.sql; then
  printf '%s✗ [role-hardening:no-fixture] تعذّرَ تطبيقُ تلويثِ الدورِ — لا قياسَ بعده%s\n' "$RED" "$RST" >&2
  exit 1
fi

# ── 2) الضبطُ السلبيُّ: المسبارُ قبلَ الإعدادِ يجبُ أن يرى التلوّثَ ويسمّي عيوبَه ─
dirty_out="$(probe "$RUNTIME_DIRTY_URL" probe-runtime)"; dirty_code=$?
missing=()
# "PUBLIC" is required too: the fixture grants TRUNCATE/TRIGGER/REFERENCES through
# PUBLIC, and a probe that only reads grant entries naming the role would miss it.
# "to PUBLIC" is the sequence wording: a PUBLIC grant on a sequence cannot be told
# apart by effective privilege, so the probe must name the catalog entry itself.
# The two schema messages require both USAGE paths outside public: a direct grant
# and a PUBLIC-only grant. Dropping either check from the probe must fail here.
# The function needles require the third escalation path to be measured too: a
# SECURITY DEFINER function reachable through a direct grant, and the same reached
# through PUBLIC only (the state that actually exists — PostgreSQL's default grant).
# "held through PUBLIC" is the attribution: a probe that named the privilege without
# naming the PUBLIC path would report an escalation no grant entry explains. The
# invoker function in the fixture is deliberately absent from this list: it must NOT
# be reported, because an invoker function borrows no privilege and flagging it would
# break pg_trgm's 31 invoker functions that the runtime role needs.
# role_probe_secdef_proc() is the procedure case (prokind 'p', CLM-0830): the setup's
# revoke must reach procedures as well, which `ON FUNCTION` cannot do.
for needle in "is a member of" "is owned by the runtime role" "TRUNCATE/TRIGGER/REFERENCES" "PUBLIC" "to PUBLIC" \
  "role_probe_usage_direct: runtime role holds USAGE outside public" \
  "role_probe_usage_public: runtime role holds USAGE outside public" \
  "role_probe_secdef_direct(): runtime role holds EXECUTE (SECURITY DEFINER" \
  "role_probe_secdef_public(): runtime role holds EXECUTE (SECURITY DEFINER" \
  "role_probe_secdef_proc(): runtime role holds EXECUTE (SECURITY DEFINER" \
  "held through PUBLIC"; do
  grep -qF -- "$needle" <<<"$dirty_out" || missing+=("$needle")
done
if (( dirty_code == 0 )) || ((${#missing[@]} > 0)); then
  # اختبارٌ لا يكشفُ التلوّثَ لا يُثبتُ شيئاً عن التنظيفِ بعده، فأيُّ صورةٍ من الصورتينِ تُسقِطُ البوّابة.
  fail "[role-hardening:dirty-not-detected] المسبارُ لم يكشفِ الدورَ الملوّثَ كما يجب قبلَ الإعداد (خرج بـ$dirty_code؛ ناقص: ${missing[*]:-لا شيء})"
else
  printf '%s✓%s المسبارُ كشفَ الدورَ الملوّثَ قبلَ الإعدادِ وسمّى عيوبَه (%s مخالفة)\n' \
    "$GRN" "$RST" "$(grep -c '^✗' <<<"$dirty_out")"
fi

# ── 3) الإعدادُ على الدورِ الملوّث، مرّتين: التنظيفُ ثمَّ إثباتُ التكرارِ الآمن ──
if probe "$ADMIN_DIRTY_URL" sql-file /wasla-roles/least-privilege.sql; then
  printf '%s✓%s least-privilege.sql اكتملَ على دورٍ ملوّثٍ موجودٍ مسبقاً\n' "$GRN" "$RST"
else
  fail "[role-hardening:setup-failed] least-privilege.sql لم يكتملْ على الدورِ الملوّث"
fi
# الملفُّ يدّعي أنَّ تكرارَهُ آمن؛ والادّعاءُ لا يُقاسُ بتعليق. التطبيقُ الثاني يجبُ أن
# ينجحَ أيضاً، وأن يتركَ الحالةَ نظيفةً كما تركها الأوّل (يقيسُها المقطعُ 4 بعدَه).
# ولا يُطبَّقُ ثانيةً إن سقطَ الأوّلُ أصلاً: تكرارُ إعدادٍ فاشلٍ لا يقيسُ التكرارَ الآمن.
if ((${#FAILURES[@]} == 0)); then
  if probe "$ADMIN_DIRTY_URL" sql-file /wasla-roles/least-privilege.sql; then
    printf '%s✓%s least-privilege.sql مرَّ مرّةً ثانيةً على الحالةِ نفسِها (تكرارٌ آمن)\n' "$GRN" "$RST"
  else
    fail "[role-hardening:not-idempotent] least-privilege.sql فشلَ في تطبيقِهِ الثاني على الحالةِ نفسِها"
  fi
fi

# ── 3ب) كائناتٌ تُنشَأُ بعدَ الإعداد: قياسُ default privileges لا الفهرسُ وحدَهُ ──
# الفحصُ في الملفِّ يقرأُ صفوفَ pg_default_acl. وهذا يضيفُ ما لا يقرأُهُ: جدولٌ
# وتسلسلٌ يُنشَآنِ بعدَ الإعدادِ بدورِ الهجرة، ثمَّ يُقاسُ عليهما دورُ التشغيلِ في
# المقطعِ 4 كأيِّ كائنٍ مُهاجَر — فمنحٌ افتراضيٌّ فاسدٌ يظهرُ هنا صلاحيةً فعليّةً،
# لا صفًّا في فهرس.
if ((${#FAILURES[@]} == 0)); then
  if probe "$ADMIN_DIRTY_URL" sql-file /wasla-probe/fixtures/future-objects.sql; then
    printf '%s✓%s أُنشِئَ جدولٌ وتسلسلٌ بعدَ الإعدادِ لقياسِ default privileges عليهما\n' "$GRN" "$RST"
  else
    fail "[role-hardening:no-future-objects] تعذّرَ إنشاءُ كائناتٍ بعدَ الإعدادِ — لا قياسَ للمنحِ الافتراضيّ"
  fi
fi

# ── 4) القياسُ بعدَ الإعداد: لا ملكيّة، ولا عضويّة، ولا DDL، وDML باقٍ ───────
if ((${#FAILURES[@]} == 0)); then
  clean_out="$(probe "$RUNTIME_DIRTY_URL" probe-runtime)"; clean_code=$?
  if (( clean_code == 0 )); then
    printf '%s✓%s الدورُ الملوّثُ نُظِّفَ بالكامل: لا ملكيّةَ ولا عضويّةَ ولا DDL، وDML باقٍ\n' "$GRN" "$RST"
  else
    fail "[role-hardening:not-clean-after-setup] دورُ التشغيلِ بعدَ الإعدادِ ما زال يحملُ صلاحيّةً زائدةً أو ملكيّةً أو عضويّة"
    grep '^✗' <<<"$clean_out" | head -20 | sed 's/^/    /' >&2
  fi
fi

# ── 5) تنظيفُ أثرِ التلوّثِ: أثرٌ في العنقودِ لا في القاعدةِ وحدَها ──────────
probe "$ADMIN_DIRTY_URL" sql-file /wasla-probe/fixtures/cleanup-dirty-runtime-role.sql >/dev/null 2>&1 || true
probe "$ADMIN_DATABASE_URL" drop-database "$DIRTY_DB" >/dev/null 2>&1 || true

if ((${#FAILURES[@]})); then
  printf '%s✗ تحصينُ دورِ التشغيل:%s\n' "$RED" "$RST"
  printf '  ✗ %s\n' "${FAILURES[@]}" >&2
  exit 1
fi
printf '%s✓ تحصينُ دورِ التشغيل:%s دورٌ ملوّثٌ موجودٌ مسبقاً كُشِفَ ثمَّ نُظِّفَ ثمَّ أُعيدَ قياسُه.%s\n' "$GRN" "$RST" ""
