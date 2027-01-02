#!/usr/bin/env python3
"""edge_wiring_guard — الحارس 29 · ترطيبُ حدِّ القناةِ في مدخلِ البوتِ (D6 · CLM-0691).

يقيسُ قياساً حيًّا — لا افتراضَ نشرٍ:
  1. مدخلُ بوتِ العميلِ (`bots/customer-bot/src/main.ts`) يبني التطبيقَ عبرَ
     `buildAppWithEdge` (من `./edge.js`) ويُمرِّرُهُ إلى `runBotApp` — لا `buildApp` مباشرةً
     (عيبُ السلفِ: عمليةٌ حيّةٌ بلا مساراتِ الحدِّ واختباراتٌ خضراء).
  2. `allowlistUrl` في `bots/{customer,driver}-bot/src/edge.ts` يُحَلُّ من موقعِ الوحدةِ
     (`import.meta.url`) إلى ملفٍّ موجودٍ وصالحِ JSON — استخراجُ المسارِ النسبيِّ من
     الشيفرةِ وحلُّهُ ضدَّ موقعِ الملفِّ نفسِهِ، فلا يمرَّرَ مسارٌ يُشيرُ إلى غائبٍ.

كلُّ إخفاقٍ برمزٍ ثابتٍ `[EW-…]` تطابقُهُ حالاتُ الطفرةِ بعينِها (عزلُ السببِ).
لا شبكةَ ولا git: قراءةُ قرصٍ محضةٌ — مرورٌ أو إخفاقٌ، ولا تخطّيَ.

  3. (CLM-0893) سجلُّ حمايةِ نقاطِ الدخولِ `docs/07-security/EDGE_PROTECTION_LEDGER.json`:
     كلُّ جذرٍ يستمعُ مُدرَجٌ؛ و`protected` لا يُقبلُ بوجودِ اسمٍ في الملفِّ بل بتوصيلٍ
     مقيسٍ داخلَ وسائطِ النداءِ نفسِهِ، وبدليلِ اختبارٍ يُثبتُ 429، وبلا تعطيلٍ صريح؛
     و`exempt` يتطلّبُ سببًا وقرارًا (CLM-0895: وجذرًا في سجلٍّ مغلقٍ وADR مقبولًا يقرؤهُ الحارس)؛ و`gap` لا يتجاوزُ سقفًا ثابتًا هنا (لا يزيدُ أبدًا).
     ويُثبتُ أنّ `createChannelEdge` ما زالَ يفرضُ المحدِّدَين (لا عودةَ إلى الاختياري).
  4. (CLM-0894 · ADR-081) الجذورُ تُكتشَفُ بمسحٍ عامٍّ لأنماطِ الاستماعِ لا بقائمةِ أسماء؛
     الجذرُ مدخلُ العمليةِ، وprotected فقط إن كانت كلُّ أسطحِهِ protected؛ والسطحُ المحميُّ
     يتطلّبُ أن يُطلقَ المدخلُ دالّةَ التركيبِ نفسَها، وأن يستوردَها دليلُ 429؛ ومسارُ وكيلٍ
     production_open بلا حدٍّ لكلِّ مسارٍ مرفوض. الحدودُ: عدُّ أقواسٍ لا محلِّلُ TypeScript،
     واكتشافٌ نصّيٌّ على أنماطٍ مسمّاة — فالبرهانُ السلوكيُّ هو الاختبارُ المربوط.

المرجع: EDGE_ALLOWLIST.md · ADR-069 · CLM-0691 · CLM-0893.
"""

from __future__ import annotations

import json
import re
import sys
from fnmatch import fnmatch
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
MAIN = ROOT / "bots" / "customer-bot" / "src" / "main.ts"
EDGE = {
    "customer-bot": ROOT / "bots" / "customer-bot" / "src" / "edge.ts",
    "driver-bot": ROOT / "bots" / "driver-bot" / "src" / "edge.ts",
}

