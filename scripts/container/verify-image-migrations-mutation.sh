#!/usr/bin/env bash
# verify-image-migrations-mutation.sh — negative control for verify-image-migrations.sh,
# run in CI on every head (job image-supply-chain). (CLM-0779 · review of #75)
#
# A check that has never been seen failing proves nothing, so this script derives
# mutated copies of what the gate reads and requires the gate to FAIL on each, for
# the stated reason:
#
#   M1  `@wasla/marketplace-service` db:migrate:runtime = `tsx src/db/migrate-cli.ts`
#       ⇒ that package's migration exits 127 (no tsx in the runtime image).
#   M2  a `tsx` executable is put back into the image (`/app/node_modules/.bin/tsx`)
#       ⇒ the "no tsx in the image" check fails, even though every migration passes.
#   M3  `least-privilege.sql` goes back to GRANT-only (the 6b1903e0 behaviour: no
#       ownership, membership or ACL cleanup) ⇒ the contaminated-role gate fails,
#       because the role is still privileged after setup. This is the regression the
#       reviewer of #75 named, so the gate must catch it end to end.
#   M4  the contamination fixture is replaced by a clean database ⇒ the gate fails,
#       because its negative control cannot detect a contaminated role any more. A
#       "cleaned" result measured on a role that was never dirty proves nothing.
#   M5  the probe stops reporting role memberships and object ownership ⇒ the gate
#       fails, because its negative control no longer names those defects. Removing
#       a check from the probe must cost the gate, not quietly weaken it.
#   M6  `least-privilege.sql` stops revoking from PUBLIC (the gap the review of #75
#   M7  `least-privilege.sql` stops revoking from PUBLIC on sequences only — the
#       isolated path the sixth review asked for: a PUBLIC grant on an existing
#       sequence survives, and the assertion must name it.
#   M8  `least-privilege.sql` stops revoking the PUBLIC default privilege on
#       sequences; the surviving default ACL for PUBLIC must fail the setup.
#       named on 8578e264) ⇒ the contaminated-role gate fails, because TRUNCATE/
#       TRIGGER/REFERENCES granted to PUBLIC are still held by the runtime role. The
#       assertion measures that with has_table_privilege, not by grantee name.
#   M9  `least-privilege.sql` stops revoking function EXECUTE ⇒ the assertion must
#       fail closed naming the SECURITY DEFINER function, not the file fall over.
#   M10 the probe stops reporting function EXECUTE ⇒ its negative control can no
#       longer see the contamination, so the gate must fail before setup.
#   M11 an unauthorized function EXECUTE is re-granted after the revokes ⇒ the
#       assertion must still fail, which is what proves it measures the privilege
#       with has_function_privilege instead of trusting that its own REVOKE worked.
#   M12 the assertion stops restricting itself to SECURITY DEFINER ⇒ it must flag the
#       invoker function too and fail, which is what keeps the rule from over-blocking
#       pg_trgm's 31 invoker functions that the runtime role legitimately calls.
#   M13 the revoke loop goes back to `ON FUNCTION` (the defect fixed in CLM-0830) ⇒
#       the setup must fail on the SECURITY DEFINER procedure in the fixture; a gate
#       that passes here never exercised the procedure branch of the loop.
#   M14 an unauthorized EXECUTE on that procedure is re-granted after the revokes ⇒
#       the assertion must name the procedure, proving it measures procedures with
#       has_function_privilege and not only functions.
#
# Each expected failure is matched by a specific marker, never by "it exited
# non-zero": M1–M3 run the whole gate, M4–M5 run the contaminated-role gate it
# calls, so a failure for an unrelated reason does not count as a catch.
#
# Usage: ADMIN_DATABASE_URL=… scripts/container/verify-image-migrations-mutation.sh <tag>
# (same throwaway database as verify-image-migrations.sh; migrations are idempotent).
set -uo pipefail

