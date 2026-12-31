#!/usr/bin/env bash
# validate-local-stack.sh — يولِّدُ إعدادَ Compose النهائيَّ بقيمٍ وهميّةٍ ويمرّرُه للحارس (CLM-0791).
# لا يُقلِعُ شيئاً ولا يقرأُ سرّاً: `docker compose config` فقط.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
L="$ROOT/infra/compose"
read -ra DOCKER <<<"${DOCKER:-docker}"
python3 "$ROOT/scripts/checks/validate-local-stack.py" --self-test
# من verify.sh: بلا Docker Compose يبقى الاختبارُ الذاتيُّ وحدَه، ويُقالُ ذلك صراحةً (لا نجاحَ صامت).
# سيرُ العمل deploy-smoke.yml (وظيفةُ deploy-compose-smoke) يشغّلُ المسارَ الكاملَ دائماً على مُشغِّلٍ فيه Docker.
if ! "${DOCKER[@]}" compose version >/dev/null 2>&1; then
  echo "validate-local-stack: Docker Compose غيرُ متاحٍ هنا — نُفِّذَ الاختبارُ الذاتيُّ فقط؛ الفحصُ الكاملُ في .github/workflows/deploy-smoke.yml (وظيفةُ deploy-compose-smoke)"
  exit 0
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/secrets" "$TMP/env"
for f in pg_admin_password pg_migrator_password pg_runtime_password pg_backup_password backup_pubkey.asc; do : > "$TMP/secrets/$f"; done
# ملفّا البيئةِ فارغانِ مؤقّتان دائماً: `compose config` يُدمِجُ محتوى env_file في ناتجِه، فلا يُقرأُ
# market.env/migrate.env الحقيقيّانِ على مضيفٍ مُعَدٍّ أبداً (لا سرَّ في الناتجِ ولا في الملفِّ المؤقّت).
# وفيهما علامتانِ فقط يقرؤهما الحارسُ ليعرفَ أيُّ خدمةٍ تقرأُ أيَّ ملفّ (Compose لا يُبقي env_file في ناتجِه).
echo "WASLA_LOCAL_ENV_MARKET=1" > "$TMP/env/market.env"; echo "WASLA_LOCAL_ENV_MIGRATE=1" > "$TMP/env/migrate.env"
WASLA_MARKET_IMAGE=wasla-market-image-under-test WASLA_SECRETS_DIR="$TMP/secrets" \
  WASLA_MARKET_ENV="$TMP/env/market.env" WASLA_MIGRATE_ENV="$TMP/env/migrate.env" \
  "${DOCKER[@]}" compose --project-directory "$L" -f "$L/compose.yaml" \
  --profile backup --profile core-identity config --format json > "$TMP/config.json"
python3 "$ROOT/scripts/checks/validate-local-stack.py" "$TMP/config.json"
