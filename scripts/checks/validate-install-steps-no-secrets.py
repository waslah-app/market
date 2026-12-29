#!/usr/bin/env python3
"""CLM-0888 · SC-INST-01: no install step runs with a secret in its environment.

Why: a job-level `env:` that maps a secret (e.g. `SUPABASE_DB_URL: ${{ secrets.SUPABASE_DB_URL }}`) is inherited by
EVERY step of the job. Package installs run third-party code (npm/pnpm lifecycle scripts, `npm install -g`,
corepack, pip build hooks, apt maintainer scripts, and the JavaScript of `actions/setup-*`). Before CLM-0888 the
production database URL and the backup passphrase were in the environment of `pnpm install --frozen-lockfile` in
db-backup.yml (scheduled every 3 h), and similar secrets in five other workflows. CLM-0883 had already emptied them
for the apt step only.

Rule (every job of every .github/workflows/*.yml|*.yaml):
  secret-bearing names = keys of workflow `env:` + job `env:` whose value references `secrets.`
  an install step      = `uses: actions/setup-node|setup-python|setup-go|setup-java|...` or a `run:` that calls
                         npm/pnpm/yarn/bun install|ci|add, npm i, `npm install -g`, corepack, npx, pip install,
                         apt-get/apt install, gem install, cargo install, go install
  For each install step, every secret-bearing name must be overridden in the STEP `env:` with a value that does
  not reference `secrets.` (convention: ""), and the step must not add a `secrets.` reference of its own.

Limits (documented, not covered): `secrets.*` interpolated directly into `run:` text or `with:` of a non-install
step is out of scope here (scan-secrets.sh / validate-no-secret-argv.sh); a reusable workflow called with
`secrets: inherit` is checked in its own file only; an install hidden behind a script (`bash x.sh` that runs npm)
is not detected — keep installs inline.

Usage: python3 scripts/checks/validate-install-steps-no-secrets.py [ROOT] | --self-test
Exit: 0 = clean, 1 = violation, 2 = usage/parse error.
"""
import glob
import os
import re
import subprocess
import sys
import tempfile

try:
    import yaml
except ImportError:  # pragma: no cover
    print("::error::PyYAML is required (python3 -m pip install pyyaml)")
    sys.exit(2)

SECRET = re.compile(r"\bsecrets\s*\.")
SETUP_ACTION = re.compile(r"^actions/setup-(node|python|go|java|dotnet|ruby)@|^pnpm/action-setup@|^oven-sh/setup-bun@")
INSTALL_RUN = re.compile(
    r"\b(npm|pnpm|yarn|bun)\s+(install|ci|add|i)\b"
    r"|\bcorepack\b|\bnpx\b|\bpnpm\s+dlx\b"
    r"|\bpip3?\s+install\b|\bpython3?\s+-m\s+pip\s+install\b|\buv\s+(pip\s+install|sync)\b"
    r"|\bapt(-get)?\s+(-\S+\s+)*install\b|\bgem\s+install\b|\bcargo\s+install\b|\bgo\s+install\b"
)


def _secret_names(env):
    return {k for k, v in (env or {}).items() if SECRET.search(str(v))}


def is_install(step):
    uses = str(step.get("uses") or "")
    if SETUP_ACTION.search(uses):
        return True
    return bool(INSTALL_RUN.search(str(step.get("run") or "")))


def check_doc(doc, path):
    errs = []
    if not isinstance(doc, dict):
        return errs
    wf_secret = _secret_names(doc.get("env"))
    for jn, job in (doc.get("jobs") or {}).items():
        if not isinstance(job, dict):
            continue
        inherited = wf_secret | _secret_names(job.get("env"))
        for i, step in enumerate(job.get("steps") or []):
            if not isinstance(step, dict) or not is_install(step):
                continue
            label = step.get("name") or step.get("uses") or f"step {i}"
            senv = step.get("env") or {}
            for k in sorted(inherited):
                if k not in senv or SECRET.search(str(senv[k])):
                    errs.append(f"{path}: job `{jn}` install step `{label}` inherits secret env `{k}` "
                                f"(override it in the step: `{k}: \"\"`)")
            for k in sorted(_secret_names(senv)):
                errs.append(f"{path}: job `{jn}` install step `{label}` sets secret env `{k}` itself")
    return errs


def scan(root):
    errs = []
    files = sorted(glob.glob(os.path.join(root, ".github/workflows/*.yml")) +
                   glob.glob(os.path.join(root, ".github/workflows/*.yaml")))
    for f in files:
        try:
            doc = yaml.safe_load(open(f, encoding="utf-8"))
        except yaml.YAMLError as e:
            print(f"::error::{f}: YAML parse error: {e}")
            return 2, files
        errs += check_doc(doc, os.path.relpath(f, root))
    for e in errs:
        print(f"::error::{e}")
    return (1 if errs else 0), files