LEDGER = ROOT / "docs" / "07-security" / "EDGE_PROTECTION_LEDGER.json"
CHANNEL_EDGE = ROOT / "packages" / "channel-edge" / "src" / "create-channel-edge.ts"
BOT_RUNTIME_HTTP = ROOT / "packages" / "bot-runtime" / "src" / "http"
# السقفُ يُخفَّضُ فقط: كلُّ جذرٍ يُحمى يُنزِلُهُ في الدفعةِ نفسِها. رفعُهُ تغييرُ حارسٍ
# يمرُّ بمراجعةِ مالكِ الشيفرة، لا تعديلُ سجلٍّ. (CLM-0894: 20→23 ليس نموًّا بل تصحيحٌ —
# الاكتشافُ العامُّ وجدَ مداخلَ البوتاتِ الثلاثةِ كجذورٍ، والجذرُ صارَ protected فقط إن
# كانت كلُّ أسطحِهِ protected؛ لم يُضَف سطحٌ مكشوفٌ جديد.)
# (CLM-0904) 20→18: خدمتا audit وbilling صارتا protected (الدفعةُ 1أ؛ identity وsupport في 1ب).
# (CLM-0935) 18→16: خدمتا identity وsupport صارتا protected (الدفعةُ 1ب).
GAP_CEILING = 16
# (CLM-0895) سجلّانِ مغلقانِ على نمطِ Move Pro: الاستثناءُ يُعرَّفُ هنا في الحارسِ لا في
# السجلِّ، فلا يكفي نصٌّ حرٌّ في JSON لإخفاءِ جذرٍ أو إعفائِه. توسيعُ أيٍّ منهما تغييرُ
# حارسٍ يمرُّ بمراجعةِ مالكِ الشيفرة. والقيمةُ مرجعٌ يتحقّقُ الحارسُ من وجودِهِ.
NON_PRODUCTION_REGISTRY: dict[str, str] = {
    "packages/*-e2e/**": "docs/07-security/RISK_REGISTER.md",
    "scripts/**": "docs/14-runbooks",
}
# جذرٌ إنتاجيٌّ ⇒ قرارٌ معماريٌّ مقبولٌ (Status: Accepted) في docs/15-decisions.
# فارغٌ عمدًا: الإعفاءُ ممنوعٌ افتراضيًّا، ولا إعفاءَ مشروعًا اليوم.
EXEMPT_REGISTRY: dict[str, str] = {}
DECISIONS_DIR = "docs/15-decisions"
GLOB_CHARS = re.compile(r"[*?\[]")
# اكتشافٌ عامٌّ للمستمعين — لا أنماطَ ملفّاتٍ ثابتة.
SCAN_TREES = ("services", "packages", "bots", "apps", "infra", "scripts", "tools")
PRODUCTION_TREES = {"services", "bots", "apps", "infra"}
SCAN_SUFFIXES = (".ts", ".mts", ".cts", ".js", ".mjs", ".cjs")
SKIP_DIRS = {"node_modules", "dist", "build", "coverage", "__tests__", "__fixtures__", ".turbo"}
LISTENER = re.compile(r"\.listen\s*\(|\bcreateServer\s*\(|\brunBotApp\s*\(|\bBun\.serve\s*\(|\bDeno\.serve\s*\(")
EDGE_COMPOSITION_GLOB = "bots/*/src/edge.ts"
ALLOWLIST_GLOB = "packages/channel-edge/allowlist/*.json"
STATUSES = {"protected", "exempt", "gap"}
# تعطيلٌ صريحٌ داخلَ جذرٍ محميٍّ — يُرفضُ ولو بقيَ الاسمُ حاضرًا.
OPT_OUT = re.compile(
    r"\b(rateLimiter|preVerifyRateLimiter|ingressRateLimiters|webhookPerPeer|internalPerPeer|callerPerPeer|servicePerCaller|healthPerPeer)"
    r"\s*:\s*(undefined|null|false)\b|\brateLimit\s*:\s*false\b"
)
# دلوٌ عامٌّ بلا مفتاحٍ لا يحقّقُ السياسة (حدٌّ لكلِّ مفتاح).
GLOBAL_BUCKET = re.compile(r"\bnew\s+EdgeRateLimiter\s*\(")
# (CLM-0904) خدماتٌ خدمةً-لخدمة: المدخلُ ينادي دالّةَ التركيبِ مباشرةً، والترتيبُ مفروض.
SERVICE_CLASS = "service-to-service"
PRE_VERIFY_CALL = re.compile(r"\bregisterServiceIngressPreVerifyLimit\s*\(")
IDENTITY_CALL = re.compile(r"\bregisterServiceIdentity(OnFastify)?\s*\(")
POST_VERIFY_CALL = re.compile(r"\bregisterServiceIngressPostVerifyLimit\s*\(")
SERVICE_INGRESS = ROOT / "packages" / "service-auth" / "src" / "ingress-rate-limit.ts"

FAILURES: list[str] = []


