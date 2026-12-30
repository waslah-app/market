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
     و`exempt` يتطلّبُ سببًا وقرارًا؛ و`gap` لا يتجاوزُ سقفًا ثابتًا هنا (لا يزيدُ أبدًا).
     ويُثبتُ أنّ `createChannelEdge` ما زالَ يفرضُ المحدِّدَين (لا عودةَ إلى الاختياري).

المرجع: RENDER_TEST_ENVIRONMENT_PLAN (T1) · EDGE_ALLOWLIST.md · ADR-069 · CLM-0691 · CLM-0893.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
MAIN = ROOT / "bots" / "customer-bot" / "src" / "main.ts"
EDGE = {
    "customer-bot": ROOT / "bots" / "customer-bot" / "src" / "edge.ts",
    "driver-bot": ROOT / "bots" / "driver-bot" / "src" / "edge.ts",
}

LEDGER = ROOT / "docs" / "07-security" / "EDGE_PROTECTION_LEDGER.json"
CHANNEL_EDGE = ROOT / "packages" / "channel-edge" / "src" / "create-channel-edge.ts"
# السقفُ يُخفَّضُ فقط: كلُّ جذرٍ يُحمى يُنزِلُهُ في الدفعةِ نفسِها. رفعُهُ تغييرُ حارسٍ
# يمرُّ بمراجعةِ مالكِ الشيفرة، لا تعديلُ سجلٍّ.
GAP_CEILING = 20
LISTENING_GLOBS = ("services/*/src/http/server.ts",)
LISTENING_EXTRA = (
    "services/delivery/src/core-bridge/main.ts",
    "services/observability/src/index.ts",
    "packages/bot-runtime/src/http/server.ts",
)
EDGE_COMPOSITION_GLOB = "bots/*/src/edge.ts"
STATUSES = {"protected", "exempt", "gap"}
# تعطيلٌ صريحٌ داخلَ جذرٍ محميٍّ — يُرفضُ ولو بقيَ الاسمُ حاضرًا.
OPT_OUT = re.compile(
    r"\b(rateLimiter|preVerifyRateLimiter)\s*:\s*(undefined|null|false)\b|\brateLimit\s*:\s*false\b"
)
# دلوٌ عامٌّ بلا مفتاحٍ لا يحقّقُ السياسة (حدٌّ لكلِّ مفتاح).
GLOBAL_BUCKET = re.compile(r"\bnew\s+EdgeRateLimiter\s*\(")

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
    """وسائطُ كلِّ نداءٍ لـ`callee(` حتى القوسِ المُغلِقِ المطابق (لا مطابقةَ نصٍّ في الملفِّ كلِّه)."""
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


def listening_roots() -> set[str]:
    found = {str(p.relative_to(ROOT)) for g in LISTENING_GLOBS for p in ROOT.glob(g)}
    found |= {r for r in LISTENING_EXTRA if (ROOT / r).is_file()}
    found |= {str(p.relative_to(ROOT)) for p in ROOT.glob(EDGE_COMPOSITION_GLOB)}
    return found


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
    live = listening_roots()
    for root in sorted(live - set(seen)):
        fail("EW-PROT-UNLISTED", f"جذرٌ يستمعُ وليس في السجلّ: {root} — أدرجْهُ protected أو exempt أو gap")
    for root in sorted(set(seen) - live):
        fail("EW-PROT-STALE", f"جذرٌ في السجلِّ لا وجودَ لهُ: {root}")
    gaps = 0
    for root, e in sorted(seen.items()):
        status = e.get("status")
        if status not in STATUSES:
            fail("EW-PROT-STATUS", f"{root}: حالةٌ غيرُ معروفةٍ {status!r}")
            continue
        if not isinstance(e.get("class"), str) or not e["class"]:
            fail("EW-PROT-CLASS", f"{root}: بلا فئةِ نقطةِ دخول")
        if status == "gap":
            gaps += 1
            if not e.get("missing") or not e.get("ref"):
                fail("EW-PROT-GAP-REF", f"{root}: gap يتطلّبُ missing وref")
            continue
        if status == "exempt":
            reason = str(e.get("reason", ""))
            if len(reason.split()) < 8 or not str(e.get("decision", "")).strip():
                fail("EW-PROT-EXEMPT", f"{root}: الاستثناءُ يتطلّبُ سببًا (≥ 8 كلمات) وقرارًا مُسمّى")
            continue
        # protected
        path = ROOT / root
        if not path.is_file():
            continue
        src = strip_comments(path.read_text(encoding="utf-8"))
        wiring = e.get("wiring") or {}
        callee, keys = wiring.get("call"), wiring.get("keys") or []
        if not callee or not keys:
            fail("EW-PROT-WIRING", f"{root}: protected بلا wiring.call/keys")
        else:
            spans = call_arguments(src, callee)
            if not spans:
                fail("EW-PROT-WIRING", f"{root}: لا نداءَ لـ{callee} في الجذر")
            elif not any(all(re.search(rf"\b{re.escape(k)}\b", sp) for k in keys) for sp in spans):
                fail("EW-PROT-WIRING", f"{root}: نداءُ {callee} لا يحملُ {', '.join(keys)} في وسائطِهِ")
            else:
                ok(f"{root}: {callee} يحملُ {', '.join(keys)}")
        if OPT_OUT.search(src):
            fail("EW-PROT-OPTOUT", f"{root}: تعطيلٌ صريحٌ لمحدِّدٍ في جذرٍ protected")
        if GLOBAL_BUCKET.search(src):
            fail("EW-PROT-UNKEYED", f"{root}: دلوٌ عامٌّ بلا مفتاح لا يحقّقُ السياسة")
        ev = e.get("evidence") or {}
        ev_path = ROOT / str(ev.get("file", ""))
        needles = ev.get("must_contain") or []
        if not ev.get("file") or not ev_path.is_file() or "toBe(429)" not in needles:
            fail("EW-PROT-EVIDENCE", f"{root}: دليلٌ غائبٌ أو لا يشترطُ toBe(429)")
        else:
            body = ev_path.read_text(encoding="utf-8")
            missing = [n for n in needles if n not in body]
            if missing:
                fail("EW-PROT-EVIDENCE", f"{root}: الدليلُ {ev['file']} لا يحوي {missing}")
            else:
                ok(f"{root}: دليلُ 429 حاضرٌ في {ev['file']}")
    if gaps > GAP_CEILING:
        fail("EW-PROT-GAP-GROWTH", f"الفجواتُ {gaps} > السقفِ {GAP_CEILING} — لا يُضافُ جذرٌ غيرُ محميٍّ")
    else:
        ok(f"الفجواتُ {gaps} ≤ السقفِ {GAP_CEILING}")
    # المحدِّدانِ ما زالا إلزاميَّين في الحزمة
    ce = strip_comments(must_read(CHANNEL_EDGE, "create-channel-edge.ts"))
    if re.search(r"readonly\s+(rateLimiter|preVerifyRateLimiter)\s*\?\s*:", ce) or "EDGE_RATE_LIMITER_REQUIRED" not in ce:
        fail("EW-PROT-OPTIONAL", "createChannelEdge عادَ يقبلُ غيابَ المحدِّد (حقلٌ اختياريٌّ أو بلا رفضٍ عند التركيب)")
    else:
        ok("createChannelEdge يفرضُ المحدِّدَين عند التركيب")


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
