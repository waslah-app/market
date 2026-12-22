#!/usr/bin/env python3
"""CLM-0837 — no backtick command substitution in any shell the repo runs.

Why: in CLM-0836 two test names in test-governance.sh held `import type { … }`
inside double quotes, so bash ran them as commands (`import` is a real
ImageMagick binary on some hosts). A line scanner over all scripts gave 72
mostly false hits (embedded Python, heredocs). This check uses a real shell
parser (shfmt --to-json) instead, so quoting, escapes, heredocs and comments are
read exactly as bash reads them.

Policy: zero `…` command substitutions, anywhere (double quotes, unquoted
heredocs, bare). Use $(…) where a substitution is intended. On main at the time
of writing there are none, so the rule costs nothing and has no allowlist.

Scope (every unit the repo hands to bash):
  * every tracked *.sh file;
  * every tracked file whose shebang names bash or sh;
  * every `run:` step in .github/workflows/*.yml whose shell is bash/sh, with
    GitHub `${{ … }}` expressions replaced by a placeholder (Actions expands
    them as text before the shell sees the script; an expression that itself
    contains a backtick is reported).

Fail-closed: a unit shfmt cannot parse is a failure, not a skip.

Usage: validate-no-backtick-substitution.py <shfmt> <repo-root>
"""
import json
import os
import re
import subprocess
import sys

import yaml

GHA = re.compile(r"\$\{\{.*?\}\}", re.S)
SHEBANG = re.compile(rb"^#!.*\b(ba)?sh\b")


def units(root):
    out = subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True, check=True).stdout
    problems = []
    found = []
    for rel in out.decode().split("\0"):
        if not rel:
            continue
        path = os.path.join(root, rel)
        if not os.path.isfile(path) or os.path.islink(path):
            continue
        if rel.endswith(".sh"):
            found.append((rel, open(path, "rb").read()))
        elif rel.startswith(".github/workflows/") and rel.endswith((".yml", ".yaml")):
            doc = yaml.safe_load(open(path, encoding="utf-8")) or {}
            for job, spec in (doc.get("jobs") or {}).items():
                default = ((spec.get("defaults") or {}).get("run") or {}).get("shell", "bash")
                for i, step in enumerate(spec.get("steps") or []):
                    if "run" not in step:
                        continue
                    shell = (step.get("shell") or default or "bash").split()[0]
                    if shell not in ("bash", "sh"):
                        continue
                    script = step["run"]
                    for expr in GHA.findall(script):
                        if "`" in expr:
                            problems.append(f"{rel}#{job}.step{i}: backtick inside {expr!r}")
                    found.append((f"{rel}#{job}.step{i}", GHA.sub("GHAEXPR", script).encode()))
        else:
            with open(path, "rb") as fh:
                first = fh.readline(200)
            if SHEBANG.match(first):
                found.append((rel, open(path, "rb").read()))
    return found, problems


def backticks(node, src, where, ctx="bare"):
    """Yield (line, context, text) for every backtick CmdSubst in a shfmt AST."""
    if isinstance(node, dict):
        kind = node.get("Type")
        if kind == "CmdSubst" and node.get("Backquotes"):
            s, e = node["Pos"]["Offset"], node["End"]["Offset"]
            yield node["Pos"]["Line"], ctx, src[s:e].decode("utf-8", "replace")
        inner = "dq" if kind == "DblQuoted" else ("bare" if kind == "CmdSubst" else ctx)
        for key, val in node.items():
            if key in ("Pos", "End"):
                continue
            yield from backticks(val, src, where, "heredoc" if key == "Hdoc" else inner)
    elif isinstance(node, list):
        for val in node:
            yield from backticks(val, src, where, ctx)


def scan(shfmt, items):
    bad = []
    for where, src in items:
        r = subprocess.run([shfmt, "--to-json", "-ln", "bash"], input=src, capture_output=True)
        if r.returncode:
            bad.append(f"{where}: shfmt cannot parse (fail-closed): {r.stderr.decode().strip()[:200]}")
            continue
        for line, ctx, text in backticks(json.loads(r.stdout), src, where):
            bad.append(f"{where}:{line}: backtick substitution in {ctx}: {text[:120]!r} — use $(…) or escape \\`")
    return bad


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    shfmt, root = argv[1], argv[2]
    items, problems = units(root)
    problems += scan(shfmt, items)
    kinds = {"workflow-run": 0, "sh": 0, "shebang": 0}
    for where, _ in items:
        kinds["workflow-run" if "#" in where else ("sh" if where.endswith(".sh") else "shebang")] += 1
    print(f"units={len(items)} {kinds}")
    for p in problems:
        print("FAIL", p)
    if problems:
        print(f"✗ {len(problems)} problem(s)")
        return 1
    print("✓ no backtick command substitution")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
