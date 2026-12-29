#!/usr/bin/env bash
# CLM-0878 regression (F001-N1, F150-01, F150-02). Runs the real pick-backup-run.sh — the file
# both DR workflows call — against a fake `gh` serving fixtures, so the test cannot drift from
# the workflows. Base fixture: 140 successful scheduled db-backup runs on main, every 3h; the
# newest 100 (after CLM-0875) keep no artifact, the 40 older ones hold one unexpired copy, over
# two artifact pages. Valid newest stored copy = run 1039.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../../.." && pwd)
PICK="$HERE/pick-backup-run.sh"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail=0; pass=0
ok(){ echo "PASS  $1"; pass=$((pass+1)); }
ko(){ echo "FAIL  $1"; fail=$((fail+1)); }

# Static: each workflow delegates to the shared script and keeps no inline copy of the loop.
for wf in dr-restore-drill.yml dr-replacement-restore.yml; do
  f="$ROOT/.github/workflows/$wf"
  if grep -q 'bash scripts/ops/dr-drill/pick-backup-run.sh >> "$GITHUB_OUTPUT"' "$f" && ! grep -q 'actions/artifacts' "$f"; then
    ok "static: $wf calls pick-backup-run.sh, no inline artifact loop"
  else ko "static: $wf must call pick-backup-run.sh and keep no inline artifact loop"; fi
done

# Fake gh: `gh api [--paginate] <path> --jq <filter>` → jq over fixture files.
cat > "$W/gh" <<'GH'
#!/usr/bin/env bash
set -euo pipefail
[ "$1" = api ] || exit 2; shift
PAG=0; [ "$1" = --paginate ] && { PAG=1; shift; }
P="$1"; shift; [ "$1" = --jq ] || exit 2; Q="$2"
P="${P%%\?*}"; D="$FIX/${P//\//_}"
if [ "$PAG" = 1 ]; then for pg in "$D".page*; do jq -r "$Q" "$pg"; done
else [ -f "$D.json" ] || { echo "HTTP 404 $P" >&2; exit 1; }; jq -r "$Q" "$D.json"; fi
GH
chmod +x "$W/gh"

# mkfix <dir> <variant>: writes fixtures; variant adds a NEWER candidate run 2000 that must be rejected.
mkfix(){ python3 - "$1" "$2" <<'PY'
import json,sys,os,datetime as d
out,var=sys.argv[1],sys.argv[2]; os.makedirs(out,exist_ok=True)
R="o_r"; RID=77; t0=d.datetime(2026,12,1,tzinfo=d.timezone.utc)
def w(p,o): json.dump(o,open(os.path.join(out,p),"w"))
def ts(h): return (t0+d.timedelta(hours=h)).strftime('%Y-%m-%dT%H:%M:%SZ')
w(f"repos_{R}.json",{"id":RID})
runs={}; arts=[]
def add(rid,h,art=True,path=".github/workflows/db-backup.yml",concl="success",br="main",ev="schedule",hr=RID,ahr=None):
    runs[rid]={"id":rid,"path":path,"conclusion":concl,"head_branch":br,"event":ev,"head_repository":{"id":hr},"repository":{"id":RID}}
    a=[]
    if art:
        a=[{"name":f"db-backup-{rid}","expired":False,"created_at":ts(h),"workflow_run":{"id":rid,"head_branch":br,"repository_id":RID,"head_repository_id":hr if ahr is None else ahr}}]
        arts.extend(a)
    w(f"repos_{R}_actions_runs_{rid}.json",runs[rid]); w(f"repos_{R}_actions_runs_{rid}_artifacts.json",{"artifacts":a})
for i in range(140): add(1000+i,3*i,art=i<40)
H=3*140
if var=="fork":        add(2000,H,hr=999)                 # head_repository_id differs (list + run)
if var=="fork_run":    add(2000,H,hr=999,ahr=RID)         # list claims same repo, run says fork
if var=="path":        add(2000,H,path=".github/workflows/other.yml")
if var=="failure":     add(2000,H,concl="failure")
if var=="event":       add(2000,H,ev="pull_request")
if var=="branch_run":  add(2000,H,br="feature")           # list filtered out; run also differs
if var=="two_arts":
    add(2000,H)
    extra={"name":"db-backup-2000b","expired":False,"created_at":ts(H),"workflow_run":arts[-1]["workflow_run"]}
    arts.append(extra); w(f"repos_{R}_actions_runs_2000_artifacts.json",{"artifacts":[arts[-2],extra]})
if var=="valid_newer": add(2000,H)
if var=="none":
    arts.clear()
    for i in range(140): w(f"repos_{R}_actions_runs_{1000+i}_artifacts.json",{"artifacts":[]})
arts.sort(key=lambda a:a["created_at"])                   # API order not trusted: oldest first
for n,p in enumerate(range(0,max(len(arts),1),25)): w(f"repos_{R}_actions_artifacts.page{n}",{"artifacts":arts[p:p+25]})
rl=sorted(runs.values(),key=lambda r:r["id"],reverse=True)[:100]
w(f"repos_{R}_actions_workflows_db-backup.yml_runs.page0",{"workflow_runs":rl})
PY
}
pick(){ FIX="$1" GH_BIN="$W/gh" GITHUB_REPOSITORY=o/r INPUT_RUN="${2:-}" bash "$PICK" 2>"$1/err"; }

