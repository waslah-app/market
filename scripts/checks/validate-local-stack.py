#!/usr/bin/env python3
"""validate-local-stack.py — حارسُ infra/compose (CLM-0791 · M6-18B).

يقرأُ ناتجَ `docker compose config --format json` (لا YAML يدويّاً: الحكمُ على ما
سيُشغِّلُه Compose فعلاً بعدَ الدمجِ والاستيفاء) ويفرضُ:
  1. كلُّ صورةٍ خارجيّةٍ مثبّتةٌ ببصمةٍ @sha256؛ وصورةُ Market من المتغيّرِ وحدَه.
  2. لا منفذَ منشورٌ إلّا للحافّة؛ PostgreSQL على شبكةٍ internal فقط.
  3. كلُّ خدمةٍ من صورةِ Market: read_only · cap_drop ALL · no-new-privileges.
  4. لا خدمةَ مُجمَّدةً (frozen في component-ownership.json) تُشغَّلُ هنا.
  5. كلُّ reverse_proxy في Caddyfile يطابقُ app-rewrites.json بادئةً وخدمةً، وكلُّ
     بادئةٍ لخدمةٍ نشطةٍ لها handle.
  6. market.env وmigrate.env وsecrets/ وbackups/ في .gitignore.
  7. فصلُ الأدوار (CLM-0779): migrate.env لخدمةِ migrate وحدَها، وmigrate لا تقرأُ market.env؛
     و postgres يُركِّبُ infra/db/roles/least-privilege.sql.
  8. backup: بدورِ wasla_backup لا المشرف، بلا سرِّ المشرف، بالمفتاحِ العامِّ (backup_pubkey)،
     لا بمستخدمِ الجذر، read_only · cap_drop ALL · no-new-privileges.
الاستعمال: validate-local-stack.py <compose-config.json>   ·   --self-test
"""
import json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
L = ROOT / "infra/compose"
MARKET_IMAGE_SENTINEL = "wasla-market-image-under-test"
DIGEST = re.compile(r"@sha256:[0-9a-f]{64}$")


MARK_MARKET, MARK_MIGRATE = "WASLA_LOCAL_ENV_MARKET", "WASLA_LOCAL_ENV_MIGRATE"


def _env_files(svc):
    """أيُّ ملفَّي البيئةِ تقرؤه الخدمة: validate-local-stack.sh يضعُ في كلٍّ علامةً (Compose
    يُدمِجُ env_file في environment ولا يُبقي المسار)."""
    env = svc.get("environment") or {}
    return [n for n, k in (("market.env", MARK_MARKET), ("migrate.env", MARK_MIGRATE)) if k in env]