BASE="${1:?وسمُ الصورةِ مطلوبٌ}"
: "${ADMIN_DATABASE_URL:?ADMIN_DATABASE_URL مطلوبٌ}"
export ADMIN_DATABASE_URL
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
read -ra DOCKER <<<"${DOCKER:-docker}"
GRN=$'\033[32m'; RED=$'\033[31m'; RST=$'\033[0m'
VERIFY="$ROOT/scripts/container/verify-image-migrations.sh"
HARDENING="$ROOT/scripts/container/verify-runtime-role-hardening.sh"
FAILED=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mutate() { # mutate <tag> <RUN line> — derived image, no build context
  printf 'FROM %s\nUSER root\nRUN %s\nUSER node\n' "$BASE" "$2" \
    | "${DOCKER[@]}" build --quiet --tag "$1" - >/dev/null
}

expect_fail() { # expect_fail <label> <tag> <needle>
  expect_fail_run "$1" "$3" bash "$VERIFY" "$2"
}

expect_fail_run() { # expect_fail_run <label> <needle> <cmd…>
  local label="$1" needle="$2" out code
  shift 2
  out="$("$@" 2>&1)"; code=$?
  if [[ "$code" != 0 ]] && grep -qF -- "$needle" <<<"$out"; then
    printf '%s✓%s %s: fails (exit %s) — «%s»\n' "$GRN" "$RST" "$label" "$code" "$needle"
  else
    printf '%s✗%s %s: expected failure containing «%s», got exit %s\n' "$RED" "$RST" "$label" "$needle" "$code"
    tail -15 <<<"$out" | sed 's/^/    /'
    FAILED=1
  fi
}

# farm <dir> — نسخةٌ من المستودعِ يقرأُ منها السكربتُ، والأدلّةُ التي تُستبدَلُ في
# الطفراتِ حقيقيّةٌ فيها. فالسكربتُ يرى ROOT مُستعاراً، ويقرأُ ما نضعُه نحن.
#
# `scripts/container` و`infra/db/roles` تُنسَخُ نسخاً حقيقيّاً لا روابطَ: السكربتُ
# يُركِّبُ هذين المجلَّدَينِ داخلَ حاويةٍ، ورابطٌ رمزيٌّ يُشيرُ إلى خارجِ نقطةِ التركيبِ
# لا يُوجَدُ داخلَها («Cannot find module '/wasla-probe/pg-probe.mjs'»). و`packages`
# و`services` يقرأُهما السكربتُ على المضيفِ وحدَهُ، فالرابطُ فيهما يكفي.
farm() {
  local d="$1"
  rm -rf "$d"
  mkdir -p "$d/scripts" "$d/infra/db"
  cp -a "$ROOT/scripts/container" "$d/scripts/container"
  cp -a "$ROOT/infra/db/roles" "$d/infra/db/roles"
  ln -s "$ROOT/packages" "$d/packages"
  ln -s "$ROOT/services" "$d/services"
}
replace() { rm -f "$1"; cat > "$1"; }  # المحتوى من stdin

# ── M1 وM2: tsx ─────────────────────────────────────────────────────────────
mutate "$BASE-mut-tsx-script" "node -e \"const fs=require('fs'),f='/app/services/marketplace/package.json',d=JSON.parse(fs.readFileSync(f,'utf8'));d.scripts['db:migrate:runtime']='tsx src/db/migrate-cli.ts';fs.writeFileSync(f,JSON.stringify(d,null,2))\""
expect_fail "M1 tsx in @wasla/marketplace-service db:migrate:runtime" "$BASE-mut-tsx-script" \
  "@wasla/marketplace-service (active): المحاولةُ 1 خرجَتْ بـ127"

