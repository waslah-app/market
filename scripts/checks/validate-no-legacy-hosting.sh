#!/usr/bin/env bash
# validate-no-legacy-hosting.sh — P1-DEPLOY-B · CLM-0910 · owner decision D-OWN-DEPLOY · ADR-082
# The former hosting platform must not return to any ACTIVE path. Every tracked file is scanned
# for the platform's indicators (its hosts, API, Terraform provider, credentials, region names,
# blueprint file, legacy directory, tools and guards, and the capitalised platform name).
# Only the guard itself (scripts/checks/lib/legacy-hosting-allowlist.txt) is exempt: the historical
# records were removed or neutralised by owner decision (CLM-0917). The lowercase verb "render" (UI rendering, template rendering such as
# scripts/checks/lib/config_render.py or WASLA_OBS_RENDER_ONLY) is NOT an indicator.
# Self-test: each mutation of a temporary copy must be caught (negative tests).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

check() {  # $1 = tree root ; $2 = file list (NUL separated) ; exit 1 on the first finding
  python3 - "$1" "$2" <<'PY'
import fnmatch, re, sys
from pathlib import Path
R = Path(sys.argv[1]); files = [f for f in Path(sys.argv[2]).read_text().split("\0") if f]
allow = [l.strip() for l in (R / "scripts/checks/lib/legacy-hosting-allowlist.txt").read_text().splitlines()
         if l.strip() and not l.lstrip().startswith("#")]
P = "re" + "nder"
# R12-177-02: ASCII-only boundaries. Python's \b treats Arabic letters and the tatweel as word
# characters, so "لـ<P>", "و<P>" and "ب<P>" had no boundary and passed; B/E fix that.
B = r"(?<![A-Za-z0-9])"; E = r"(?![A-Za-z0-9])"
IND = re.compile("|".join([
    r"on" + P + r"\.com", B + P + r"\.com" + E, P + r"-oss", r"(?<![A-Za-z0-9_])" + P.upper() + r"_[A-Z][A-Z_]*",
    P + r"-(?:oregon|singapore)", B + P + r"\.ya?ml" + E, r"infra/" + P + E, P + r"_target" + E,
    P + r"-env-fingerprint", r"validate-" + P + r"-", B + r"tea-[a-z0-9]{16,}" + E, B + P.capitalize() + E,
    # R12-177-02: the platform host prefix even when truncated ("https://on<P>…" without the domain).
    B + r"on" + P + r"(?![a-z])",
    # R12-175: a literal legacy API key value, whatever variable holds it (the removed config guard's rule).
    B + r"rnd_[A-Za-z0-9]{30,}" + E,
    # R12-177-01: the former platform's tool, workflow, guard and branch names (render-sync, render-deploy,
    # dr-render-cutover, risk-0060-render-tls, x-render-routing …) and its inventory fields (render_name,
    # TF_VAR_render_plan, render_web_service …), any case. Not indicators: k8s-render.sh, config_render,
    # render-config-artifacts, "render-only" / "render-time" (the verb), WASLA_OBS_RENDER_ONLY.
    r"(?i:(?<![a-z0-9])" + P + r"-(?!config-artifacts\b|only\b|time\b)[a-z0-9])",
    r"(?i:(?<![a-z0-9])" + P + r"_(?:name|plan|web_service|static_site|service_urls|owner_id|inventory)\b)",
]))
# R12-175: the tracked PATH is checked too, so a blueprint with neutral content is still caught.
PATH_IND = re.compile(r"(?:^|/)" + P + r"\.ya?ml$|(?:^|/)infra/" + P + r"(?:/|$)|(?:^|/)validate-" + P + r"-|(?:^|/)" + P + r"_target\b")
bad = []
for f in files:
    if any(fnmatch.fnmatchcase(f, g) for g in allow): continue
    if PATH_IND.search(f):
        bad.append(f"{f}:path"); continue
    p = R / f
    if not p.is_file(): continue
    try: s = p.read_text(encoding="utf-8")
    except Exception: continue
    m = IND.search(s)
    if m: bad.append(f"{f}:{s.count(chr(10), 0, m.start()) + 1}")
if bad:
    print(f"✗ legacy hosting: {len(bad)} active file(s) name the former hosting platform — first: {bad[0]}")
    sys.exit(1)
print(f"  ✓ legacy hosting: {len(files)} tracked files scanned; no indicator outside {len(allow)} historical allowlist globs")
PY
}

LIST="$(mktemp)"; T="$(mktemp -d)"; trap 'rm -rf "$LIST" "$T"' EXIT
(cd "$ROOT" && git ls-files -z) > "$LIST"
check "$ROOT" "$LIST" || exit 1

