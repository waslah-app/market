#!/usr/bin/env python3
"""CLM-0891 · R10-ENV-DOC-01 — no workflow comment may claim Environment protection that does not exist.

GitHub creates a missing Environment on first use, with NO protection rules. So a
workflow that says "Environment X: required reviewer, main only" while X does not
exist is a false safety claim. This check reads infra/github/environments.json (the
recorded result of `gh api repos/waslah-app/market/environments`) and, for every
workflow:
  · every `environment: X` that is not recorded must have a comment line naming X
    together with "does not exist" (so the reader is told the truth);
  · a comment line that names X together with a protection word (required reviewer,
    self-review, prevent self, branch policy, protected) fails unless X is recorded
    with that protection.
Limits: reads comments line by line; it cannot tell whether the recorded file is
itself current — that is the owner's step when an Environment changes.

Usage: validate-environment-claims.py [--self-test]
"""
import json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
WF_DIR = ROOT / ".github/workflows"
REC = ROOT / "infra/github/environments.json"
PROTECT = re.compile(r"required reviewer|self-review|prevent(?:s|ed)? self|branch policy|\bprotected\b", re.I)


def problems(name: str, text: str, recorded: dict) -> list:
    out = []
    used = set(re.findall(r"^\s*environment:\s*['\"]?([A-Za-z0-9_.-]+)", text, re.M))
    comments = [l for l in text.splitlines() if l.lstrip().startswith("#")]
    for env in sorted(used):
        mentions = [c for c in comments if env in c]
        if env not in recorded:
            if not any("does not exist" in c for c in mentions):
                out.append(f"{name}: Environment `{env}` is not recorded as existing; a comment naming it must say it does not exist")
        for c in mentions:
            if PROTECT.search(c) and not recorded.get(env, {}).get("protection"):
                out.append(f"{name}: comment claims protection for `{env}`, which is not recorded: {c.strip()}")
    # A comment may also carry the claim on the line after the name (wrapped text).
    for i, c in enumerate(comments[:-1]):
        for env in used:
            if env in c and env not in recorded and PROTECT.search(comments[i + 1]) and "does not exist" not in c + comments[i + 1]:
                out.append(f"{name}: wrapped comment claims protection for `{env}`: {comments[i + 1].strip()}")
    return sorted(set(out))


def main() -> int:
    recorded = json.loads(REC.read_text())["environments"]
    files = sorted(WF_DIR.glob("*.y*ml"))
    if "--self-test" in sys.argv:
        good = "# Environment `prod-x` does not exist (O-9); no protection.\njobs:\n  a:\n    environment: prod-x\n"
        cases = {
            "claim required reviewer": "# Environment `prod-x`: required reviewer.\njobs:\n  a:\n    environment: prod-x\n",
            "claim wrapped": "# Environment `prod-x`:\n#   self-review prevented, main only.\njobs:\n  a:\n    environment: prod-x\n",
            "silent missing env": "jobs:\n  a:\n    environment: prod-x\n",
            "quoted name": "# `prod-x` is protected\njobs:\n  a:\n    environment: 'prod-x'\n",
        }
        bad = [n for n, t in cases.items() if not problems("t", t, {})]
        ok_recorded = problems("t", cases["claim required reviewer"], {"prod-x": {"protection": ["required_reviewers"]}})
        if bad or problems("t", good, {}) or ok_recorded:
            print("SELF-TEST FAIL:", bad, problems("t", good, {}), ok_recorded); return 1
        print(f"SELF-TEST OK · {len(cases)} false claims rejected · 1 honest comment and 1 recorded claim accepted"); return 0
    found = []
    for f in files:
        found += problems(f.name, f.read_text(), recorded)
    for x in found:
        print("::error::environment claim:", x)
    if not found:
        print(f"OK · {len(files)} workflows · recorded environments: {sorted(recorded) or 'none'}")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