mutate "$BASE-mut-tsx-binary" "mkdir -p /app/node_modules/.bin && printf '#!/bin/sh\\\\nexit 0\\\\n' > /app/node_modules/.bin/tsx && chmod 755 /app/node_modules/.bin/tsx"
expect_fail "M2 tsx executable back in the image" "$BASE-mut-tsx-binary" \
  "tsx في الصورةِ المنشورة"

# ── M3: الإعدادُ يعودُ إلى المنحِ وحدَه (سلوكُ 6b1903e0) ────────────────────
farm "$TMP/m3"
replace "$TMP/m3/infra/db/roles/least-privilege.sql" <<'SQL'
-- Mutation M3: the 6b1903e0 behaviour — GRANT-only. No REASSIGN OWNED, no membership
-- revoke, no REVOKE of pre-existing direct grants, no assertion.
ALTER ROLE wasla_migrator NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER ROLE wasla_runtime  NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;

DO $$
BEGIN
  EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
  EXECUTE format('GRANT CONNECT, CREATE ON DATABASE %I TO wasla_migrator', current_database());
  EXECUTE format('GRANT CONNECT ON DATABASE %I TO wasla_runtime', current_database());
END
$$;

REVOKE ALL ON SCHEMA public FROM PUBLIC;
ALTER SCHEMA public OWNER TO wasla_migrator;
GRANT USAGE ON SCHEMA public TO wasla_runtime;

ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO wasla_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public
  GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO wasla_runtime;

GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO wasla_runtime;
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO wasla_runtime;
SQL
expect_fail_run "M3 least-privilege.sql back to GRANT-only" "[role-hardening:not-clean-after-setup]" \
  bash "$TMP/m3/scripts/container/verify-image-migrations.sh" "$BASE"

# ── M4: اختبارُ التلوّثِ أُزيلَ (تلويثٌ نظيف) ──────────────────────────────
farm "$TMP/m4"
replace "$TMP/m4/scripts/container/fixtures/dirty-runtime-role.sql" <<'SQL'
-- Mutation M4: the contamination is gone. The objects a migrated database has are
-- here, but nothing is dirty, so the negative control has nothing to detect.
CREATE TABLE IF NOT EXISTS public.role_probe_table (id integer PRIMARY KEY, note text);
CREATE SEQUENCE IF NOT EXISTS public.role_probe_seq;
ALTER TABLE public.role_probe_table OWNER TO wasla_migrator;
ALTER SEQUENCE public.role_probe_seq OWNER TO wasla_migrator;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.role_probe_table TO wasla_runtime;
GRANT USAGE, SELECT, UPDATE ON SEQUENCE public.role_probe_seq TO wasla_runtime;
SQL
expect_fail_run "M4 contaminant removed (clean fixture)" "[role-hardening:dirty-not-detected]" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m4/scripts/container/verify-runtime-role-hardening.sh"

# ── M5: المسبارُ يكفُّ عن الإبلاغِ عن العضويّةِ والملكيّة ────────────────────
farm "$TMP/m5"
grep -v -e 'runtime role is a member of' -e 'runtime role reaches ' -e 'is owned by the runtime role' \
  "$ROOT/scripts/container/pg-probe.mjs" > "$TMP/probe-mutated.mjs"
replace "$TMP/m5/scripts/container/pg-probe.mjs" < "$TMP/probe-mutated.mjs"
expect_fail_run "M5 probe stops reporting membership and ownership" "[role-hardening:dirty-not-detected]" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m5/scripts/container/verify-runtime-role-hardening.sh"

# ── M6: الإعدادُ يتوقّفُ عن السحبِ من PUBLIC ────────────────────────────────
# `FROM PUBLIC;` تُستبدَلُ بـ`FROM wasla_runtime;` فتبقى العبارةُ صحيحةً ويختفي
# التنظيفُ وحدَهُ — والمطلوبُ أن تمسكَ كتلةُ التأكيدِ منحَ PUBLIC عبر
# has_table_privilege، لا أن يسقطَ الملفُّ بخطأِ صياغة. والعلامةُ المقيسةُ هي نصُّ
# التأكيدِ نفسُه («survived for PUBLIC») لا مجرّدُ فشلِ الإعداد.
farm "$TMP/m6"
sed 's/FROM PUBLIC;/FROM wasla_runtime;/g' "$ROOT/infra/db/roles/least-privilege.sql" \
  | replace "$TMP/m6/infra/db/roles/least-privilege.sql"
