#!/usr/bin/env bash
# CLM-0878 (F001-N1, F150-01) — picks the stored db-backup artifact for dr-restore-drill.yml and
# dr-replacement-restore.yml. Single source: both workflows call this file, and
# pick-run-selftest.sh runs this same file against a fake `gh`, so no copy of the filter exists.
#
# Env: GITHUB_REPOSITORY (owner/repo), INPUT_RUN (optional run id), GH_BIN (default gh).
# Stdout: "run=<id>" and "artifact=<name>" (append to $GITHUB_OUTPUT). Diagnostics: stderr.
#
# A run is accepted only when ALL hold (GET actions/runs/{id}):
#   path == .github/workflows/db-backup.yml · conclusion == success · head_branch == main ·
#   event ∈ {schedule, workflow_dispatch} · head_repository.id == repository.id == this repo id ·
#   exactly one unexpired db-backup-* artifact.
# Without INPUT_RUN, candidates come from the repo artifact list, ALL pages, newest first (not the
# newest 100 db-backup runs, which stop holding a copy ~12.5 days after CLM-0875 while copies live
# 30 days). A candidate that fails a check is skipped and the next one is tried.
set -euo pipefail
GH="${GH_BIN:-gh}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
REPO_ID=$("$GH" api "repos/${GITHUB_REPOSITORY}" --jq '.id')
[[ "$REPO_ID" =~ ^[0-9]+$ ]] || { echo "::error::cannot read the repository id" >&2; exit 1; }

# check_run <id> → prints the artifact name on success; prints the reason on stderr and returns 1.
check_run() {
  local id="$1" info name
  [[ "$id" =~ ^[0-9]+$ ]] || { echo "run '${id}': not a numeric id" >&2; return 1; }
  info=$("$GH" api "repos/${GITHUB_REPOSITORY}/actions/runs/${id}" \
    --jq '[.path, .conclusion, .head_branch, .event, (.head_repository.id|tostring), (.repository.id|tostring)] | join(" ")') \
    || { echo "run ${id}: cannot read the run" >&2; return 1; }
  case "$info" in
    ".github/workflows/db-backup.yml success main schedule ${REPO_ID} ${REPO_ID}" | \
    ".github/workflows/db-backup.yml success main workflow_dispatch ${REPO_ID} ${REPO_ID}") ;;
    *) echo "run ${id}: rejected (path conclusion branch event head_repo repo = ${info})" >&2; return 1 ;;
  esac
  name=$("$GH" api "repos/${GITHUB_REPOSITORY}/actions/runs/${id}/artifacts" \
    --jq '[.artifacts[] | select(.name|startswith("db-backup-")) | select(.expired|not)] | if length==1 then .[0].name else "" end') \
    || { echo "run ${id}: cannot list its artifacts" >&2; return 1; }
  [ -n "$name" ] || { echo "run ${id}: rejected (not exactly one unexpired db-backup-* artifact)" >&2; return 1; }
  printf '%s\n' "$name"
}

RUN="" NAME=""
if [ -n "${INPUT_RUN:-}" ]; then
  NAME=$(check_run "$INPUT_RUN") || { echo "::error::run ${INPUT_RUN} is not a successful db-backup.yml run on main of this repository with one stored copy" >&2; exit 1; }
  RUN="$INPUT_RUN"
else
  CANDIDATES=$("$GH" api --paginate "repos/${GITHUB_REPOSITORY}/actions/artifacts?per_page=100" \
    --jq '.artifacts[] | select(.name|startswith("db-backup-")) | select(.expired|not) | select(.workflow_run.head_branch=="main") | select(.workflow_run.head_repository_id == .workflow_run.repository_id) | "\(.created_at) \(.workflow_run.id)"' \
    | sort -r | awk '!seen[$2]++ {print $2}')
  for id in $CANDIDATES; do
    if NAME=$(check_run "$id"); then RUN="$id"; break; fi
  done
fi
[ -n "$RUN" ] || { echo "::error::no successful db-backup run found on main — there is no stored backup to restore (CLM-0875: none is stored after D-1 until the off-GitHub destination exists). Owner action: docs/14-runbooks/DB_BACKUP_SECRETS.md, then dispatch db-backup.yml." >&2; exit 1; }
echo "run=${RUN}"
echo "artifact=${NAME}"
echo "backup run ${RUN} · artifact ${NAME}" >&2