def fail(code: str, msg: str) -> None:
    print(f"  ✗ [{code}] {msg}")
    FAILURES.append(f"[{code}] {msg}")


def ok(msg: str) -> None:
    print(f"  ✓ {msg}")


def must_read(path: Path, what: str) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except OSError as exc:
        fail("EW-READ", f"تعذّرت قراءةُ {what} ({path.relative_to(ROOT)}): {exc}")
        return ""


def strip_comments(src: str) -> str:
    """يجردُ `src` تعليقاتِهِ (سطورَ `//` وكتلَ `/* */`) دونَ المساسِ بـ`//` داخلِ
    سلسلةٍ نصّيةٍ (مثل `"https://…"`) — فلا يمرَّرَ ترطيبٌ يعيشُ في تعليقٍ فقط.
    """
    out: list[str] = []
    i, n = 0, len(src)
    in_string = False
    while i < n:
        c = src[i]
        if in_string:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(src[i + 1])
                i += 2
                continue
            if c == '"':
                in_string = False
            i += 1
            continue
        if c == '"':
            in_string = True
            out.append(c)
            i += 1
            continue
        if c == "/" and i + 1 < n and src[i + 1] == "/":
            while i < n and src[i] != "\n":
                i += 1
            continue
        if c == "/" and i + 1 < n and src[i + 1] == "*":
            i += 2
            while i + 1 < n and not (src[i] == "*" and src[i + 1] == "/"):
                i += 1
            i = min(i + 2, n)
            out.append(" ")
            continue
        out.append(c)
        i += 1
    return "".join(out)


def check_main_wiring() -> None:
    raw = must_read(MAIN, "مدخلُ بوتِ العميلِ")
    if not raw:
        return
    src = strip_comments(raw)  # لا يمرَّرَ ترطيبٌ يعيشُ في تعليقٍ (M5)
    # 1) الاستيرادُ من وحدةِ الحدِّ لا من جذرِ التركيبِ وحده
    if re.search(r'import\s*\{[^}]*\bbuildAppWithEdge\b[^}]*\}\s*from\s*"\./edge\.js"', src):
        ok("main.ts يستوردُ buildAppWithEdge من ./edge.js")
    else:
        fail("EW-MAIN-IMPORT", "main.ts لا يستوردُ buildAppWithEdge من ./edge.js")
    # 2) المُطلِقُ يبني عبرَ الحدِّ — لا عبرَ buildApp مباشرةً
    if re.search(r"runBotApp\s*\(\s*BOT\s*,\s*buildAppWithEdge\s*\)", src):
        ok("المُطلِقُ يمرِّرُ buildAppWithEdge إلى runBotApp")
    else:
        fail(
            "EW-MAIN-LAUNCH",
            "runBotApp لا يُمرَّرُ إليهِ buildAppWithEdge (الحدُّ غيرُ مرطَّبٍ في المدخلِ)",
        )
    # 3) منعُ العودةِ إلى بناءٍ بلا حدٍّ (نفيٌّ لا غيابُ فحصٍ)
    if re.search(r"runBotApp\s*\(\s*BOT\s*,\s*\(\s*\)\s*=>\s*buildApp\s*\(\s*\)\s*\)", src) or re.search(
        r"runBotApp\s*\(\s*BOT\s*,\s*buildApp\s*[\),]", src
    ):
        fail("EW-MAIN-LAUNCH", "المدخلُ يعودُ إلى بناءٍ من غيرِ الحدِّ (buildApp مباشرةً)")