expect_fail_run "M6 least-privilege.sql stops revoking from PUBLIC" "survived for PUBLIC" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m6/scripts/container/verify-runtime-role-hardening.sh"

# ── M7: السحبُ من PUBLIC يتوقّفُ على التسلسلاتِ وحدَها ─────────────────────
# لا تُستبدَلُ كلُّ `FROM PUBLIC;` بل عبارةُ التسلسلاتِ القائمةِ وحدَها، فيبقى منحُ
# PUBLIC على التسلسلِ قائماً بينما كلُّ مسارٍ آخرَ نظيف. ولأنَّ صلاحياتِ التسلسلِ
# كلَّها مباحةٌ للدورِ (USAGE/SELECT/UPDATE) لا يفصلُها القياسُ الفعليّ، فالمطلوبُ
# أن تسمّي كتلةُ التأكيدِ مُدخلَ PUBLIC في الفهرسِ نفسِه.
farm "$TMP/m7"
sed 's/^REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;$/REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM wasla_runtime;/' \
  "$ROOT/infra/db/roles/least-privilege.sql" | replace "$TMP/m7/infra/db/roles/least-privilege.sql"
expect_fail_run "M7 least-privilege.sql stops revoking PUBLIC on sequences" "still grants" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m7/scripts/container/verify-runtime-role-hardening.sh"

# ── M8: السحبُ الافتراضيُّ من PUBLIC على التسلسلاتِ يتوقّف ──────────────────
# تُحذَفُ عبارةُ `ALTER DEFAULT PRIVILEGES ... REVOKE ALL ON SEQUENCES FROM PUBLIC;`
# وحدَها، فيبقى المنحُ الافتراضيُّ لـPUBLIC على التسلسلاتِ الذي حقنَتهُ الحالةُ
# الملوّثة، ويجبُ أن تُسقِطَ كتلةُ التأكيدِ الإعدادَ باسمِ نوعِ الكائنِ نفسِه.
farm "$TMP/m8"
# العبارةُ من سطرَين، فحذفُ سطرِها الثاني وحدَهُ يتركُ `ALTER` بلا ذيلٍ ويُسقِطُ الملفَّ
# بخطأِ صياغةٍ لا بتأكيدِ الصلاحية. تُحذَفُ العبارةُ كاملةً فيبقى الملفُّ صحيحاً.
sed '/^ALTER DEFAULT PRIVILEGES FOR ROLE wasla_migrator IN SCHEMA public$/{N;/REVOKE ALL ON SEQUENCES FROM PUBLIC;/d}' \
  "$ROOT/infra/db/roles/least-privilege.sql" | replace "$TMP/m8/infra/db/roles/least-privilege.sql"
expect_fail_run "M8 least-privilege.sql keeps the PUBLIC default privilege on sequences" "on object type S survived for PUBLIC" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m8/scripts/container/verify-runtime-role-hardening.sh"

# ── M9: السحبُ على دوالِّ SECURITY DEFINER يتوقّف ────────────────────────────
# يُقيَّدُ شرطُ حلقةِ السحبِ بـ`AND false` وحدَهُ (أوّلُ ظهورٍ في الملفِّ، وهو حلقةُ
# السحبِ لا التأكيد)، فتبقى دالّةُ `SECURITY DEFINER` كما خلّفها التلويث — بمنحٍ
# مباشرٍ أو عبرَ PUBLIC. المطلوبُ أن تُسقِطَ كتلةُ التأكيدِ الإعدادَ وتسمّي الدالّةَ
# نفسَها، لا أن يسقطَ الملفُّ بخطأِ صياغة.
farm "$TMP/m9"
sed '0,/AND p\.prosecdef/s//AND false/' \
  "$ROOT/infra/db/roles/least-privilege.sql" | replace "$TMP/m9/infra/db/roles/least-privilege.sql"