def problems(cfg, caddy, rewrites, ownership, gitignore):
    out = []
    status = {c["package"]: c.get("status") for c in ownership["components"] if c.get("package")}
    svcs = cfg.get("services", {})
    for name, s in sorted(svcs.items()):
        img = s.get("image", "")
        market = img == MARKET_IMAGE_SENTINEL
        if not market and not DIGEST.search(img):
            out.append(f"{name}: صورةٌ غيرُ مثبّتةٍ ببصمة ({img})")
        if s.get("ports") and name != "edge":
            out.append(f"{name}: منفذٌ منشورٌ — الحافّةُ وحدَها تُنشَر")
        if market:
            if not s.get("read_only"):
                out.append(f"{name}: read_only غائب")
            if "ALL" not in (s.get("cap_drop") or []):
                out.append(f"{name}: cap_drop ALL غائب")
            if not any("no-new-privileges" in x for x in (s.get("security_opt") or [])):
                out.append(f"{name}: no-new-privileges غائب")
            for arg in s.get("command") or []:
                if arg.startswith("@wasla/") and status.get(arg) not in ("active", "partially-frozen"):
                    out.append(f"{name}: {arg} حالتُه {status.get(arg)} — لا تُشغَّلُ المُجمَّدةُ هنا")
    pg = svcs.get("postgres", {})
    nets = cfg.get("networks", {})
    for n in pg.get("networks", {}):
        if not nets.get(n, {}).get("internal"):
            out.append(f"postgres: على شبكةٍ غيرِ internal ({n})")
    want = {}
    for prefix, svc in rewrites["prefixes"].items():
        want[prefix] = svc
    running = {n for n, s in svcs.items() if s.get("image") == MARKET_IMAGE_SENTINEL and not s.get("profiles")}
    handles = re.findall(r"handle\s+(/[A-Za-z0-9_-]+)\*\s*\{\s*(?:#[^\n]*\n\s*)*(reverse_proxy\s+([a-z-]+):8080|respond)", caddy)
    seen = set()
    for prefix, kind, target in handles:
        seen.add(prefix)
        if prefix not in want:
            out.append(f"Caddyfile: {prefix} ليسَت في app-rewrites.json")
        elif kind.startswith("reverse_proxy"):
            if target != want[prefix]:
                out.append(f"Caddyfile: {prefix} → {target} والجدولُ يقولُ {want[prefix]}")
            if target not in running:
                out.append(f"Caddyfile: {prefix} → {target} ولا خدمةَ {target} تعملُ في الحزمة")
    for prefix, svc in want.items():
        if svc in running and prefix not in seen:
            out.append(f"Caddyfile: البادئةُ {prefix} لخدمةٍ عاملةٍ ({svc}) بلا handle")
    for entry in ("market.env", "migrate.env", "secrets/", "backups/"):
        if entry not in gitignore.split():
            out.append(f".gitignore: {entry} غائب")
    # 7. فصلُ الأدوار.
    for name, s in sorted(svcs.items()):
        files = _env_files(s)
        if name == "migrate":
            if files != ["migrate.env"]:
                out.append(f"migrate: env_file يجبُ أن يكونَ migrate.env وحدَه (وجدتُ {files})")
        elif "migrate.env" in files:
            out.append(f"{name}: يقرأُ migrate.env — وصلةُ المهاجِرِ لخدمةِ migrate وحدَها")
    if "migrate" not in svcs:
        out.append("migrate: الخدمةُ غائبة")
    mounts = [str(v.get("source", "")) if isinstance(v, dict) else str(v) for v in pg.get("volumes") or []]
    if not any(m.endswith("infra/db/roles/least-privilege.sql") for m in mounts):
        out.append("postgres: infra/db/roles/least-privilege.sql غيرُ مُركَّب — لا فصلَ أدوارٍ عندَ التهيئة")
    # 8. النسخ.
    b = svcs.get("backup")
    if b is None:
        out.append("backup: الخدمةُ غائبة")
    else:
        env = b.get("environment") or {}
        if env.get("PGUSER") != "wasla_backup":
            out.append(f"backup: PGUSER={env.get('PGUSER')} — النسخُ بدورِ wasla_backup (قراءةٌ فقط)")
        secrets = [x.get("source") if isinstance(x, dict) else x for x in b.get("secrets") or []]
        if "pg_admin_password" in secrets:
            out.append("backup: يُركِّبُ سرَّ المشرف")
        if "backup_pubkey" not in secrets:
            out.append("backup: بلا المفتاحِ العامّ — النسخةُ لن تُشفَّر")
        user = str(b.get("user") or "")
        if user.split(":")[0] in ("", "0", "root"):
            out.append(f"backup: يعملُ بالجذر (user={user or 'غائب'})")
        if not b.get("read_only"):
            out.append("backup: read_only غائب")
        if "ALL" not in (b.get("cap_drop") or []):
            out.append("backup: cap_drop ALL غائب")
        if not any("no-new-privileges" in x for x in (b.get("security_opt") or [])):
            out.append("backup: no-new-privileges غائب")
    return out


def load_real(cfg_path):
    return (json.loads(Path(cfg_path).read_text()), (L / "Caddyfile").read_text(),
            json.loads((ROOT / "infra/edge/app-rewrites.json").read_text()),
            json.loads((ROOT / "packages/ownership/component-ownership.json").read_text()),
            (L / ".gitignore").read_text())


