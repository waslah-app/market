#!/usr/bin/env bash
# validate-observability-targets.sh — monitoring targets are per environment, never hard-coded
# (CLM-0499 · ADR-068 · provider-neutral since CLM-0910).
#
# Fails when:
#   1. prometheus.yml (template) or services/observability/src/config.ts carries ANY hostname
#      (provider-neutral since CLM-0910: hosts live only in targets/<env>.targets);
#   2. a targets file does not render through the REAL entrypoint, or renders other hosts than it lists,
#      or service targets come from anything but file_sd targets/wasla-services.json (CLM-0911);
#   3. two environments list the same host (a new environment silently scraping the old stack);
#   4. more than one environment owns paging (duplicate Telegram alerts);
#   5. environments disagree on the service set, or Dockerfile.prometheus does not ship targets/;
#   6. the entrypoint starts without WASLA_OBS_ENVIRONMENT (must fail closed);
#   8. (OBS-L1) a file whose header says RETIRED lacks `status retired`, or a retired environment's
#      entrypoint or scripts/ops/health/check-health.py does not refuse to start, the probe run with
#      every socket blocked (138-L1; collector side: config.test.ts);
#   7. scripts/ops/health/check-health.py carries a hostname. (Until CLM-0786 this rule also
#      required a scheduled probe of the paging owner; that probe was retired by owner decision
#      on 2026-12-17, and the former hosting platform was removed by D-OWN-DEPLOY, CLM-0910.)
# Then mutates a copy of the tree for each rule and requires a failure (self-test).
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import os, re, shutil, subprocess, sys, tempfile, yaml

# Any absolute host (scheme://name.tld or a bare name.tld of a public/reserved TLD) — provider-neutral (CLM-0910).
HOST = re.compile(r"https?://[a-z0-9.-]+\.[a-z]{2,}|\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|net|org|io|dev|app|cloud|sa|invalid)\b")

# R12-175: a bare host[:port] of ANY suffix, as a whole YAML string value (no fixed TLD list).
BARE = re.compile(r"^[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z][a-z0-9-]*[a-z0-9](?::\d+)?$", re.I)
FILE_EXT = {"yml", "yaml", "json", "rules", "txt", "pem", "crt", "key"}
LOCAL = re.compile(r"^(?:localhost|127\.0\.0\.1|\[::1\]):(?:\d+|__PORT__)$")

def template_strings(tpl):
    """Every string value of the template, placeholders substituted with host-free stand-ins."""
    y = yaml.safe_load(tpl.replace("__ALERTING__", "  alertmanagers: []").replace("__SERVICE_TARGETS__", "")
                          .replace("__ENVIRONMENT__", "env").replace("__PORT__", "9090"))
    out = []
    def walk(v):
        if isinstance(v, dict): [walk(x) for x in v.values()]
        elif isinstance(v, list): [walk(x) for x in v]
        elif isinstance(v, str): out.append(v)
    walk(y); return out

