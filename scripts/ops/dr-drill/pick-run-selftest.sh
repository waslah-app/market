#!/usr/bin/env bash
# F001-N1 repro: 140 successful db-backup runs on main, every 3h. The newest 100 (after CLM-0875)
# keep no artifact; the 40 older ones still hold one unexpired db-backup-* artifact.
set -euo pipefail
# CLM-0878 regression for the candidate pipeline used in dr-restore-drill.yml and
# dr-replacement-restore.yml (keep the jq filter below identical to the workflows).
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; cd "$W"
python3 - <<'PY'
import json,datetime as d
t0=d.datetime(2026,12,1,tzinfo=d.timezone.utc); runs=[];arts=[]
for i in range(140):
    rid=1000+i; ts=(t0+d.timedelta(hours=3*i)).strftime('%Y-%m-%dT%H:%M:%SZ')
    runs.append({"id":rid,"created_at":ts})
    if i<40: arts.append({"name":f"db-backup-{i}","expired":False,"created_at":ts,"workflow_run":{"id":rid,"head_branch":"main"}})
runs.sort(key=lambda r:r["created_at"],reverse=True)
json.dump({"workflow_runs":runs[:100]},open("runs_page1.json","w"))          # API returns newest 100
for p in range(0,len(arts),100): pass
arts.sort(key=lambda a:a["created_at"],reverse=True)
json.dump({"artifacts":arts},open("artifacts_all.json","w"))
PY
has_art(){ jq --argjson id "$1" '[.artifacts[]|select(.workflow_run.id==$id)]|length' artifacts_all.json; }
OLD=""; for id in $(jq -r '.workflow_runs[].id' runs_page1.json); do [ "$(has_art $id)" = 1 ] && { OLD=$id; break; }; done
NEW=""; for id in $(jq -r '.artifacts[] | select(.name|startswith("db-backup-")) | select(.expired|not) | select(.workflow_run.head_branch=="main") | "\(.created_at) \(.workflow_run.id)"' artifacts_all.json | sort -r | awk '!seen[$2]++ {print $2}'); do [ "$(has_art $id)" = 1 ] && { NEW=$id; break; }; done
echo "old loop (newest 100 runs): RUN='${OLD:-<none> → drill fails closed}'"
echo "new loop (artifact list, all pages): RUN='${NEW}' (expected 1039, newest stored copy)"
if [ "$NEW" = 1039 ] && [ -z "$OLD" ]; then echo "F001-N1 selftest: PASS (old fails closed, new picks newest stored copy)"; else echo "F001-N1 selftest: FAIL"; exit 1; fi