# ── self-test: every mutation must be caught ────────────────────────────────
P="re""nder"; CAP="Re""nder"; UP="RE""NDER"
n=0; caught=0
mutate() {  # $1 description ; $2 relative path ; $3 content appended
  n=$((n+1)); rm -rf "$T/m"; mkdir -p "$T/m/scripts/checks/lib" "$T/m/$(dirname "$2")"
  cp "$ROOT/scripts/checks/lib/legacy-hosting-allowlist.txt" "$T/m/scripts/checks/lib/"
  printf '%s\n' "$3" > "$T/m/$2"
  printf '%s\0' "$2" > "$T/m.list"
  if check "$T/m" "$T/m.list" >/dev/null 2>&1; then echo "  ✗ self-test: mutation not caught — $1"; else caught=$((caught+1)); fi
}
mutate "platform host in a service"       services/x/src/a.ts            "const u = 'https://wasla-x.on${P}.com';"
mutate "platform API in a script"         scripts/ops/a.py               "API = 'https://api.${P}.com/v1'"
mutate "terraform provider"               infra/terraform/versions.tf    "source = \"${P}-oss/${P}\""
mutate "platform credential name"         scripts/ops/b.sh               "curl -H \"Authorization: Bearer \$${UP}_API_KEY\""
mutate "platform region file"             infra/observability/x.targets  "environment ${P}-singapore"
mutate "blueprint file"                   infra/a.md                     "see services/observability/${P}.yaml"
mutate "legacy directory"                 scripts/c.py                   "open('infra/${P}/deploy-target.json')"
mutate "capitalised platform name"        docs/08-infrastructure/X.md    "Deploy on ${CAP} free plan."
mutate "workspace id"                     infra/a.json                   "{\"owner\": \"tea-abcdefghijklmnop12\"}"
mutate "live doc not on the allowlist"    docs/14-runbooks/NEW.md        "${CAP} dashboard"
mutate "blueprint path, neutral content"  ${P}.yaml                      "services: []"
mutate "blueprint path in a subdirectory" services/observability/${P}.yml "services: []"
mutate "legacy directory path"            infra/${P}/x.json              "{}"
mutate "name after an Arabic prefix (لـ)"  docs/14-runbooks/AR1.md        "لا اتصالَ بـ${CAP} ولا نشر."
mutate "name after Arabic و"              docs/14-runbooks/AR2.md        "و${CAP} مجمَّدٌ"
mutate "name in a code comment, Arabic"   packages/x/src/a.ts            "// كلُّ تشغيلٍ لـ${CAP}"
mutate "truncated host prefix"            docs/12-testing/x.log          "register to https://on${P}…: refused"
mutate "blueprint name after Arabic و"     docs/x.md                      "تُستبدَلُ و${P}.yaml"
mutate "legacy API key value"             scripts/ops/c.sh               "KEY=rnd_$(printf 'A%.0s' $(seq 1 32))"
mutate "active testing procedure"         docs/12-testing/NEW_PROCEDURE.md "Deploy on ${CAP}."
# CLM-0917: historical records are no longer exempt (owner decision: removed too)
mutate "dated historical record"          docs/12-testing/2026-01-01-old.md "${CAP} deploy PASS"
mutate "CI evidence record"               docs/12-testing/ci-evidence/2026-01-01T000000Z-x/README.md "https://x.on${P}.com"
mutate "task log entry"                   docs/16-progress/TASK_LOG.md "deployed on ${CAP}"
mutate "old ADR"                          docs/15-decisions/ADR-001-x.md "${CAP} free plan"
# R12-177-01: tool / workflow / inventory names of the former platform
mutate "sync tool name"                   docs/16-progress/TASK_LOG.md "ran ${P}-sync apply"
mutate "deploy workflow name"             docs/12-testing/2026-01-01-x.md ".github/workflows/${P}-deploy.yml"
mutate "DR cutover workflow"              docs/15-decisions/ADR-001-x.md "dr-${P}-cutover dry run"
mutate "TLS risk workflow"                docs/07-security/RISK_REGISTER.md "risk-0060-${P}-tls.yml"
mutate "routing header"                   docs/12-testing/ci-evidence/x/README.md "x-${P}-routing: abc"
mutate "branch name"                      ROADMAP.md                     "ops/clm-0787-remove-${P}-operational-paths"
mutate "plan variable, any case"          docs/12-testing/2026-01-02-x.md "TF_VAR_${P}_plan=free"
mutate "inventory field"                  docs/12-testing/ci-evidence/y/pool.json "{\\\"${P}_name\\\": \\\"x\\\"}"
mutate "upper-case tool name"             docs/16-progress/TASK_LOG.md "$(printf '%s' "${UP}")-SYNC"
# negative controls: the verb and template rendering are NOT indicators
ok_control() {
  rm -rf "$T/c"; mkdir -p "$T/c/scripts/checks/lib" "$T/c/$(dirname "$1")"
  cp "$ROOT/scripts/checks/lib/legacy-hosting-allowlist.txt" "$T/c/scripts/checks/lib/"
  printf '%s\n' "$2" > "$T/c/$1"; printf '%s\0' "$1" > "$T/c.list"
  check "$T/c" "$T/c.list" >/dev/null 2>&1 || { echo "  ✗ self-test: false positive — $1"; exit 1; }
}
ok_control apps/a.tsx          "root.${P}(<App/>); // ${P} the page"
ok_control scripts/checks/x.py "from config_${P} import ${P}_env_example; WASLA_OBS_${UP}_ONLY=1"
ok_control docs/12-testing/2026-01-01-old.md "LegacyHost deploy PASS at legacy-host.invalid (neutral placeholder, CLM-0917)"
ok_control scripts/config/${P}-config-artifacts.py "# template ${P}ing, not the platform"
ok_control docs/14-runbooks/DEPLOY_KUBERNETES.md "bash scripts/deploy/k8s-${P}.sh overlays/cloud/app; python3 scripts/config/${P}-config-artifacts.py"
ok_control apps/b.tsx          "// read the live store, not the ${P}-time snapshot; ${P}-only mode; ${P}_env_example()"
ok_control apps/c.tsx          "const onRe""nder = () => null; // ${CAP}ing the list, ${CAP}er, on${P}ed"
ok_control docs/x-ar.md        "إعادةُ الـ${P} للواجهة (verb) و${CAP}ing في React"
[ "$caught" -eq "$n" ] || exit 1
echo "  ✓ self-test: $caught/$n mutations caught · 8 negative controls pass"