def check(root):
    errs = []
    obs = os.path.join(root, "infra/observability")
    tpl = open(os.path.join(obs, "prometheus.yml")).read()
    if HOST.search(tpl): errs.append("prometheus.yml template contains a hostname")
    try:
        for v in template_strings(tpl):
            if "/" in v or LOCAL.match(v) or v.rsplit(".", 1)[-1].lower() in FILE_EXT: continue
            if BARE.match(v): errs.append(f"prometheus.yml template contains a bare host ({len(v)} chars)"); break
    except yaml.YAMLError: errs.append("prometheus.yml template is not valid YAML after placeholder substitution")
    if re.search(r"^\s*platform:", tpl, re.M): errs.append("prometheus.yml template carries a platform label (CLM-0910)")
    cfg = open(os.path.join(root, "services/observability/src/config.ts")).read()
    if HOST.search(cfg): errs.append("services/observability/src/config.ts contains a hostname")
    if not re.search(r"^COPY targets/ /etc/prometheus/targets/$", open(os.path.join(obs, "Dockerfile.prometheus")).read(), re.M):
        errs.append("Dockerfile.prometheus does not COPY targets/")
    tdir = os.path.join(obs, "targets"); files = sorted(f for f in os.listdir(tdir) if f.endswith(".targets"))
    if not files: return errs + ["no targets files"]
    owners, hosts, names = [], {}, {}
    for f in files:
        env = f[:-8]; lines = [l.split() for l in open(os.path.join(tdir, f)) if l.strip() and not l.lstrip().startswith("#")]
        am = [l[1] for l in lines if l[0] == "alertmanager"]
        svc = [(l[1], l[2]) for l in lines if l[0] == "service"]
        if am and am[0] != "none": owners.append(env)
        st = [l[1] for l in lines if l[0] == "status" and len(l) > 1]
        header = "".join(l for l in open(os.path.join(tdir, f)) if l.lstrip().startswith("#"))
        if re.search(r"\bRETIRED\b", header) and st != ["retired"]: errs.append(f"{env}: header says RETIRED but the file has no `status retired` line")
        if st == ["retired"]:
            r0 = subprocess.run(["sh", os.path.join(obs, "prometheus-entrypoint.sh")], capture_output=True, text=True,
                                env={"PATH": os.environ["PATH"], "WASLA_OBS_ENVIRONMENT": env, "WASLA_OBS_CONFIG_DIR": obs})
            if r0.returncode == 0 or "retired" not in r0.stderr: errs.append(f"{env}: retired environment's entrypoint does not refuse to start")
            # 138-L1: the health probe must refuse it too — run with every socket blocked, so a regression
            # fails here without reaching the network.
            hc_py = os.path.join(root, "scripts/ops/health/check-health.py")
            probe = ("import socket,sys,runpy,ssl,urllib.request\n"
                     "def _no(*a,**k): raise SystemExit('NETWORK-ATTEMPT')\n"
                     "socket.socket=_no; socket.create_connection=_no; socket.getaddrinfo=_no\n"
                     "sys.argv=['check-health.py','/dev/null']\n"
                     "runpy.run_path(%r, run_name='__main__')\n" % hc_py)
            r1 = subprocess.run([sys.executable, "-c", probe], capture_output=True, text=True,
                                env={"PATH": os.environ["PATH"], "WASLA_OBS_ENVIRONMENT": env})
            if r1.returncode == 0 or "NETWORK-ATTEMPT" in r1.stderr or "retired" not in r1.stderr:
                errs.append(f"{env}: retired environment's health probe (check-health.py) does not refuse before connecting")
        names[env] = [n for n, _ in svc]
        listed = [re.sub(r"^https://", "", u) for _, u in svc]
        for h in listed: hosts.setdefault(h, []).append(env)
        r = subprocess.run(["sh", os.path.join(obs, "prometheus-entrypoint.sh")], capture_output=True, text=True,
                           env={"PATH": os.environ["PATH"], "WASLA_OBS_ENVIRONMENT": env, "WASLA_OBS_CONFIG_DIR": obs, "WASLA_OBS_RENDER_ONLY": "1"})
        if r.returncode: errs.append(f"{env}: entrypoint failed: {r.stderr.strip()}"); continue
        docs = list(yaml.safe_load_all(r.stdout))
        if len(docs) != 2: errs.append(f"{env}: render-only output is not config + file_sd target groups"); continue
        c, groups = docs
        sd = c["scrape_configs"][0].get("file_sd_configs") or []
        if "static_configs" in c["scrape_configs"][0] or sd != [{"files": ["targets/wasla-services.json"], "refresh_interval": "1m"}]:
            errs.append(f"{env}: service targets must come from file_sd targets/wasla-services.json (CLM-0911)")
        if not (isinstance(groups, list) and len(groups) == 1 and isinstance(groups[0], dict)):
            errs.append(f"{env}: file_sd must hold exactly one target group"); continue
        got = groups[0].get("targets")
        if got != listed: errs.append(f"{env}: rendered targets differ from the file")
        if (groups[0].get("labels") or {}).get("environment") != env: errs.append(f"{env}: environment label wrong")
        ams = c["alerting"]["alertmanagers"]
        if (am[0] == "none") != (ams == []): errs.append(f"{env}: alerting block does not match the alertmanager line")
    if len(owners) > 1: errs.append(f"more than one environment owns paging: {owners}")
    hc = open(os.path.join(root, "scripts/ops/health/check-health.py")).read()
    if HOST.search(hc): errs.append("scripts/ops/health/check-health.py contains a hostname")
    for h, envs in hosts.items():
        if len(envs) > 1: errs.append(f"host {h} listed by several environments: {envs}")
    ref = next(iter(names.values()))
    for e, n in names.items():
        if sorted(n) != sorted(ref): errs.append(f"{e}: service set differs")
    r = subprocess.run(["sh", os.path.join(obs, "prometheus-entrypoint.sh")], capture_output=True, text=True,
                       env={"PATH": os.environ["PATH"], "WASLA_OBS_CONFIG_DIR": obs, "WASLA_OBS_RENDER_ONLY": "1"})
    if r.returncode == 0: errs.append("entrypoint starts without WASLA_OBS_ENVIRONMENT")
    return errs

errs = check(".")
for e in errs: print("  ✗", e)
if errs: sys.exit(1)
print("  ✓ targets per environment: template and collector host-free; every environment renders through the real entrypoint; no shared host; ≤1 paging owner; fail closed without environment")

def mutate(desc, fn):
    d = tempfile.mkdtemp()
    try:
        for p in ("infra/observability", "services/observability/src"): shutil.copytree(p, os.path.join(d, p))
        for p in ("scripts/ops/health/check-health.py",):
            os.makedirs(os.path.dirname(os.path.join(d, p)), exist_ok=True); shutil.copy(p, os.path.join(d, p))
        fn(d)
        if not check(d): print(f"  ✗ self-test: mutation not caught — {desc}"); return False
        return True
    finally: shutil.rmtree(d)

