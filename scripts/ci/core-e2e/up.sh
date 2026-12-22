#!/usr/bin/env bash
# scripts/ci/core-e2e/up.sh — real WASLA CORE + MARKET processes on one runner (M8-04 · CLM-0709).
#
# Brings up, on loopback only and with throw-away credentials minted here:
#   1. CORE's own PostgreSQL database (`core_e2e`) migrated by CORE's own runner;
#   2. a CORE organization and three credentials minted by CORE's own bootstrap
#      commands (wasla-market `service`, wasla-move `service`, an operator
#      `platform_admin`) — no token exists before this script runs;
#   3. a local CA and a leaf for 127.0.0.1 (CORE delivers only to https);
#   4. CORE's API (`node dist/server.js`) and relay (`node dist/relay.js`),
#      NODE_ENV=production so CORE refuses the in-memory backend. The relay runs
#      CORE's real Telegram adapter (CLM-0741) against a Bot API SIMULATOR that
#      the cross-system test serves on https://127.0.0.1:$TELEGRAM_PORT: the token
#      is a throw-away string of the Bot API's shape minted here, and nothing
#      leaves the runner — a real bot token is never used by CI;
#   5. MARKET's two delivery databases (one for the in-process suites, one for
#      the long-running processes), each created from `contracts/schema.sql`,
#      and an empty marketplace database the customer-review ⇄ CORE suite
#      migrates itself (its pg-harness applies the marketplace migrations).
#
# Output: `$CORE_E2E_WORK/env` (KEY=VALUE lines) and, under GitHub Actions, the
# same lines appended to $GITHUB_ENV with every token and secret masked first.
#
# Refuses any database host that is not loopback: this script is never pointed
# at a shared or production database (PROJECT_RULES · no production changes).
#
# Required: CORE_DIR (a built wasla-core checkout), PG_ADMIN_URL
#   (postgres://user:pass@127.0.0.1:5432 — no database part).
set -euo pipefail

: "${CORE_DIR:?CORE_DIR is required (a built wasla-core checkout)}"
: "${PG_ADMIN_URL:?PG_ADMIN_URL is required (postgres://user:pass@127.0.0.1:5432)}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
WORK="${CORE_E2E_WORK:-$ROOT/.core-e2e}"
CORE_PORT="${CORE_E2E_CORE_PORT:-18080}"
TELEGRAM_PORT="${CORE_E2E_TELEGRAM_PORT:-19445}"
mkdir -p "$WORK/logs" "$WORK/tls" "$WORK/pids"

host="$(printf '%s' "$PG_ADMIN_URL" | sed -E 's#^[a-z]+://([^@]*@)?([^:/]+).*#\2#')"
case "$host" in
  127.0.0.1|localhost) ;;
  *) echo "core-e2e: refusing non-loopback database host '$host'" >&2; exit 2 ;;
esac

log() { printf 'core-e2e: %s\n' "$*"; }
psql_admin() { PGOPTIONS="-c client_min_messages=warning" psql "$PG_ADMIN_URL/postgres" -v ON_ERROR_STOP=1 -qAtc "$1"; }

# CORE_E2E_DB_PREFIX lets a shared local PostgreSQL host several runs without one
# run dropping another's databases (CI leaves it empty: one runner, one run).
DB_PREFIX="${CORE_E2E_DB_PREFIX:-}"
# Empty is valid (CI). A bash regex, not grep: `printf '' | grep` sees no line and
# fails, which turned the empty CI value into a refusal (core-e2e run 49068558721).
if [[ -n "$DB_PREFIX" && ! "$DB_PREFIX" =~ ^[a-z][a-z0-9_]*$ ]]; then
  echo "core-e2e: CORE_E2E_DB_PREFIX must match [a-z][a-z0-9_]* (got an invalid value)" >&2; exit 2
