#!/usr/bin/env bash
# validate-no-secret-argv.sh — a credential must never be an argument of `env`.
#
# `env NAME=value cmd` puts `NAME=value` in the argv of the `env` process, which any
# local user can read from /proc/<pid>/cmdline or `ps` until it execs. A plain shell
# prefix assignment (`NAME=value cmd`) or `export` puts it only in the environment.
# Found in scripts/ci/core-e2e/up.sh (`start core-api env -C … DATABASE_URL=…`).
#
# Usage: validate-no-secret-argv.sh [file…]   (default: every tracked scripts/**/*.sh except
#        the governance test fixtures scripts/checks/test-*.sh and lib/gov-cases-*.sh, which
#        hold deliberate offenders as quoted strings)
# Exit 0 clean · 1 offender found (file:line printed, the value never is).
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
if (( $# )); then files=("$@"); else mapfile -t files < <(git ls-files 'scripts/**.sh' 'scripts/*.sh' \
  | grep -vE '^scripts/checks/(test-[^/]*|lib/gov-cases-[^/]*)\.sh$'); fi
python3 - "${files[@]}" <<'PY'
import re, sys
SECRET = re.compile(r'^[A-Z0-9_]*(DATABASE_URL|_DB_URL|DB_URL|TOKEN|SECRET|PASSWORD|PASSPHRASE|PRIVATE_KEY|API_KEY)$')
bad = 0
for path in sys.argv[1:]:
    try:
        lines = open(path, encoding="utf-8").read().split("\n")
    except OSError:
        continue
    i = 0
    while i < len(lines):
        start = i
        logical = lines[i]
        while logical.endswith("\\") and i + 1 < len(lines):
            i += 1
            logical = logical[:-1] + " " + lines[i]
        i += 1
        code = logical.split(" #", 1)[0]
        if code.lstrip().startswith("#"):
            continue
        # every `env` used as a command word: after start of line, ; | & ( or `start <name>`
        for m in re.finditer(r'(?:^|[;&|(]|\bstart\s+\S+|\bexec|\bsudo)\s*env((?:\s+(?:-\S+(?:\s+(?!-)[^\s=]+)?|[A-Za-z_][A-Za-z0-9_]*=\S*))*)', code):
            for name, value in re.findall(r'\b([A-Za-z_][A-Za-z0-9_]*)=(\S*)', m.group(1)):
                # an empty value (`GH_TOKEN=` to unset a token) carries nothing
                if SECRET.match(name) and value not in ("", "''", '""'):
                    print(f"{path}:{start + 1}: credential {name} passed as an argument of env (visible in /proc/<pid>/cmdline); export it or use a prefix assignment")
                    bad += 1
sys.exit(1 if bad else 0)
PY
