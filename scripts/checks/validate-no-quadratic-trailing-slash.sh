#!/usr/bin/env bash
# validate-no-quadratic-trailing-slash.sh — CLM-0922 · M1-08 · CodeQL js/polynomial-redos
# The trailing-slash regex ("one or more slashes at the end", with or without flags) is quadratic
# on slashes followed by a character: the engine retries from every slash (80k ≈ 5 s). Every
# production TypeScript/JavaScript file must use stripTrailingSlashes (@wasla/service-auth, or the
# local copy in packages that do not depend on it). Comment lines and test files are not scanned.
# Self-test: each mutation of a temporary copy must be caught, and each control must pass.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

check() {  # $1 = tree root ; $2 = file list (NUL separated) ; exit 1 on any finding
  python3 - "$1" "$2" <<'PY'
import re, sys
from pathlib import Path
R = Path(sys.argv[1]); files = [f for f in Path(sys.argv[2]).read_text().split("\0") if f]
SL = "\\" + "/"
PAT = re.compile(r"/" + re.escape(SL) + r"[+*]\$/[a-z]*")
TEST = re.compile(r"(^|/)(__tests__|tests?|e2e)/|\.(test|spec)\.[cm]?[jt]sx?$")
CODE = re.compile(r"\.(?:[cm]?[jt]s|tsx|jsx)$")
found = 0
for f in files:
    if not CODE.search(f) or TEST.search(f) or "/node_modules/" in f or "/dist/" in f:
        continue
    for n, line in enumerate((R / f).read_text(errors="replace").splitlines(), 1):
        s = line.lstrip()
        if s.startswith(("//", "*", "/*")):
            continue
        if PAT.search(line):
            print(f"  ✗ {f}:{n}: quadratic trailing-slash regex — use stripTrailingSlashes")
            found += 1
sys.exit(1 if found else 0)
PY
}

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
caught=0; expected=0
SL='\/'
mutate() {  # $1 label ; $2 path ; $3 content — must be caught
  expected=$((expected+1))
  rm -rf "$T/m"; mkdir -p "$T/m/$(dirname "$2")"; printf '%s\n' "$3" > "$T/m/$2"; printf '%s\0' "$2" > "$T/m.list"
  if check "$T/m" "$T/m.list" >/dev/null 2>&1; then echo "  ✗ self-test: mutation not caught — $1"; else caught=$((caught+1)); fi
}
control() {  # $1 label ; $2 path ; $3 content — must pass
  rm -rf "$T/c"; mkdir -p "$T/c/$(dirname "$2")"; printf '%s\n' "$3" > "$T/c/$2"; printf '%s\0' "$2" > "$T/c.list"
  check "$T/c" "$T/c.list" >/dev/null 2>&1 || { echo "  ✗ self-test: false positive — $1"; exit 1; }
}
mutate  "baseUrl in a service"        services/x/src/infrastructure/http-x.ts "this.baseUrl = options.baseUrl.replace(/${SL}+\$/, \"\");"
mutate  "unicode flag"                services/x/src/http/y.ts               "const u = v.replace(/${SL}+\$/u, \"\");"
mutate  "star quantifier"             packages/x/src/a.ts                    "return s.replace(/${SL}*\$/, '');"
mutate  "javascript module"           scripts/ops/a.mjs                      "const b = base.replace(/${SL}+\$/g, '')"
mutate  "tsx component"               apps/x/src/a.tsx                       "const p = path.replace(/${SL}+\$/, \"\");"
control "the linear helper"           services/x/src/a.ts                    "this.baseUrl = stripTrailingSlashes(options.baseUrl);"
control "regex named in a comment"    packages/x/src/b.ts                    " * كان \`replace(/${SL}+\$/, \"\")\` تربيعيًّا"
control "line comment"                packages/x/src/c.ts                    "// was replace(/${SL}+\$/, \"\")"
control "test file"                   packages/x/src/__tests__/a.test.ts     "expect(f(v)).toBe(v.replace(/${SL}+\$/, \"\"));"
control "leading-slash regex"         packages/x/src/d.ts                    "const p = v.replace(/^${SL}+/, \"\");"
if (( caught != expected )); then echo "  ✗ self-test: $caught/$expected mutations caught"; exit 1; fi
echo "  ✓ self-test: $caught/$expected mutations caught, 5 controls pass"

cd "$ROOT"
git ls-files -z > "$T/all.list"
if check "$ROOT" "$T/all.list"; then
  echo "  ✓ no quadratic trailing-slash regex in production code (CLM-0922)"
else
  exit 1
fi
