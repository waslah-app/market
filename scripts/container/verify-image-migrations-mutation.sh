#!/usr/bin/env bash
# verify-image-migrations-mutation.sh — negative control for verify-image-migrations.sh,
# run in CI on every head (job image-supply-chain). (CLM-0779 · review of #75)
#
# Review acceptance test: "a mutation that puts `tsx` back into one service's
# `db:migrate:runtime` must fail THIS job, not only runtime_artifacts.py". A check that
# has never been seen failing proves nothing, so the job derives two mutated images from
# the image it just built and requires verify-image-migrations.sh to FAIL on each, for the
# stated reason:
#
#   M1  `@wasla/marketplace-service` db:migrate:runtime = `tsx src/db/migrate-cli.ts`
#       ⇒ that package's migration exits 127 (no tsx in the runtime image).
#   M2  a `tsx` executable is put back into the image (`/app/node_modules/.bin/tsx`)
#       ⇒ the "no tsx in the image" check fails, even though every migration passes.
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
FAILED=0

mutate() { # mutate <tag> <RUN line> — derived image, no build context
  printf 'FROM %s\nUSER root\nRUN %s\nUSER node\n' "$BASE" "$2" \
    | "${DOCKER[@]}" build --quiet --tag "$1" - >/dev/null
}

expect_fail() { # expect_fail <label> <tag> <needle>
  local out code
  out="$(bash "$VERIFY" "$2" 2>&1)"; code=$?
  if [[ "$code" != 0 ]] && grep -qF -- "$3" <<<"$out"; then
    printf '%s✓%s %s: verify-image-migrations.sh fails (exit %s) — «%s»\n' "$GRN" "$RST" "$1" "$code" "$3"
  else
    printf '%s✗%s %s: expected failure containing «%s», got exit %s\n' "$RED" "$RST" "$1" "$3" "$code"
    tail -15 <<<"$out" | sed 's/^/    /'
    FAILED=1
  fi
}

mutate "$BASE-mut-tsx-script" "node -e \"const fs=require('fs'),f='/app/services/marketplace/package.json',d=JSON.parse(fs.readFileSync(f,'utf8'));d.scripts['db:migrate:runtime']='tsx src/db/migrate-cli.ts';fs.writeFileSync(f,JSON.stringify(d,null,2))\""
expect_fail "M1 tsx in @wasla/marketplace-service db:migrate:runtime" "$BASE-mut-tsx-script" \
  "@wasla/marketplace-service (active): المحاولةُ 1 خرجَتْ بـ127"

mutate "$BASE-mut-tsx-binary" "mkdir -p /app/node_modules/.bin && printf '#!/bin/sh\\nexit 0\\n' > /app/node_modules/.bin/tsx && chmod 755 /app/node_modules/.bin/tsx"
expect_fail "M2 tsx executable back in the image" "$BASE-mut-tsx-binary" \
  "tsx في الصورةِ المنشورة"

"${DOCKER[@]}" image rm -f "$BASE-mut-tsx-script" "$BASE-mut-tsx-binary" >/dev/null 2>&1 || true

if ((FAILED)); then
  printf '%s✗ the migration check did not catch a mutation — it is not a gate%s\n' "$RED" "$RST"
  exit 1
fi
printf '%s✓ both tsx mutations fail verify-image-migrations.sh%s\n' "$GRN" "$RST"
