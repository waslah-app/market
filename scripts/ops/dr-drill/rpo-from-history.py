#!/usr/bin/env python3
"""M6-18B · CLM-0430 — measured RPO from the real history of db-backup.yml on main.

RPO for this mitigation = the longest time production data was NOT covered by a newer
successful, restore-verified backup. It is measured from the GitHub Actions run history
(what actually ran), not from the cron expression (what was asked for).

Usage: rpo-from-history.py <out.json> [days=7]
Env:   GH_TOKEN, GITHUB_REPOSITORY (read-only `actions: read`)
Fails (exit 1) if the window has no successful backup.

CLM-0875 (owner decision D-1, 2026-12-28): db-backup.yml no longer stores its encrypted copy
as an Actions artifact. A run that succeeded but stored no `db-backup-*` artifact is a verified
pipeline, not a recovery point: it is counted in `runs_success_without_stored_copy` and NOT in
the RPO gaps. RPO is the gap between stored copies only, so it grows honestly until the
off-GitHub destination exists, and this script fails once the window has no stored copy.
"""
import datetime as dt, json, os, subprocess, sys

out = sys.argv[1]; days = int(sys.argv[2]) if len(sys.argv) > 2 else 7
repo = os.environ["GITHUB_REPOSITORY"]
now = dt.datetime.now(dt.timezone.utc); since = now - dt.timedelta(days=days)
raw = subprocess.run(
    ["gh", "api", "--paginate", f"repos/{repo}/actions/workflows/db-backup.yml/runs?branch=main&per_page=100",
     "--jq", ".workflow_runs[] | [.id, .event, .status, .conclusion, .run_started_at, .updated_at] | @tsv"],
    check=True, capture_output=True, text=True).stdout
p = lambda s: dt.datetime.fromisoformat(s.replace("Z", "+00:00"))
runs = []
for line in raw.splitlines():
    rid, ev, st, concl, start, upd = line.split("\t")
    if st != "completed" or p(start) < since:
        continue
    runs.append({"id": int(rid), "event": ev, "conclusion": concl, "started": p(start), "finished": p(upd)})
runs.sort(key=lambda r: r["started"])
def stored(run_id):
    """True when the run uploaded a db-backup-* artifact (expired or not: it existed then)."""
    names = subprocess.run(
        ["gh", "api", f"repos/{repo}/actions/runs/{run_id}/artifacts?per_page=100",
         "--jq", ".artifacts[].name"], check=True, capture_output=True, text=True).stdout.split()
    return any(n.startswith("db-backup-") for n in names)

succeeded = [r for r in runs if r["conclusion"] == "success"]
ok = [r for r in succeeded if stored(r["id"])]
unstored = [r for r in succeeded if r not in ok]
if not ok:
    print(f"RPO FAIL · no successful db-backup run on main with a stored copy in the last {days} days "
          f"({len(unstored)} successful run(s) stored none — CLM-0875)"); sys.exit(1)
# a backup's recovery point is when its dump was taken ≈ run start (dump is the first data step)
pts = [r["started"] for r in ok]
gaps = [(b - a).total_seconds() for a, b in zip(pts, pts[1:])]
gaps.append((now - pts[-1]).total_seconds())   # the gap still open right now
sched = [r for r in runs if r["event"] == "schedule"]
delays = []
CRON_EVERY_H, CRON_MINUTE = 3, 23  # cron '23 */3 * * *' (CLM-0772; was '0 0/6 * * *')
for r in sched:  # nominal slot = latest HH:23 with HH % 3 == 0 at or before the start
    s = r["started"]
    slot = s.replace(hour=s.hour - s.hour % CRON_EVERY_H, minute=CRON_MINUTE, second=0, microsecond=0)
    if slot > s:
        slot -= dt.timedelta(hours=CRON_EVERY_H)
    delays.append((s - slot).total_seconds())
h = lambda x: round(x / 3600, 2)
res = {
    "window_days": days, "measured_at": now.isoformat(),
    "runs_completed": len(runs), "runs_success": len(ok),
    "runs_success_without_stored_copy": [{"id": r["id"], "at": r["started"].isoformat()} for r in unstored],
    "runs_failed": [{"id": r["id"], "at": r["started"].isoformat()} for r in runs if r["conclusion"] != "success"],
    "cron_nominal_interval_hours": CRON_EVERY_H,
    "cron_timezone": "UTC",
    "scheduled_start_delay_hours": {"min": h(min(delays)) if delays else None, "max": h(max(delays)) if delays else None},
    "rpo_worst_gap_hours": h(max(gaps)), "rpo_median_gap_hours": h(sorted(gaps)[len(gaps) // 2]),
    "rpo_current_open_gap_hours": h(gaps[-1]),
    "latest_success": {"id": ok[-1]["id"], "started": ok[-1]["started"].isoformat()},
    "adr_052_t1_rpo_minutes": 5,
    "meets_adr_052_t1": max(gaps) <= 300,
}
json.dump(res, open(out, "w"), indent=2); print(json.dumps(res))
print(f"RPO MEASURED · worst {res['rpo_worst_gap_hours']} h · median {res['rpo_median_gap_hours']} h · "
      f"ADR-052 T1 5 min met: {res['meets_adr_052_t1']}")
