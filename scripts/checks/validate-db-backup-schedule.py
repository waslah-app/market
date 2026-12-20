#!/usr/bin/env python3
"""CLM-0772 · owner decision D-05 — pin the db-backup schedule and its timezone.

GitHub Actions evaluates `on.schedule[].cron` in UTC. The workflow must not
set any other timezone. The expected run times (UTC and Asia/Riyadh) are
written in the workflow comment, and rpo-from-history.py uses the same slots.
A green schedule does not mean a backup exists. Only a run whose dump, encryption
and restore test pass counts as a backup. That rule must stay in the comment.

Usage: validate-db-backup-schedule.py [--self-test]
"""
import re, sys, pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
WF = ROOT / ".github/workflows/db-backup.yml"
RPO = ROOT / "scripts/ops/dr-drill/rpo-from-history.py"
CRON = "23 */3 * * *"
UTC = [f"{h:02d}:23" for h in range(0, 24, 3)]
RIYADH = [f"{(h + 3) % 24:02d}:23" for h in range(0, 24, 3)]


def problems(wf: str, rpo: str) -> list:
    out = []
    crons = re.findall(r"^\s*-\s*cron:\s*['\"]([^'\"]+)['\"]", wf, re.M)
    if crons != [CRON]:
        out.append(f"schedule must be exactly ['{CRON}'], found {crons}")
    if re.search(r"^\s*timezone\s*:", wf, re.M):
        out.append("a `timezone:` key is set; the decision pins UTC (GitHub default)")
    if "TZ: UTC" not in wf:
        out.append("comment must state `TZ: UTC`")
    for t in UTC:
        if f"{t} UTC" not in wf and t not in wf:
            out.append(f"UTC run time {t} not documented")
    if "Asia/Riyadh" not in wf or not all(t in wf for t in RIYADH):
        out.append("Asia/Riyadh run times not documented: " + ", ".join(RIYADH))
    if "schedule success is not backup success" not in wf:
        out.append("comment must state: schedule success is not backup success")
    if "CRON_EVERY_H, CRON_MINUTE = 3, 23" not in rpo or "timezone.utc" not in rpo:
        out.append("rpo-from-history.py must use the same UTC slots (3 h at :23)")
    return out


def main() -> int:
    wf, rpo = WF.read_text(), RPO.read_text()
    if "--self-test" in sys.argv:
        cases = {
            "wrong cron": (wf.replace(CRON, "0 */6 * * *"), rpo),
            "timezone key": (wf.replace("  schedule:\n", "  schedule:\n    timezone: Asia/Riyadh\n", 1), rpo),
            "no riyadh doc": (wf.replace("Asia/Riyadh", "local"), rpo),
            "no disclaimer": (wf.replace("schedule success is not backup success", ""), rpo),
            "rpo drift": (wf, rpo.replace("CRON_EVERY_H, CRON_MINUTE = 3, 23", "CRON_EVERY_H, CRON_MINUTE = 6, 0")),
        }
        bad = [n for n, (w, r) in cases.items() if not problems(w, r)]
        if bad or problems(wf, rpo):
            print("SELF-TEST FAIL:", bad or problems(wf, rpo)); return 1
        print(f"SELF-TEST OK · {len(cases)} mutations rejected"); return 0
    p = problems(wf, rpo)
    for x in p:
        print("::error::db-backup schedule:", x)
    if not p:
        print(f"OK · cron '{CRON}' UTC · UTC {', '.join(UTC)} · Asia/Riyadh {', '.join(RIYADH)}")
    return 1 if p else 0


if __name__ == "__main__":
    sys.exit(main())