fi
CORE_DB_NAME="${DB_PREFIX}core_e2e"
DELIVERY_IT_DB_NAME="${DB_PREFIX}market_delivery_it"
DELIVERY_E2E_DB_NAME="${DB_PREFIX}market_delivery_e2e"
MARKETPLACE_IT_DB_NAME="${DB_PREFIX}market_marketplace_it"
for db in "$CORE_DB_NAME" "$DELIVERY_IT_DB_NAME" "$DELIVERY_E2E_DB_NAME" "$MARKETPLACE_IT_DB_NAME"; do
  psql_admin "DROP DATABASE IF EXISTS $db WITH (FORCE)"
  psql_admin "CREATE DATABASE $db"
done
CORE_DB="$PG_ADMIN_URL/$CORE_DB_NAME"
DELIVERY_IT_DB="$PG_ADMIN_URL/$DELIVERY_IT_DB_NAME"
DELIVERY_E2E_DB="$PG_ADMIN_URL/$DELIVERY_E2E_DB_NAME"
MARKETPLACE_IT_DB="$PG_ADMIN_URL/$MARKETPLACE_IT_DB_NAME"

log "CORE migrations ($(git -C "$CORE_DIR" rev-parse HEAD))"
( cd "$CORE_DIR" && DATABASE_URL="$CORE_DB" node scripts/db-migrate.mjs up ) >"$WORK/logs/core-migrate.log"
tail -n 1 "$WORK/logs/core-migrate.log"

json_field() { node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const v=JSON.parse(s)[process.argv[1]];if(v===undefined){process.exit(3)}process.stdout.write(String(v))})' "$1"; }

ORG="$(cd "$CORE_DIR" && DATABASE_URL="$CORE_DB" node dist/platform/bootstrap/organization-main.js --key market-core-e2e --name "Market Core E2E" --country SA | json_field organization_id)"
credential() {
  ( cd "$CORE_DIR" && DATABASE_URL="$CORE_DB" node dist/platform/bootstrap/main.js --service-name "$1" --organization "$ORG" --roles "$2" ) | json_field access_token
}
MARKET_TOKEN="$(credential wasla-market service)"
MOVE_TOKEN="$(credential wasla-move service)"
OPERATOR_TOKEN="$(credential core-e2e-operator platform_admin)"
MARKET_SECRET="$(openssl rand -hex 32)"
MOVE_SECRET="$(openssl rand -hex 32)"
# Shape only (`<digits>:<20+ url-safe>`), for the simulator: not a Telegram credential.
TELEGRAM_SIM_TOKEN="1$(openssl rand -hex 4 | tr -dc 0-9 | head -c 8):$(openssl rand -hex 20)"

log "local CA and 127.0.0.1 leaf"
(
  cd "$WORK/tls"
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=core-e2e-ca" -keyout ca.key -out ca.pem 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -subj "/CN=127.0.0.1" -keyout leaf.key -out leaf.csr 2>/dev/null
  printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\nbasicConstraints=CA:FALSE\n' >leaf.ext
  openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 1 -extfile leaf.ext -out leaf.pem 2>/dev/null
)

start() { # name, logfile, command...
  local name="$1"; shift
  ( "$@" >"$WORK/logs/$name.log" 2>&1 & echo $! >"$WORK/pids/$name" )
  log "started $name (pid $(cat "$WORK/pids/$name"))"
}
wait_http() { # url, name
  for _ in $(seq 1 120); do
    if curl -fsS -o /dev/null "$1" 2>/dev/null; then log "$2 is up"; return 0; fi
    sleep 0.5
  done
  echo "core-e2e: $2 did not come up at $1" >&2
  tail -n 50 "$WORK/logs/$2.log" >&2 || true
  exit 1
}