def edit(path, a, b):
    def f(d):
        p = os.path.join(d, path); s = open(p).read(); assert a in s, (path, a); open(p, "w").write(s.replace(a, b, 1))
    return f

# CLM-0504: self-test anchors must be state-independent. The paging owner
# legitimately moves (blue/green flip: singapore none->AM host, oregon-legacy
# AM host->none), so mutations anchored on the
# CURRENT content derive their anchor from the live files instead of literals.
SG = "infra/observability/targets/production.targets"
sg_text = open(SG).read()
sg_host = re.search(r"^service wasla-audit (\S+)$", sg_text, re.M).group(1)
# The environment the "default environment" mutation injects: any environment other than
# the paging owner (until CLM-0786 read from service-health.yml, now from the targets files).
_owner = [f[:-8] for f in os.listdir("infra/observability/targets") if f.endswith(".targets")
          and not re.search(r"^alertmanager none$", open(os.path.join("infra/observability/targets", f)).read(), re.M)]
other = "production" if _owner != ["production"] else "retired"
# the "second paging owner" mutation gives an AM host to a currently-AM-less
# environment (whichever file declares `alertmanager none`), so it always
# produces two owners and stays catchable in any paging-owner state.
none_files = [os.path.join("infra/observability/targets", f) for f in os.listdir("infra/observability/targets")
              if f.endswith(".targets") and re.search(r"^alertmanager none$", open(os.path.join("infra/observability/targets", f)).read(), re.M)]
# With no current paging owner (CLM-0910: shadow mode until a server is chosen) two files gain an AM host.
_need = 2 - len(_owner)
def _two_owners(d):
    for i, nf in enumerate(sorted(none_files)[:_need]):
        edit(nf, "alertmanager none", f"alertmanager alertmanager-{i}.wasla.invalid")(d)
second_owner = _two_owners if _need >= 1 and len(none_files) >= _need else None
cases = [
    ("second paging owner", second_owner),
    ("hostname in template", edit("infra/observability/prometheus.yml", 'job_name: "wasla-services"', 'job_name: "orders.example.com"')),
    ("static targets instead of file_sd", edit("infra/observability/prometheus.yml", "    file_sd_configs:", "    static_configs:\n      - targets: []\n    file_sd_configs:")),
    ("file_sd path changed", edit("infra/observability/prometheus.yml", '["targets/wasla-services.json"]', '["targets/*.json"]')),
    ("bare host with an unlisted suffix in a non-service scrape", edit("infra/observability/prometheus.yml", '          - "localhost:__PORT__"', '          - "localhost:__PORT__"\n  - job_name: "x"\n    static_configs:\n      - targets: ["api.example.uk:443"]')),
    ("bare host in a hard-coded alerting block", edit("infra/observability/prometheus.yml", "alerting:\n__ALERTING__", "alerting:\n  alertmanagers:\n    - static_configs:\n        - targets: [\"am.example.museum\"]")),
    ("platform label returns", edit("infra/observability/prometheus.yml", '          - "localhost:__PORT__"\n', '          - "localhost:__PORT__"\n        labels:\n          platform: legacy\n')),
    ("hostname in collector", edit("services/observability/src/config.ts", "const ENV_NAME", "const X = 'https://orders.example.com';\nconst ENV_NAME")),
    ("new env scrapes a retired host", edit(SG, sg_host, "https://audit.retired.invalid")),
    ("service set differs", edit(SG, "service wasla-audit ", "service wasla-audit2 ")),
    ("targets not shipped", edit("infra/observability/Dockerfile.prometheus", "COPY targets/ /etc/prometheus/targets/", "")),
    ("default environment", edit("infra/observability/prometheus-entrypoint.sh", ': "${WASLA_OBS_ENVIRONMENT:?', f'WASLA_OBS_ENVIRONMENT="${{WASLA_OBS_ENVIRONMENT:-{other}}}"; : "${{WASLA_OBS_ENVIRONMENT:?')),
    ("hostname in health probe", edit("scripts/ops/health/check-health.py", "ENVIRONMENT = ", "X = 'https://orders.example.com'\nENVIRONMENT = ")),
    ("retired status dropped", edit("infra/observability/targets/retired.targets", "status retired\n", "")),
    ("health probe ignores retired", edit("scripts/ops/health/check-health.py", 'if status and status[0][1] == "retired":', 'if False:')),
    ("entrypoint ignores retired", edit("infra/observability/prometheus-entrypoint.sh", "  retired) [", "  retired) true || [")),
    ("declared environment mismatch", edit(SG, "environment production", "environment retired")),
]
live_cases = [c for c in cases if c[1] is not None]
if second_owner is None: print("  ⊘ second-paging-owner mutation N/A: every environment owns paging")
ok = all([mutate(d, f) for d, f in live_cases])
if not ok: sys.exit(1)
print(f"  ✓ self-test: {len(live_cases)}/{len(cases)} mutations caught")
PY