H = "on: workflow_dispatch\njobs:\n  j:\n    runs-on: ubuntu-24.04\n"
CASES = [
    ("job secret inherited by pnpm install", 1, H + "    env:\n      DB: ${{ secrets.DB }}\n    steps:\n      - run: pnpm install --frozen-lockfile\n"),
    ("job secret inherited by setup-node", 1, H + "    env:\n      DB: ${{ secrets.DB }}\n    steps:\n      - uses: actions/setup-node@0000000000000000000000000000000000000000\n"),
    ("workflow-level secret inherited by npm ci", 1, "on: push\nenv:\n  T: ${{ secrets.T }}\njobs:\n  j:\n    runs-on: x\n    steps:\n      - run: npm ci\n"),
    ("npm install -g corepack inherits", 1, H + "    env:\n      P: ${{ secrets.P }}\n    steps:\n      - run: npm install -g corepack@0.37.0\n"),
    ("corepack alone inherits", 1, H + "    env:\n      P: ${{ secrets.P }}\n    steps:\n      - run: corepack enable\n"),
    ("apt-get -y install inherits", 1, H + "    env:\n      P: ${{ secrets.P }}\n    steps:\n      - run: sudo apt-get -y -qq install jq\n"),
    ("python -m pip install inherits", 1, H + "    env:\n      P: ${{ secrets.P }}\n    steps:\n      - run: python3 -m pip install pyyaml\n"),
    ("npx inherits", 1, H + "    env:\n      P: ${{ secrets.P }}\n    steps:\n      - run: npx some-tool\n"),
    ("one of two secrets overridden", 1, H + "    env:\n      A: ${{ secrets.A }}\n      B: ${{ secrets.B }}\n    steps:\n      - run: pnpm install\n        env:\n          A: \"\"\n"),
    ("override re-injects the secret", 1, H + "    env:\n      A: ${{ secrets.A }}\n    steps:\n      - run: pnpm install\n        env:\n          A: ${{ secrets.A }}\n"),
    ("install step adds its own secret", 1, H + "    steps:\n      - run: pnpm install\n        env:\n          NPM_TOKEN: ${{ secrets.NPM_TOKEN }}\n"),
    ("all secrets overridden (control)", 0, H + "    env:\n      A: ${{ secrets.A }}\n      B: ${{ secrets.B }}\n    steps:\n      - run: pnpm install\n        env:\n          A: \"\"\n          B: \"\"\n"),
    ("secret used by a non-install step (control)", 0, H + "    env:\n      A: ${{ secrets.A }}\n    steps:\n      - run: bash scripts/ops/backup.sh\n"),
    ("no secrets, install (control)", 0, H + "    env:\n      NODE_VERSION: '26'\n    steps:\n      - run: pnpm install\n"),
    ("pnpm run test is not an install (control)", 0, H + "    env:\n      A: ${{ secrets.A }}\n    steps:\n      - run: pnpm run test\n"),
    ("checkout is not an install (control)", 0, H + "    env:\n      A: ${{ secrets.A }}\n    steps:\n      - uses: actions/checkout@0000000000000000000000000000000000000000\n"),
]


def self_test():
    ok = bad = 0
    for name, want, text in CASES:
        got = 1 if check_doc(yaml.safe_load(text), "t.yml") else 0
        if got == want:
            ok += 1
        else:
            bad += 1
            print(f"FAIL: {name}: expected {want}, got {got}")
    # end-to-end on a temporary tree (exit codes, not just check_doc)
    with tempfile.TemporaryDirectory() as d:
        os.makedirs(os.path.join(d, ".github/workflows"))
        open(os.path.join(d, ".github/workflows/a.yml"), "w").write(CASES[0][2])
        rc = subprocess.run([sys.executable, __file__, d], capture_output=True).returncode
        if rc == 1:
            ok += 1
        else:
            bad += 1
            print(f"FAIL: end-to-end violation exit code {rc} != 1")
    print(f"self-test: {ok} PASS / {bad} FAIL")
    return 1 if bad else 0


def main(argv):
    if argv[1:2] == ["--self-test"]:
        return self_test()
    if len(argv) > 2:
        print(__doc__)
        return 2
    root = argv[1] if len(argv) == 2 else subprocess.run(
        ["git", "-C", os.path.dirname(os.path.abspath(__file__)), "rev-parse", "--show-toplevel"],
        capture_output=True, text=True).stdout.strip()
    rc, files = scan(root)
    if rc == 0:
        print(f"install-steps-no-secrets: {len(files)} workflow files, 0 install steps with a secret in their environment")
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))