# The credentials (DATABASE_URL, TELEGRAM_BOT_TOKEN) reach node through the ENVIRONMENT
# only: `export` inside the backgrounded subshell, then `exec node`. They used to be
# arguments of `env -C … DATABASE_URL=…`, which put them in /proc/<pid>/cmdline of the
# `env` process (readable by any local user via `ps`). Guarded by
# scripts/checks/validate-no-secret-argv.sh.
run_core_api() {
  cd "$CORE_DIR" || exit 1
  export NODE_ENV=production DATABASE_URL="$CORE_DB" PORT="$CORE_PORT"
  exec node dist/server.js
}
run_core_relay() {
  cd "$CORE_DIR" || exit 1
  export NODE_ENV=production DATABASE_URL="$CORE_DB" NODE_EXTRA_CA_CERTS="$WORK/tls/ca.pem" \
    OUTBOX_RELAY_INTERVAL_MS=200 NOTIFICATION_DISPATCH_INTERVAL_MS=200 \
    TELEGRAM_BOT_TOKEN="$TELEGRAM_SIM_TOKEN" TELEGRAM_API_BASE="https://127.0.0.1:$TELEGRAM_PORT"
  exec node dist/relay.js
}
start core-api run_core_api
wait_http "http://127.0.0.1:$CORE_PORT/health" core-api
start core-relay run_core_relay

log "MARKET delivery schema (contracts/schema.sql)"
for url in "$DELIVERY_IT_DB" "$DELIVERY_E2E_DB"; do
  ( cd "$ROOT" && DATABASE_URL="$url" pnpm --silent --filter @wasla/delivery-service db:migrate ) >>"$WORK/logs/market-migrate.log"
done

ENV_FILE="$WORK/env"
{
  echo "WASLA_CORE_E2E_REQUIRED=1"
  echo "WASLA_CORE_E2E_URL=http://127.0.0.1:$CORE_PORT"
  echo "WASLA_CORE_E2E_ORG=$ORG"
  echo "WASLA_CORE_E2E_MARKET_TOKEN=$MARKET_TOKEN"
  echo "WASLA_CORE_E2E_MOVE_TOKEN=$MOVE_TOKEN"
  echo "WASLA_CORE_E2E_OPERATOR_TOKEN=$OPERATOR_TOKEN"
  echo "WASLA_CORE_E2E_MARKET_SECRET=$MARKET_SECRET"
  echo "WASLA_CORE_E2E_MOVE_SECRET=$MOVE_SECRET"
  echo "WASLA_CORE_E2E_TLS_CERT=$WORK/tls/leaf.pem"
  echo "WASLA_CORE_E2E_TLS_KEY=$WORK/tls/leaf.key"
  echo "WASLA_CORE_E2E_CA=$WORK/tls/ca.pem"
  echo "WASLA_CORE_E2E_TELEGRAM_PORT=$TELEGRAM_PORT"
  echo "WASLA_CORE_E2E_DELIVERY_IT_DATABASE_URL=$DELIVERY_IT_DB"
  echo "WASLA_CORE_E2E_DELIVERY_DATABASE_URL=$DELIVERY_E2E_DB"
  echo "WASLA_CORE_E2E_MARKETPLACE_IT_DATABASE_URL=$MARKETPLACE_IT_DB"
  echo "WASLA_CORE_IT_URL=http://127.0.0.1:$CORE_PORT"
  echo "WASLA_CORE_IT_ORG=$ORG"
  echo "WASLA_CORE_IT_MARKET_TOKEN=$MARKET_TOKEN"
  echo "WASLA_CORE_IT_OPERATOR_TOKEN=$OPERATOR_TOKEN"
  echo "WASLA_CORE_IT_REQUIRED=1"
} >"$ENV_FILE"
chmod 600 "$ENV_FILE"

if [ -n "${GITHUB_ENV:-}" ]; then
  for v in "$MARKET_TOKEN" "$MOVE_TOKEN" "$OPERATOR_TOKEN" "$MARKET_SECRET" "$MOVE_SECRET" "$TELEGRAM_SIM_TOKEN"; do echo "::add-mask::$v"; done
  cat "$ENV_FILE" >>"$GITHUB_ENV"
fi
log "ready · CORE $(git -C "$CORE_DIR" rev-parse --short HEAD) on :$CORE_PORT · org $ORG · env in $ENV_FILE"
