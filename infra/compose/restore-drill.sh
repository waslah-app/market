#!/usr/bin/env bash
# restore-drill.sh — استعادةٌ معزولةٌ لنسخةٍ مشفَّرةٍ من backup.sh وإثباتُ تطابقِ المحتوى (CLM-0791).
#
#   WASLA_BACKUP_SECRET_KEY=<مسارُ المفتاحِ الخاصِّ OpenPGP> bash infra/compose/restore-drill.sh <ملف.dump.gpg>
#   [WASLA_BACKUP_PASSPHRASE_FILE=<مسارُ ملفِّ عبارةِ المرور>]   [EXPECT_FP=<بصمةُ المصدر>]
#
# - المفتاحُ الخاصُّ **ليسَ على مضيفِ الإنتاج**: يُحضَرُ للتمرينِ وحدَه، ويُمرَّرُ مساراً (لا قيمةً)
#   ويُركَّبُ للقراءةِ في حاويةِ التمرين؛ بدونِه أو بمفتاحٍ آخرَ تفشلُ الاستعادة.
# - يتحقّقُ من بصمةِ sha256 قبلَ أيِّ شيء.
# - يُقلِعُ PostgreSQL صورةِ خدمةِ backup نفسِها (بالبصمةِ في compose.yaml) في حاويةٍ **بلا شبكةٍ**
#   (--network none، ولذا بلا كلمةِ مرور) — لا اتّصالَ بالحزمةِ الحيّةِ ولا بأيِّ قاعدةٍ إنتاجيّة.
# - فكُّ التشفيرِ والاستعادةُ داخلَ الحاويةِ في أنبوبٍ واحد: النصُّ الواضحُ لا يُكتَبُ على قرص.
# - يحسبُ بصمةَ المحتوى (postgres/fingerprint.sql) ويقارنُها بـEXPECT_FP، ويطبعُ زمنَ الاستعادة
#   (مقيسٌ لهذه النسخةِ على هذا المضيف) ولا يدّعي غيرَه.
set -euo pipefail
DUMP="${1:?ملفُّ .dump.gpg مطلوب}"
KEY="${WASLA_BACKUP_SECRET_KEY:?WASLA_BACKUP_SECRET_KEY (مسارُ المفتاحِ الخاصِّ) مطلوب — النسخةُ مشفَّرةٌ ولا تُستعادُ بدونِه}"
[[ -r "$KEY" ]] || { echo "restore-drill: المفتاحُ الخاصُّ غيرُ مقروء" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
read -ra DOCKER <<<"${DOCKER:-docker}"
PG_IMAGE="$(awk '/^  backup:/{f=1} f&&/image:/{print $2; exit}' "$HERE/compose.yaml")"
[[ "$PG_IMAGE" == *@sha256:* ]] || { echo "restore-drill: صورةُ backup غيرُ مثبّتةٍ ببصمة" >&2; exit 1; }
( cd "$(dirname "$DUMP")" && sha256sum -c "$(basename "$DUMP").sha256" )
NAME="wasla-restore-drill-$$"
cleanup() { "${DOCKER[@]}" rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
MOUNTS=(-v "$(realpath "$KEY"):/run/drill/key.asc:ro")
if [[ -n "${WASLA_BACKUP_PASSPHRASE_FILE:-}" ]]; then
  MOUNTS+=(-v "$(realpath "$WASLA_BACKUP_PASSPHRASE_FILE"):/run/drill/passphrase:ro")
fi
T0=$(date +%s.%N)
"${DOCKER[@]}" run -d --name "$NAME" --network none -e POSTGRES_HOST_AUTH_METHOD=trust \
  -e POSTGRES_USER=wasla_admin -e POSTGRES_DB=wasla_market "${MOUNTS[@]}" "$PG_IMAGE" >/dev/null
for _ in $(seq 1 60); do "${DOCKER[@]}" exec "$NAME" pg_isready -U wasla_admin -d wasla_market >/dev/null 2>&1 && break; sleep 1; done
# الأدوارُ عامّةٌ على العنقودِ فلا يحملُها pg_dump: تُنشَأُ بلا دخولٍ كي تنطبقَ GRANT كما في المصدر.
"${DOCKER[@]}" exec -i "$NAME" psql -v ON_ERROR_STOP=1 -U wasla_admin -d wasla_market -q \
  -c "CREATE ROLE wasla_migrator NOLOGIN; CREATE ROLE wasla_runtime NOLOGIN;"
"${DOCKER[@]}" exec -i "$NAME" bash -o pipefail -c '
  set -eu
  export GNUPGHOME="$(mktemp -d)"
  PP=(); [[ -s /run/drill/passphrase ]] && PP=(--pinentry-mode loopback --passphrase-file /run/drill/passphrase)
  gpg --batch --quiet "${PP[@]}" --import /run/drill/key.asc
  gpg --batch --quiet "${PP[@]}" --decrypt \
    | pg_restore --exit-on-error --no-owner -U wasla_admin -d wasla_market' < "$DUMP"
T1=$(date +%s.%N)
FP="$("${DOCKER[@]}" exec -i "$NAME" psql -U wasla_admin -d wasla_market -tA < "$HERE/postgres/fingerprint.sql" | tail -1)"
echo "restore-drill: fingerprint=$FP  restore_seconds=$(awk "BEGIN{printf \"%.2f\", $T1-$T0}")"
if [[ -n "${EXPECT_FP:-}" ]]; then
  [[ "$FP" == "$EXPECT_FP" ]] || { echo "restore-drill: ✗ البصمةُ لا تطابقُ المصدر ($EXPECT_FP)" >&2; exit 1; }
  echo "restore-drill: ✓ المحتوى المستعادُ يطابقُ المصدرَ"
fi
