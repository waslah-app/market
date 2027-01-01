#!/bin/bash
# backup.sh — نسخةٌ منطقيّةٌ كاملةٌ مشفَّرةٌ بمفتاحٍ عامٍّ قبلَ أن تلمسَ القرص (CLM-0791).
#
# - الدورُ wasla_backup (pg_read_all_data · لا كتابة)، لا المشرف.
# - pg_dump -Fc | gpg --encrypt --recipient-file: النصُّ الواضحُ لا يُكتَبُ على قرصٍ أبداً؛ على
#   المضيفِ المفتاحُ العامُّ وحدَه (secrets/backup_pubkey.asc)، والخاصُّ خارجَه (restore-drill.sh يطلبُه).
# - فهرسُ النسخةِ يُقرأُ من التدفّقِ نفسِه (pg_restore --list) قبلَ التشفير؛ فشلُه يُسقِطُ النسخة.
#   pg_restore --list يكتفي بالفهرسِ ويخرج، فيُصرَّفُ باقي التدفّقِ (cat > /dev/null) وإلّا ماتَ tee
#   بـSIGPIPE (141) وأسقطَ pipefail النسخةَ كلَّها — قِيسَ في CI على ac27c917.
# - pg_dump لا يحملُ كلماتِ مرورِ الأدوار (تلك في pg_dumpall --roles-only وحدَه).
# - كلمةُ المرورِ في PGPASSFILE على tmpfs، لا في وسيطٍ ولا في متغيّرِ بيئة.
# - لا يُرفَعُ شيءٌ خارجَ المضيف: النقلُ خارجَ الموقعِ وWORM والاحتفاظُ قرارُ المالكِ غيرُ مُتَّخذ.
set -euo pipefail
umask 077
export HOME="${HOME:-/tmp}"
GNUPGHOME="$(mktemp -d)"; export GNUPGHOME
TOC="$(mktemp -d)"
trap 'rm -rf "$GNUPGHOME" "$TOC"' EXIT
SECRETS="${WASLA_BACKUP_SECRETS_DIR:-/run/secrets}" DIR="${WASLA_BACKUP_OUT_DIR:-/backups}"
PUB="$SECRETS/backup_pubkey"
[[ -s "$PUB" ]] || { echo "backup: المفتاحُ العامُّ غائب (secrets/backup_pubkey.asc)" >&2; exit 1; }
printf '%s:%s:%s:%s:%s\n' "$PGHOST" "${PGPORT:-5432}" "$PGDATABASE" "$PGUSER" "$(cat "$SECRETS/pg_backup_password")" > "$PGPASSFILE"
NAME="wasla_market-$(date -u +%Y%m%dT%H%M%SZ).dump.gpg"
OUT="$DIR/$NAME"
pg_dump --format=custom --no-owner "$PGDATABASE" \
  | tee >(pg_restore --list > "$TOC/list" 2>"$TOC/err"; echo $? > "$TOC/rc"; cat > /dev/null) \
  | gpg --batch --quiet --no-tty --trust-model always --recipient-file "$PUB" \
        --compress-algo none --cipher-algo AES256 --encrypt --output "$OUT.partial"
wait 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$TOC/rc" ]] && break; sleep 0.2; done
[[ "$(cat "$TOC/rc" 2>/dev/null)" == 0 ]] || { echo "backup: فهرسُ pg_restore --list أخفق" >&2; rm -f "$OUT.partial"; exit 1; }
[[ "$(head -c 5 "$OUT.partial")" != PGDMP ]] || { echo "backup: الناتجُ غيرُ مشفَّر" >&2; rm -f "$OUT.partial"; exit 1; }
mv "$OUT.partial" "$OUT"
( cd "$DIR" && sha256sum "$NAME" > "$NAME.sha256" )
echo "backup: $NAME $(wc -c < "$OUT") bytes · $(grep -c ' TABLE DATA ' "$TOC/list") TABLE DATA entries · encrypted (OpenPGP, public key only on this host)"