def check_allowlist(bot: str, edge_path: Path) -> None:
    raw = must_read(edge_path, f"وحدةُ حدِّ بوتِ {bot}")
    if not raw:
        return
    src = strip_comments(raw)
    # قياسٌ حيٌّ: استخراجُ المسارِ النسبيِّ من **خاصيةِ allowlistUrl نفسِها** كما
    # يكتبُهُ الكودُ وحلُّهُ ضدَّ موقعِ الملفِّ — لا أوّلَ `new URL` عابرٍ في الملفِ (M6).
    m = re.search(
        r'allowlistUrl\s*:\s*fileURLToPath\(\s*new URL\(\s*"([^"\\]+)"\s*,\s*import\.meta\.url\s*\)\s*,?\s*\)',
        src,
    )
    if not m:
        fail("EW-ALLOWLIST-FORM", f"خاصيةُ allowlistUrl في {bot} ليست حلًّا من موقعِ الوحدةِ (fileURLToPath(new URL(…, import.meta.url)))")
        return
    rel = m.group(1)
    resolved = (edge_path.parent / rel).resolve()
    try:
        resolved.relative_to(ROOT)
    except ValueError:
        fail("EW-ALLOWLIST-URL", f"المسارُ المحلولُ لـ{bot} خارجَ جذرِ المستودعِ: {resolved}")
        return
    if not resolved.is_file():
        fail(
            "EW-ALLOWLIST-URL",
            f"allowlistUrl في {bot} يحلُّ إلى ملفٍّ غائبٍ: {resolved.relative_to(ROOT)}",
        )
        return
    ok(f"allowlistUrl في {bot} يحلُّ إلى ملفٍّ موجودٍ: {resolved.relative_to(ROOT)}")
    try:
        json.loads(resolved.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        fail("EW-ALLOWLIST-JSON", f"قائمةُ سماحِ {bot} ليست JSON صالحًا: {exc}")
        return
    ok(f"قائمةُ سماحِ {bot} صالحةُ JSON")


def call_arguments(src: str, callee: str) -> list[str]:
    """وسائطُ كلِّ نداءٍ لـ`callee(` حتى القوسِ المُغلِقِ المطابق.

    حدٌّ مُعلَنٌ: عدُّ أقواسٍ لا محلِّلُ TypeScript — قوسٌ داخلَ سلسلةٍ نصّيةٍ يُربكُهُ.
    فهو فحصُ توصيلٍ بنيويٌّ لا برهانُ سلوك؛ البرهانُ هو اختبارُ 429 المربوطُ بالتركيبِ
    نفسِهِ (EW-PROT-EVIDENCE-LINK) لا هذا العدّ.
    """
    spans: list[str] = []
    for m in re.finditer(rf"\b{re.escape(callee)}\s*\(", src):
        depth, i = 1, m.end()
        while i < len(src) and depth:
            if src[i] == "(":
                depth += 1
            elif src[i] == ")":
                depth -= 1
            i += 1
        spans.append(src[m.end() : i - 1])
    return spans


def _is_scanned(rel: str) -> bool:
    parts = rel.split("/")
    if any(x in SKIP_DIRS for x in parts):
        return False
    name = parts[-1]
    if not name.endswith(SCAN_SUFFIXES) or name.endswith(".d.ts"):
        return False
    return not re.search(r"\.(test|spec)\.[cm]?[tj]s$", name)


def discovered_listeners(non_production: list[str]) -> set[str]:
    """اكتشافٌ عامٌّ لا قائمةٌ ثابتة: كلُّ ملفٍّ إنتاجيٍّ يستمعُ أو يُطلقُ مستمعًا."""
    found: set[str] = set()
    for tree in SCAN_TREES:
        base = ROOT / tree
        if not base.is_dir():
            continue
        for p in base.rglob("*"):
            if not p.is_file():
                continue
            rel = str(p.relative_to(ROOT))
            if not _is_scanned(rel):
                continue
            # دفاعٌ ثانٍ: لا استثناءَ يُطبَّقُ على شجرةٍ إنتاجيةٍ أيًّا كان نمطُه.
            if tree not in PRODUCTION_TREES and any(fnmatch(rel, g) for g in non_production):
                continue
            try:
                src = strip_comments(p.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError):
                continue
            if LISTENER.search(src):
                found.add(rel)
    return found


def _imports_from(src: str, name: str, importer: Path, target: Path) -> bool:
    """هل يستوردُ `importer` الاسمَ `name` من وحدةٍ تُحَلُّ إلى `target` نفسِها؟"""
    for m in re.finditer(r'import\s*\{([^}]*)\}\s*from\s*"(\.{1,2}/[^"]+)"', src):
        names = {x.strip().split(" as ")[0].strip() for x in m.group(1).split(",")}
        if name not in names:
            continue
        spec = re.sub(r"\.js$", ".ts", m.group(2))
        if (importer.parent / spec).resolve() == target.resolve():
            return True
    return False


def check_surface(root: str, s: dict, roots: set[str], klass: str = "") -> str:
    name = f"{root}#{s.get('surface', '?')}"
    status = s.get("status")
    if status not in {"protected", "gap"}:
        fail("EW-PROT-STATUS", f"{name}: حالةُ سطحٍ غيرُ معروفةٍ {status!r}")
        return "gap"
    via = s.get("via")
    if via is not None and via not in roots:
        fail("EW-PROT-STALE", f"{name}: via يُشيرُ إلى غيرِ جذرٍ في السجلّ: {via}")
    if status == "gap":
        return "gap"
    comp_rel, launch = s.get("composition"), s.get("launch")
    if not comp_rel or not launch or not (ROOT / comp_rel).is_file():
        fail("EW-PROT-ENTRY", f"{name}: protected بلا composition/launch موجودَين")
        return "gap"
    comp = ROOT / comp_rel
    entry = ROOT / root
    entry_src = strip_comments(entry.read_text(encoding="utf-8"))
    comp_src = strip_comments(comp.read_text(encoding="utf-8"))
    # (1) المدخلُ الفعليُّ يُطلقُ دالّةَ التركيبِ نفسَها — لا مجرّدَ وجودِ ملفٍّ مُركَّب.
    if not re.search(rf"\bexport\s+(async\s+)?function\s+{re.escape(launch)}\b", comp_src):
        fail("EW-PROT-ENTRY", f"{name}: {comp_rel} لا يُصدِّرُ {launch}")
    elif not _imports_from(entry_src, launch, entry, comp):
        fail("EW-PROT-ENTRY", f"{name}: المدخلُ لا يستوردُ {launch} من {comp_rel}")
    elif klass == SERVICE_CLASS and not call_arguments(entry_src, launch):
        # (CLM-0904) مدخلُ خدمةٍ لا يمرُّ بـrunBotApp: يُطلقُ دالّةَ التركيبِ بنداءٍ مباشر.
        fail("EW-PROT-ENTRY", f"{name}: المدخلُ لا ينادي {launch}( — التركيبُ غيرُ موصولٍ بالعمليةِ الحيّة")
    elif klass != SERVICE_CLASS and not any(
        re.search(rf"\b{re.escape(launch)}\b", a) for a in call_arguments(entry_src, "runBotApp")
    ):
        fail("EW-PROT-ENTRY", f"{name}: runBotApp في المدخلِ لا يُطلقُ {launch} — التركيبُ غيرُ موصولٍ بالعمليةِ الحيّة")
    else:
        ok(f"{name}: المدخلُ يُطلقُ {launch} من {comp_rel}")
    # (2) نداءُ التركيبِ يحملُ المحدِّدَين في وسائطِهِ.
    wiring = s.get("wiring") or {}
    callee, keys = wiring.get("call"), wiring.get("keys") or []
    if not callee or not keys:
        fail("EW-PROT-WIRING", f"{name}: protected بلا wiring.call/keys")
    else:
        spans = call_arguments(comp_src, callee)
        if not spans:
            fail("EW-PROT-WIRING", f"{name}: لا نداءَ لـ{callee} في {comp_rel}")
        elif not any(all(re.search(rf"\b{re.escape(k)}\b", sp) for k in keys) for sp in spans):
            fail("EW-PROT-WIRING", f"{name}: نداءُ {callee} لا يحملُ {', '.join(keys)} في وسائطِهِ")
        else:
            ok(f"{name}: {callee} يحملُ {', '.join(keys)}")
    if klass == SERVICE_CLASS:
        check_service_order(name, comp_rel, comp_src)
    if OPT_OUT.search(comp_src):
        fail("EW-PROT-OPTOUT", f"{name}: تعطيلٌ صريحٌ لمحدِّدٍ في تركيبٍ protected")
    if GLOBAL_BUCKET.search(comp_src):
        fail("EW-PROT-UNKEYED", f"{name}: دلوٌ عامٌّ بلا مفتاح لا يحقّقُ السياسة")
    # (3) الدليلُ مربوطٌ بالتركيبِ نفسِهِ: يستوردُ launch من composition ويشترطُ 429.
    ev = s.get("evidence") or {}
    ev_path = ROOT / str(ev.get("file", ""))
    needles = ev.get("must_contain") or []
    if not ev.get("file") or not ev_path.is_file() or "toBe(429)" not in needles:
        fail("EW-PROT-EVIDENCE", f"{name}: دليلٌ غائبٌ أو لا يشترطُ toBe(429)")
        return "protected"
    body = ev_path.read_text(encoding="utf-8")
    if not _imports_from(strip_comments(body), launch, ev_path, comp):
        fail("EW-PROT-EVIDENCE-LINK", f"{name}: الدليلُ {ev['file']} لا يستوردُ {launch} من {comp_rel} — 429 غيرُ مربوطٍ بهذا التركيب")
    missing = [n for n in needles if n not in body]
    if missing:
        fail("EW-PROT-EVIDENCE", f"{name}: الدليلُ {ev['file']} لا يحوي {missing}")
    else:
        ok(f"{name}: دليلُ 429 مربوطٌ بالتركيبِ في {ev['file']}")
    return "protected"


def check_service_order(name: str, comp_rel: str, comp_src: str) -> None:
    """(CLM-0904) حدُّ النظيرِ قبلَ هويّةِ الخدمة، وحدُّ serviceName بعدَها — الترتيبُ هو
    الضمان: حدٌّ بعدَ الهويّةِ لا يحمي فحصَ التوقيع، وحدُّ خدمةٍ قبلَها لا يرى serviceCaller.
    """
    pre = PRE_VERIFY_CALL.search(comp_src)
    ident = IDENTITY_CALL.search(comp_src)
    post = POST_VERIFY_CALL.search(comp_src)
    if not pre or not ident or not post:
        fail("EW-PROT-ORDER", f"{name}: {comp_rel} بلا حدِّ ما قبلَ الهويّة أو الهويّةِ أو حدِّ ما بعدَها")
    elif not (pre.start() < ident.start() < post.start()):
        fail("EW-PROT-ORDER", f"{name}: {comp_rel} لا يُرتِّبُ حدَّ النظيرِ ← الهويّة ← حدَّ الخدمة")
    else:
        ok(f"{name}: حدُّ النظيرِ قبلَ الهويّةِ وحدُّ الخدمةِ بعدَها")

def check_proxy_routes() -> None:
    """مسارٌ مفتوحٌ غيرُ مُدرَجٍ بحدٍّ هو مسارٌ بلا حدّ (نمطُ Move Pro · ADR-0139)."""
    for p in sorted(ROOT.glob(ALLOWLIST_GLOB)):
        try:
            entries = json.loads(p.read_text(encoding="utf-8")).get("entries", [])
        except (OSError, ValueError, AttributeError):
            continue  # صلاحيةُ JSON يقيسُها EW-ALLOWLIST-JSON
        opened = [e.get("path", "?") for e in entries if isinstance(e, dict) and e.get("production_open")]
        if opened:
            fail(
                "EW-PROT-ROUTE-UNLIMITED",
                f"{p.relative_to(ROOT)}: production_open بلا حدٍّ لكلِّ مسار في مسارِ الوكيل: {opened}",
            )
    ok("لا مسارَ وكيلٍ مفتوحٌ بلا حدّ")


def check_exempt(root: str, decision: str) -> None:
    """الإعفاءُ ممنوعٌ افتراضيًّا: جذرٌ في السجلِّ المغلقِ وقرارُهُ ADR مقبولٌ يقرؤهُ الحارس."""
    adr = EXEMPT_REGISTRY.get(root)
    if adr is None:
        fail("EW-PROT-EXEMPT-UNREGISTERED", f"{root}: exempt وليس في EXEMPT_REGISTRY المغلقِ في الحارس — الإعفاءُ ممنوعٌ افتراضيًّا")
        return
    path = ROOT / adr
    if decision != adr or not adr.startswith(DECISIONS_DIR + "/") or not path.is_file():
        fail("EW-PROT-EXEMPT-DECISION", f"{root}: القرارُ {decision!r} لا يطابقُ ملفَّ ADR مسجَّلًا موجودًا ({adr})")
        return
    status = re.search(r"^\*\*Status:\*\*\s*(\w+)", path.read_text(encoding="utf-8"), re.M)
    if not status or status.group(1) != "Accepted":
        fail("EW-PROT-EXEMPT-DECISION", f"{root}: {adr} ليس Accepted — قرارٌ مقترحٌ لا يُعفي")
        return
    ok(f"{root}: exempt بقرارٍ مقبولٍ {adr}")


def check_protection_ledger() -> None:
    raw = must_read(LEDGER, "سجلُّ حمايةِ نقاطِ الدخول")
    if not raw:
        return
    try:
        ledger = json.loads(raw)
    except ValueError as exc:
        fail("EW-PROT-JSON", f"السجلُّ ليس JSON صالحًا: {exc}")
        return
    entries = ledger.get("roots") if isinstance(ledger, dict) else None
    if not isinstance(entries, list):
        fail("EW-PROT-JSON", "السجلُّ بلا قائمةِ roots")
        return
    seen: dict[str, dict] = {}
    for e in entries:
        root = e.get("root") if isinstance(e, dict) else None
        if not isinstance(root, str) or not root:
            fail("EW-PROT-JSON", f"مدخلٌ بلا root: {e!r}")
            continue
        if root in seen:
            fail("EW-PROT-DUP", f"جذرٌ مكرَّرٌ في السجلّ: {root}")
        seen[root] = e
    # الاستثناءاتُ غيرُ الإنتاجيةِ: سببٌ وقرارٌ، ولا تمسُّ شجرةً إنتاجية.
    globs: list[str] = []
    for np in ledger.get("non_production") or []:
        g = str(np.get("glob", ""))
        if not g or len(str(np.get("reason", "")).split()) < 8 or not str(np.get("decision", "")).strip():
            fail("EW-PROT-NONPROD", f"استثناءٌ غيرُ إنتاجيٍّ بلا glob/سبب (≥ 8 كلمات)/قرار: {np!r}")
            continue
        head = g.split("/")[0]
        if head in PRODUCTION_TREES or GLOB_CHARS.search(head) or head not in SCAN_TREES:
            fail("EW-PROT-NONPROD", f"استثناءٌ يمسُّ شجرةً إنتاجيةً أو يبدأُ بنمطٍ لا بشجرةٍ غيرِ إنتاجيةٍ حرفية: {g}")
            continue
        if g not in NON_PRODUCTION_REGISTRY:
            fail("EW-PROT-NONPROD-REG", f"استثناءٌ غيرُ إنتاجيٍّ خارجَ السجلِّ المغلقِ في الحارس: {g}")
            continue
        if str(np.get("decision", "")).strip() != NON_PRODUCTION_REGISTRY[g] or not (ROOT / NON_PRODUCTION_REGISTRY[g]).exists():
            fail("EW-PROT-NONPROD-REG", f"قرارُ الاستثناءِ {g} لا يطابقُ مرجعَ السجلِّ المغلقِ الموجود: {NON_PRODUCTION_REGISTRY[g]}")
            continue
        hit = [r for r in seen if fnmatch(r, g)]
        if hit:
            fail("EW-PROT-NONPROD", f"الاستثناءُ {g} يُغطّي جذرًا في السجلّ: {hit}")
        globs.append(g)
    live = discovered_listeners(globs)
    for root in sorted(live - set(seen)):
        fail("EW-PROT-UNLISTED", f"ملفٌّ يستمعُ وليس في السجلّ: {root} — أدرجْهُ جذرًا")
    for root in sorted(set(seen) - live):
        fail("EW-PROT-STALE", f"جذرٌ في السجلِّ لا يستمعُ أو لا وجودَ لهُ: {root}")
    compositions: set[str] = set()
    gaps = 0
    for root, e in sorted(seen.items()):
        status = e.get("status")
        if status not in STATUSES:
            fail("EW-PROT-STATUS", f"{root}: حالةٌ غيرُ معروفةٍ {status!r}")
            continue
        if not isinstance(e.get("class"), str) or not e["class"]:
            fail("EW-PROT-CLASS", f"{root}: بلا فئةِ نقطةِ دخول")
        if status == "exempt":
            reason = str(e.get("reason", ""))
            if len(reason.split()) < 8 or not str(e.get("decision", "")).strip():
                fail("EW-PROT-EXEMPT", f"{root}: الاستثناءُ يتطلّبُ سببًا (≥ 8 كلمات) وقرارًا مُسمّى")
            check_exempt(root, str(e.get("decision", "")).strip())
            continue
        if status == "gap":
            gaps += 1
            if not e.get("ref"):
                fail("EW-PROT-GAP-REF", f"{root}: gap يتطلّبُ ref إلى الدليلِ الخاصّ")
        surfaces = e.get("surfaces") or []
        results = []
        if (ROOT / root).is_file():
            for s in surfaces:
                if not isinstance(s, dict):
                    fail("EW-PROT-JSON", f"{root}: سطحٌ غيرُ صالح {s!r}")
                    continue
                if s.get("composition"):
                    compositions.add(str(s["composition"]))
                results.append(check_surface(root, s, set(seen), str(e.get("class", ""))))
        # الجذرُ protected فقط إن كانت كلُّ أسطحِهِ protected (لا سطحَ مُعلنٌ = لا برهان).
        if status == "protected" and (not results or any(r != "protected" for r in results)):
            fail("EW-PROT-ROOT-STATUS", f"{root}: protected وفيهِ سطحٌ غيرُ محميٍّ أو بلا أسطحٍ مُثبَتة")
    for comp in sorted(str(p.relative_to(ROOT)) for p in ROOT.glob(EDGE_COMPOSITION_GLOB)):
        if comp not in compositions:
            fail("EW-PROT-UNLISTED", f"تركيبُ حدٍّ غيرُ منسوبٍ إلى سطحٍ في مدخلٍ: {comp}")
    if gaps > GAP_CEILING:
        fail("EW-PROT-GAP-GROWTH", f"الفجواتُ {gaps} > السقفِ {GAP_CEILING} — لا يُضافُ جذرٌ غيرُ محميٍّ")
    else:
        ok(f"الفجواتُ {gaps} ≤ السقفِ {GAP_CEILING}")
    check_proxy_routes()
    # المحدِّدانِ ما زالا إلزاميَّين في الحزمة
    ce = strip_comments(must_read(CHANNEL_EDGE, "create-channel-edge.ts"))
    if re.search(r"readonly\s+(rateLimiter|preVerifyRateLimiter)\s*\?\s*:", ce) or "EDGE_RATE_LIMITER_REQUIRED" not in ce:
        fail("EW-PROT-OPTIONAL", "createChannelEdge عادَ يقبلُ غيابَ المحدِّد (حقلٌ اختياريٌّ أو بلا رفضٍ عند التركيب)")
    else:
        ok("createChannelEdge يفرضُ المحدِّدَين عند التركيب")
    # CLM-0903: حدودُ مدخلِ البوتِ إلزاميّةٌ في createBotApp، ومرفوضٌ غيابُ أيٍّ منها.
    app_src = strip_comments(must_read(BOT_RUNTIME_HTTP / "app.ts", "app.ts"))
    irl_src = strip_comments(must_read(BOT_RUNTIME_HTTP / "ingress-rate-limit.ts", "ingress-rate-limit.ts"))
    if (
        not re.search(r"readonly\s+ingressRateLimiters\s*:", app_src)
        or "registerIngressPreVerifyLimit(" not in app_src
        or "registerIngressPostVerifyLimit(" not in app_src
        or "CHANNEL_INGRESS_RATE_LIMITER_REQUIRED" not in irl_src
    ):
        fail("EW-PROT-OPTIONAL", "createBotApp عادَ يقبلُ غيابَ حدودِ المدخل أو لا يُسجِّلُ خطّافَيها (CLM-0903)")
    else:
        ok("createBotApp يفرضُ حدودَ المدخلِ ويُسجِّلُ خطّافَيها")
    # CLM-0904: حدودُ مدخلِ الخدمةِ ترفضُ الغيابَ عند التركيب، ومفتاحُ النظيرِ بلا وكيلٍ موثوق.
    sir = strip_comments(must_read(SERVICE_INGRESS, "service-auth ingress-rate-limit.ts"))
    if (
        "SERVICE_INGRESS_RATE_LIMITER_REQUIRED" not in sir
        or not re.search(r"NO_TRUSTED_PROXIES\s*:\s*ReadonlySet<string>\s*=\s*new\s+Set\(\s*\)", sir)
        or "svc:${caller.serviceName}" not in sir
    ):
        fail("EW-PROT-OPTIONAL", "حدودُ مدخلِ الخدمةِ عادت تقبلُ الغيابَ أو تثقُ بوكيلٍ أو لا تُفتِّحُ بـserviceName (CLM-0904)")
    else:
        ok("حدودُ مدخلِ الخدمةِ إلزاميّةٌ، ومفتاحُ النظيرِ بلا وكيلٍ، ومفتاحُ الخدمةِ serviceName")


def main() -> int:
    print("── الحارسُ 29 · ترطيبُ حدِّ القناةِ في المدخلِ (D6 · CLM-0691/0693) ──")
    if not MAIN.is_file():
        fail("EW-READ", f"مدخلُ بوتِ العميلِ مفقودٌ: {MAIN.relative_to(ROOT)}")
    else:
        check_main_wiring()
    for bot, edge_path in EDGE.items():
        if not edge_path.is_file():
            fail("EW-READ", f"وحدةُ حدِّ {bot} مفقودةٌ: {edge_path.relative_to(ROOT)}")
        else:
            check_allowlist(bot, edge_path)
    check_protection_ledger()
    if FAILURES:
        print(f"\n✗ edge-wiring-guard: {len(FAILURES)} إخفاق. الدفعُ مرفوضٌ.")
        return 1
    print("\n✓ edge-wiring-guard: الترطيبُ مقيسٌ سليم.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