expect_fail_run "M9 least-privilege.sql stops revoking SECURITY DEFINER EXECUTE" "effective EXECUTE on SECURITY DEFINER function" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m9/scripts/container/verify-runtime-role-hardening.sh"

# ── M10: المسبارُ يكفُّ عن الإبلاغِ عن EXECUTE على الدوالِّ ──────────────────
# يُقيَّدُ شرطُ has_function_privilege بـ`and false` فيصيرُ الاستعلامُ صحيحاً ولا
# يُبلِغُ عن شيء. المطلوبُ أن يسقطَ الضبطُ السلبيُّ قبلَ الإعداد: مسبارٌ لا يرى
# التلوّثَ لا يُثبتُ شيئاً عن التنظيفِ بعده.
farm "$TMP/m10"
sed "s/and has_function_privilege(current_user, p.oid, 'EXECUTE')/and false/" \
  "$ROOT/scripts/container/pg-probe.mjs" | replace "$TMP/m10/scripts/container/pg-probe.mjs"
expect_fail_run "M10 probe stops reporting function EXECUTE" "[role-hardening:dirty-not-detected]" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m10/scripts/container/verify-runtime-role-hardening.sh"

# ── M11: صلاحيةٌ غيرُ مصرَّحٍ بها تُعادُ بعد السحبِ، قبلَ التأكيد ──────────────
# هذا هو الفحصُ السلبيُّ الذي يمنعُ نجاحاً بلا قياس: السحبُ موجودٌ والتأكيدُ موجود،
# لكنَّ منحاً لاحقاً يعيدُ `EXECUTE` على دالّةٍ `SECURITY DEFINER` إلى دورِ التشغيل.
# لو كان التأكيدُ يفترضُ أنَّ سحبَهُ نجحَ لمرَّ الإعداد؛ والمطلوبُ أن يفشلَ ويسمّي
# الصلاحيةَ الباقيةَ — فالنفيُ يُقاسُ بـhas_function_privilege لا بالافتراض.
farm "$TMP/m11"
replace "$TMP/m11/infra/db/roles/least-privilege.sql" < <(
  sed '/^-- 7\. Assertion:/i GRANT EXECUTE ON FUNCTION public.role_probe_secdef_direct() TO wasla_runtime;' \
    "$ROOT/infra/db/roles/least-privilege.sql"
)
expect_fail_run "M11 an unauthorized function EXECUTE is re-granted after the revoke" "effective EXECUTE on SECURITY DEFINER function public.role_probe_secdef_direct()" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m11/scripts/container/verify-runtime-role-hardening.sh"

# ── M12: التأكيدُ يتوقّفُ عن قصرِهِ على SECURITY DEFINER ─────────────────────
# تُحذَفُ `AND p.prosecdef` من كتلةِ التأكيدِ وحدَها (الثاني في الملفِّ)، فيصيرُ
# التأكيدُ يعُدُّ كلَّ دالّةٍ يستطيعُ دورُ التشغيلِ تنفيذَها — ومنها دالّةُ التلويثِ
# العاديّةُ (INVOKER) التي يجبُ أن تبقى قابلةً للتنفيذ. المطلوبُ أن يفشلَ الإعدادُ
# ويسمّيها: لو مرَّ، لكان الحكمُ يشملُ دوالَّ `pg_trgm` الـ31 التي يحتاجُها البحثُ
# فعلاً، وهو حجبٌ زائدٌ يكسرُ المنتجَ لا تحصينٌ له.
farm "$TMP/m12"
replace "$TMP/m12/infra/db/roles/least-privilege.sql" < <(
  awk 'BEGIN{n=0} /AND p\.prosecdef/{n++; if(n==2){sub(/AND p\.prosecdef/,"AND true")}} {print}' \
    "$ROOT/infra/db/roles/least-privilege.sql"
)
expect_fail_run "M12 assertion stops restricting itself to SECURITY DEFINER (over-blocking)" "role_probe_plain" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m12/scripts/container/verify-runtime-role-hardening.sh"