def self_test():
    import copy
    base_cfg = {"services": {
        "postgres": {"image": "postgres:17@sha256:" + "a" * 64, "networks": {"internal": {}}},
        "marketplace": {"image": MARKET_IMAGE_SENTINEL, "read_only": True, "cap_drop": ["ALL"],
                        "security_opt": ["no-new-privileges:true"], "command": ["@wasla/marketplace-service"]},
        "edge": {"image": "caddy@sha256:" + "b" * 64, "ports": [{"published": "80"}]},
        "migrate": {"image": MARKET_IMAGE_SENTINEL, "read_only": True, "cap_drop": ["ALL"],
                    "security_opt": ["no-new-privileges:true"], "environment": {MARK_MIGRATE: "1"}},
        "backup": {"image": "postgres:17@sha256:" + "c" * 64, "user": "70:70", "read_only": True,
                   "cap_drop": ["ALL"], "security_opt": ["no-new-privileges:true"],
                   "environment": {"PGUSER": "wasla_backup"},
                   "secrets": [{"source": "pg_backup_password"}, {"source": "backup_pubkey"}]}},
        "networks": {"internal": {"internal": True}}}
    base_cfg["services"]["marketplace"]["environment"] = {MARK_MARKET: "1"}
    base_cfg["services"]["postgres"]["volumes"] = [{"source": "/r/infra/db/roles/least-privilege.sql"}]
    caddy = "handle /stores* {\n\treverse_proxy marketplace:8080\n}\n"
    rew = {"prefixes": {"/stores": "marketplace"}}
    own = {"components": [{"package": "@wasla/marketplace-service", "status": "active"},
                          {"package": "@wasla/orders-service", "status": "frozen"}]}
    gi = "market.env\nmigrate.env\nsecrets/\nbackups/\n"
    cases = []
    def case(label, mutate, expect_fail):
        c, cd, r, o, g = copy.deepcopy(base_cfg), caddy, copy.deepcopy(rew), own, gi
        c, cd, r, g = mutate(c, cd, r, g)
        cases.append((label, bool(problems(c, cd, r, o, g)) == expect_fail))
    case("أساسٌ سليم", lambda c, cd, r, g: (c, cd, r, g), False)
    def unpinned(c, cd, r, g): c["services"]["postgres"]["image"] = "postgres:17"; return c, cd, r, g
    case("صورةٌ بلا بصمة", unpinned, True)
    def pgport(c, cd, r, g): c["services"]["postgres"]["ports"] = [{"published": "5432"}]; return c, cd, r, g
    case("postgres منشور", pgport, True)
    def rw(c, cd, r, g): del c["services"]["marketplace"]["read_only"]; return c, cd, r, g
    case("بلا read_only", rw, True)
    def frozen(c, cd, r, g): c["services"]["marketplace"]["command"] = ["@wasla/orders-service"]; return c, cd, r, g
    case("خدمةٌ مُجمَّدة", frozen, True)
    def wrong(c, cd, r, g): return c, cd.replace("marketplace:8080", "search:8080"), r, g
    case("توجيهٌ لخدمةٍ خاطئة", wrong, True)
    def missing(c, cd, r, g): r["prefixes"]["/products"] = "marketplace"; return c, cd, r, g
    case("بادئةٌ نشطةٌ بلا handle", missing, True)
    def netpub(c, cd, r, g): c["networks"]["internal"]["internal"] = False; return c, cd, r, g
    case("شبكةُ postgres غيرُ internal", netpub, True)
    def gitig(c, cd, r, g): return c, cd, r, "migrate.env\nsecrets/\nbackups/\n"
    case("market.env غيرُ مُتجاهَل", gitig, True)
    def gitig2(c, cd, r, g): return c, cd, r, "market.env\nsecrets/\nbackups/\n"
    case("migrate.env غيرُ مُتجاهَل", gitig2, True)
    def leak(c, cd, r, g): c["services"]["marketplace"]["environment"][MARK_MIGRATE] = "1"; return c, cd, r, g
    case("خدمةُ تشغيلٍ تقرأُ migrate.env", leak, True)
    def migshared(c, cd, r, g): c["services"]["migrate"]["environment"][MARK_MARKET] = "1"; return c, cd, r, g
    case("migrate تقرأُ market.env", migshared, True)
    def nolp(c, cd, r, g): c["services"]["postgres"]["volumes"] = []; return c, cd, r, g
    case("postgres بلا least-privilege.sql", nolp, True)
    def bkadmin(c, cd, r, g): c["services"]["backup"]["environment"]["PGUSER"] = "wasla_admin"; return c, cd, r, g
    case("backup بالمشرف", bkadmin, True)
    def bkadminsec(c, cd, r, g): c["services"]["backup"]["secrets"].append({"source": "pg_admin_password"}); return c, cd, r, g
    case("backup يُركِّبُ سرَّ المشرف", bkadminsec, True)
    def bknokey(c, cd, r, g): c["services"]["backup"]["secrets"] = [{"source": "pg_backup_password"}]; return c, cd, r, g
    case("backup بلا مفتاحٍ عامّ", bknokey, True)
    def bkroot(c, cd, r, g): c["services"]["backup"]["user"] = "0:0"; return c, cd, r, g
    case("backup بالجذر", bkroot, True)
    def bkrw(c, cd, r, g): del c["services"]["backup"]["read_only"]; return c, cd, r, g
    case("backup بلا read_only", bkrw, True)
    failed = [l for l, ok in cases if not ok]
    for l, ok in cases:
        print(("✓ " if ok else "✗ ") + l)
    print(f"self-test: {len(cases) - len(failed)}/{len(cases)}")
    return 1 if failed else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(self_test())
    if len(sys.argv) != 2:
        print(__doc__); sys.exit(64)
    ps = problems(*load_real(sys.argv[1]))
    for p in ps:
        print("✗ " + p)
    print("validate-local-stack: " + ("سليم" if not ps else f"{len(ps)} مشكلة"))
    sys.exit(1 if ps else 0)
