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


NAME = r"['\"]?([A-Za-z0-9_.-]+)['\"]?"
SCALAR = re.compile(r"^([ \t]*)environment:[ \t]*" + NAME + r"[ \t]*(?:#.*)?$")
FLOW = re.compile(r"^([ \t]*)environment:[ \t]*\{(.*)\}[ \t]*(?:#.*)?$")
BARE = re.compile(r"^([ \t]*)environment:[ \t]*(?:#.*)?$")
KEY = re.compile(r"^([ \t]*)environment:")


def environments_used(text: str):
    r"""Names from the three forms GitHub accepts; anything else fails closed.

    `environment: X` · `environment:` + `name: X` on a deeper line · `environment: {name: X}`.
    `[ \t]*` (not `\s*`) so a match never crosses a newline (ENV-CLAIM-01).
    A `${{ }}` expression cannot be checked statically, so it is rejected.
    """
    names, errs = set(), []
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if line.lstrip().startswith("#") or not KEY.match(line):
            continue
        ind = len(KEY.match(line).group(1))
        block = [line]
        if BARE.match(line):
            for nxt in lines[i + 1:]:
                if nxt.strip() == "" or nxt.lstrip().startswith("#"):
                    continue
                if len(nxt) - len(nxt.lstrip(" \t")) <= ind:
                    break
                block.append(nxt)
        if "${{" in "\n".join(block):
            errs.append(f"line {i + 1}: `environment:` uses a `${{{{ }}}}` expression; its name cannot be checked (fail-closed)")
            continue
        m = SCALAR.match(line)
        if m:
            names.add(m.group(2)); continue
        m = FLOW.match(line)
        if m:
            n = re.search(r"(?:^|,)[ \t]*name[ \t]*:[ \t]*" + NAME + r"[ \t]*(?:,|$)", m.group(2))
            if n:
                names.add(n.group(1)); continue
        if BARE.match(line):
            n = [re.match(r"^[ \t]*name[ \t]*:[ \t]*" + NAME + r"[ \t]*(?:#.*)?$", b) for b in block[1:]]
            n = [x for x in n if x]
            if len(n) == 1:
                names.add(n[0].group(1)); continue
        errs.append(f"line {i + 1}: `environment:` form not understood; name not extracted (fail-closed): {line.strip()}")
    return names, errs


def problems(name: str, text: str, recorded: dict) -> list:
    out = []
    used, errs = environments_used(text)
    out += [f"{name}: {e}" for e in errs]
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
            "block name: silent missing env": "jobs:\n  a:\n    environment:\n      name: prod-x\n      url: https://x\n",
            "flow mapping: silent missing env": "jobs:\n  a:\n    environment: {name: prod-x, url: 'https://x'}\n",
            "expression name": "# Environment `prod-x` does not exist.\njobs:\n  a:\n    environment: ${{ inputs.env }}\n",
            "unparseable form": "# Environment `prod-x` does not exist.\njobs:\n  a:\n    environment: [prod-x]\n",
        }
        accept = {
            "block name, honest": "# Environment `prod-x` does not exist (O-9).\njobs:\n  a:\n    environment:\n      name: prod-x\n",
            "flow mapping, honest": "# Environment `prod-x` does not exist (O-9).\njobs:\n  a:\n    environment: {name: prod-x}\n",
        }
        # each rejection must be for the right reason, not just any message
        why = {"block name: silent missing env": "`prod-x` is not recorded", "flow mapping: silent missing env": "`prod-x` is not recorded",
               "expression name": "expression", "unparseable form": "not understood"}
        bad = [n for n, t in cases.items() if not any(why.get(n, "prod-x") in p for p in problems("t", t, {}))]
        ok_recorded = problems("t", cases["claim required reviewer"], {"prod-x": {"protection": ["required_reviewers"]}})
        bad_acc = {n: problems("t", t, {}) for n, t in accept.items() if problems("t", t, {})}
        names_ok = environments_used(accept["block name, honest"])[0] == {"prod-x"} and environments_used(accept["flow mapping, honest"])[0] == {"prod-x"}
        if bad or problems("t", good, {}) or ok_recorded or bad_acc or not names_ok:
            print("SELF-TEST FAIL:", bad, problems("t", good, {}), ok_recorded, bad_acc, names_ok); return 1
        print(f"SELF-TEST OK · {len(cases)} false or unverifiable claims rejected · {1 + len(accept)} honest comments and 1 recorded claim accepted"); return 0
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