# ── M13: السحبُ يعودُ إلى `ON FUNCTION` (العيبُ الذي عولِجَ في CLM-0830) ───────
# PostgreSQL يرفضُ `REVOKE … ON FUNCTION` على إجراءٍ، فالمطلوبُ أن يسقطَ الإعدادُ
# على إجراءِ التلويثِ `role_probe_secdef_proc()` ويسمّيَ السببَ. لو مرَّ لكان فرعُ
# الإجراءاتِ في الحلقةِ غيرَ مُختبَرٍ أصلاً، وهو ما سمحَ للعيبِ بالمرورِ سابقاً.
farm "$TMP/m13"
sed 's/REVOKE ALL ON ROUTINE %I/REVOKE ALL ON FUNCTION %I/' \
  "$ROOT/infra/db/roles/least-privilege.sql" | replace "$TMP/m13/infra/db/roles/least-privilege.sql"
if grep -q 'REVOKE ALL ON ROUTINE %I' "$TMP/m13/infra/db/roles/least-privilege.sql"; then
  printf '%s✗%s M13: the mutation did not apply (the ON ROUTINE revoke lines changed shape)\n' "$RED" "$RST"; FAILED=1
else
  expect_fail_run "M13 revoke loop back to ON FUNCTION (procedures not revocable)" "[role-hardening:setup-failed]" \
    env WASLA_IMAGE="$BASE" bash "$TMP/m13/scripts/container/verify-runtime-role-hardening.sh"
fi

# ── M14: صلاحيةُ EXECUTE على الإجراءِ تُعادُ بعدَ السحبِ، قبلَ التأكيد ─────────
# كـM11 لكن على إجراءٍ: التأكيدُ يجبُ أن يقيسَ الإجراءاتِ بـhas_function_privilege
# ويسمّيَ الإجراءَ نفسَه، لا أن يقتصرَ على الدوالّ.
farm "$TMP/m14"
replace "$TMP/m14/infra/db/roles/least-privilege.sql" < <(
  sed '/^-- 7\. Assertion:/i GRANT EXECUTE ON PROCEDURE public.role_probe_secdef_proc() TO wasla_runtime;' \
    "$ROOT/infra/db/roles/least-privilege.sql"
)
expect_fail_run "M14 an unauthorized procedure EXECUTE is re-granted after the revoke" "effective EXECUTE on SECURITY DEFINER function public.role_probe_secdef_proc()" \
  env WASLA_IMAGE="$BASE" bash "$TMP/m14/scripts/container/verify-runtime-role-hardening.sh"

"${DOCKER[@]}" image rm -f "$BASE-mut-tsx-script" "$BASE-mut-tsx-binary" >/dev/null 2>&1 || true

if ((FAILED)); then
  printf '%s✗ a mutation survived a gate — the gate is not measuring what it claims%s\n' "$RED" "$RST"
  exit 1
fi
printf '%s✓ all fourteen mutations fail the gate they must fail (tsx ×2, GRANT-only setup, no contaminant, weakened probe, no PUBLIC revoke, no PUBLIC revoke on sequences, no PUBLIC default-sequence revoke, no SECURITY DEFINER revoke, probe blind to function EXECUTE, unauthorized function EXECUTE re-granted, over-broad assertion, procedure revoke back to ON FUNCTION, unauthorized procedure EXECUTE re-granted)%s\n' "$GRN" "$RST"