# F001-N1: the pre-CLM-0878 source (newest 100 db-backup runs) holds no copy → fails closed.
mkfix "$W/base" base
OLD=""; for id in $(FIX="$W/base" "$W/gh" api --paginate 'repos/o/r/actions/workflows/db-backup.yml/runs' --jq '.workflow_runs[].id'); do
  [ "$(FIX="$W/base" "$W/gh" api "repos/o/r/actions/runs/$id/artifacts" --jq '.artifacts|length')" = 1 ] && { OLD=$id; break; }; done
[ -z "$OLD" ] && ok "F001-N1: newest-100-runs source finds no copy (fails closed)" || ko "F001-N1 old source unexpectedly found $OLD"
out=$(pick "$W/base") && [ "$(sed -n 's/^run=//p' <<<"$out")" = 1039 ] && grep -qx 'artifact=db-backup-1039' <<<"$out" \
  && ok "base: picks 1039 across 2 artifact pages" || ko "base: expected run=1039 ($out)"

# F150-01: a NEWER candidate failing any single origin check must be skipped, not stop the search.
for v in fork fork_run path failure event branch_run two_arts; do
  mkfix "$W/$v" "$v"
  if out=$(pick "$W/$v") && [ "$(sed -n 's/^run=//p' <<<"$out")" = 1039 ]; then ok "F150-01 $v: newer bad candidate skipped, picks 1039"
  else ko "F150-01 $v: expected 1039, got '$out' / $(tail -1 "$W/$v/err")"; fi
done
mkfix "$W/valid_newer" valid_newer
out=$(pick "$W/valid_newer") && [ "$(sed -n 's/^run=//p' <<<"$out")" = 2000 ] && ok "control: a newer valid candidate is picked (2000)" || ko "control: expected 2000 ($out)"

# INPUT_RUN goes through the same checks.
out=$(pick "$W/base" 1039) && [ "$(sed -n 's/^run=//p' <<<"$out")" = 1039 ] && ok "INPUT_RUN valid 1039 accepted" || ko "INPUT_RUN 1039 ($out)"
for v in fork path failure event; do
  if pick "$W/$v" 2000 >/dev/null; then ko "INPUT_RUN $v: bad run 2000 accepted"; else ok "INPUT_RUN $v: bad run 2000 refused"; fi
done
if pick "$W/base" 1100 >/dev/null; then ko "INPUT_RUN without a stored copy accepted"; else ok "INPUT_RUN 1100 (no stored copy) refused"; fi
if pick "$W/base" 'x;id' >/dev/null; then ko "INPUT_RUN non-numeric accepted"; else ok "INPUT_RUN non-numeric refused"; fi

# No stored copy anywhere → fails closed with the owner-action error.
mkfix "$W/none" none
if pick "$W/none" >/dev/null; then ko "none: should fail closed"; else grep -q 'no successful db-backup run found on main' "$W/none/err" && ok "none: fails closed with owner-action error" || ko "none: wrong error"; fi

echo "pick-run-selftest: ${pass} pass, ${fail} fail"
[ "$fail" = 0 ] && echo "pick-run-selftest: PASS" || { echo "pick-run-selftest: FAIL"; exit 1; }
