# gov-cases-edge-wiring.sh — حالاتُ طفرةٍ للحارسِ 29 (edge-wiring-guard · D6 · CLM-0691).
#
# تُستدعى من `scripts/checks/test-governance.sh` وتعملُ في نسخةِ `/tmp` (`$T`).
#
# عقدُ كلِّ طفرةٍ (`_ew_door`): الحارسُ 29 نفسُهُ يُستدعى مباشرةً، ويجبُ أن:
#   1. يخرجَ برمزٍ غيرِ صفريٍّ،
#   2. ويطبعَ سطرَ إخفاقِهِ (`✗ edge-wiring-guard`)،
#   3. ويطبعَ رمزَ البابِ المستهدَفِ بعينِهِ (`[EW-…]`)،
#   4. ولا يطبعَ رمزَ البابِ المستبعَدِ إن سُمِّيَ (عزلُ السببِ: الطفرةُ تُسقِطُ
#      البابَ المقصودَ لا بابًا مجاورًا مصادفةً).
# فإسقاطُ اختبارٍ آخرَ أو رمزُ خروجٍ وحدَه لا يكفي.
#
# وتجاورُها ضوابطُ موجبةٌ (`_ew_pass`): الشجرةُ النظيفةُ تُمرِّرُ الحارسَ — كي لا
# يكونَ البابُ جدارًا أعمى يرفضُ كلَّ شيءٍ فيبدو صارمًا وهو لا يقيس.
# كلُّ التشويهاتِ في نسخةِ `/tmp` وحدَها وتُستعادُ بعدَ كلِّ حالةٍ؛ المستودعُ الحقيقيُّ
# لا يُمسُّ.
#
# المرجع: ADR-069 · CLM-0661 (D6) · CLM-0691 · CLM-0693 (M5/M6).

printf '\n\033[1m[د] ترطيبُ حدِّ القناةِ في المدخلِ (D6 · CLM-0691 · الحارسُ 29)\033[0m\n'

EW=scripts/checks/validate-edge-wiring.sh
EW_MAIN="bots/customer-bot/src/main.ts"
EW_CUST_EDGE="bots/customer-bot/src/edge.ts"
EW_DRV_EDGE="bots/driver-bot/src/edge.ts"

if [[ ! -f "$EW" ]]; then
  printf '  \033[31m✗\033[0m %s مفقودٌ — لا تُقاسُ عضَّةُ حارسٍ غائبٍ\n' "$EW"
  ((FAIL++))
  return 0 2>/dev/null || exit 1
fi

EW_BK=/tmp/edge_wiring_backup
rm -rf "$EW_BK"; mkdir -p "$EW_BK"
for _f in "$EW_MAIN" "$EW_CUST_EDGE" "$EW_DRV_EDGE"; do
  cp "$_f" "$EW_BK/$(echo "$_f" | tr / _)"
done

_ew_restore() {
  for _f in "$EW_MAIN" "$EW_CUST_EDGE" "$EW_DRV_EDGE"; do
    cp "$EW_BK/$(echo "$_f" | tr / _)" "$_f"
  done
}

# _ew_door <وصف> <رمز متوقع> [رمز مستبعد] — الطفرةُ مُطبَّقةٌ سلفًا.
_ew_door() {
  local desc="$1" want="$2" exclude="${3:-}"
  local out rc
  out="$(bash "$EW" 2>&1)"; rc=$?
  if [[ $rc -ne 0 && "$out" == *"✗ edge-wiring-guard"* && "$out" == *"$want"* && ( -z "$exclude" || "$out" != *"$exclude"* ) ]]; then
    printf '  \033[32m✓\033[0m %s\n' "$desc"
    ((PASS++))
  else
    printf '  \033[31m✗\033[0m %s — رمزُ الخروجِ %s والمطلوبُ %s\n' "$desc" "$rc" "$want"
    printf '%s\n' "$out" | sed 's/^/      /' | tail -8
    ((FAIL++))
  fi
}

# _ew_pass <وصف> — ضابطٌ موجبٌ: الشجرةُ النظيفةُ تُمرِّرُ الحارسَ.
_ew_pass() {
  local desc="$1" out rc
  out="$(bash "$EW" 2>&1)"; rc=$?
  if [[ $rc -eq 0 && "$out" == *"✓ edge-wiring-guard"* ]]; then
    printf '  \033[32m✓\033[0m %s\n' "$desc"
    ((PASS++))
  else
    printf '  \033[31m✗\033[0m %s — رمزُ الخروجِ %s\n' "$desc" "$rc"
    printf '%s\n' "$out" | sed 's/^/      /' | tail -8
    ((FAIL++))
  fi
}

# M1: عودةُ المدخلِ إلى بناءٍ من غيرِ الحدِّ (عيبُ السلفِ) — يُسقِطُ البابَينِ معًا
#     لأنَّ الاستيرادَ والتمريرَ كلاهما يختفي، لكنَّ الحارسَ يذكرُ كلًّا برمزِهِ.
python3 - "$EW_MAIN" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
s = s.replace('import { BOT } from "./server.js";\nimport { buildAppWithEdge } from "./edge.js";',
              'import { BOT, buildApp } from "./server.js";')
s = s.replace("void runBotApp(BOT, buildAppWithEdge);", "void runBotApp(BOT, () => buildApp());")
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M1: مدخلٌ بلا حدٍّ (بناءٌ من server.js مباشرةً) تُسقِطُ [EW-MAIN-IMPORT] و[EW-MAIN-LAUNCH]" "[EW-MAIN-IMPORT]"
out="$(bash "$EW" 2>&1)"
if [[ "$out" == *"[EW-MAIN-LAUNCH]"* ]]; then printf '  \033[32m✓\033[0m الطفرةُ M1 تُسقِطُ [EW-MAIN-LAUNCH] أيضًا (التمريرُ لا الاستيرادَ وحده)\n'; ((PASS++)); else printf '  \033[31m✗\033[0m M1 لم تُسقِطِ [EW-MAIN-LAUNCH]\n'; ((FAIL++)); fi
_ew_restore

# M2: مسارُ قائمةٍ يحلُّ إلى غائبٍ — البابُ المحلولُ [EW-ALLOWLIST-URL] وحدهُ
#     لا [EW-ALLOWLIST-JSON] (عزلُ السببِ: الغائبُ لا يُقرأُ أصلًا).
python3 - "$EW_CUST_EDGE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
s = s.replace('"../../../packages/channel-edge/allowlist/customer-mini-app.json"',
              '"../../../packages/channel-edge/allowlist/absent-file.json"')
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M2: allowlistUrl يحلُّ إلى غائبٍ فتُسقِطُ [EW-ALLOWLIST-URL]" "[EW-ALLOWLIST-URL]" "[EW-ALLOWLIST-JSON]"
_ew_restore

# M3: ملفُّ قائمةٍ موجودٌ لكنهُ ليسَ JSON — البابُ [EW-ALLOWLIST-JSON] وحدهُ.
python3 - <<'PY'
from pathlib import Path
p = Path("packages/channel-edge/allowlist/customer-mini-app.json")
p.write_text("{not-json", encoding="utf-8")
PY
_ew_door "الطفرةُ M3: قائمةٌ ليست JSON فتُسقِطُ [EW-ALLOWLIST-JSON]" "[EW-ALLOWLIST-JSON]" "[EW-ALLOWLIST-URL]"
_ew_restore
# استعادةُ ملفِّ القائمةِ المُشوَّهِ من git في نسخةِ /tmp — لا يمسُّ المستودعَ الحقيقيَّ
git checkout -q -- packages/channel-edge/allowlist/customer-mini-app.json

# M4: حذفُ وحدةِ حدِّ السائقِ — إخفاقٌ مغلقٌ [EW-READ] لا نجاحٌ صامتٌ.
mv "$EW_DRV_EDGE" /tmp/edge_wiring_driver_edge.bak
_ew_door "الطفرةُ M4: وحدةُ حدٍّ مفقودةٌ تُسقِطُ [EW-READ] (فشلٌ مغلقٌ لا تخطٍّ)" "[EW-READ]"
mv /tmp/edge_wiring_driver_edge.bak "$EW_DRV_EDGE"

# M5 (CLM-0693): ترطيبٌ يعيشُ في تعليقاتٍ فقط — الاستيرادُ والتمريرُ مذكورانِ في
#     سطورِ تعليقٍ بينما الشيفرةُ تبني عبرَ alias لـbuildApp — الحارسُ يجرّدُ التعليقاتِ
#     قبلَ المطابقةِ فتسقطُ البابانِ [EW-MAIN-IMPORT] و[EW-MAIN-LAUNCH] (لا يمرَّرَ ما لا
#     ينفَّذُ).
python3 - "$EW_MAIN" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
s = s.replace('import { BOT } from "./server.js";\nimport { buildAppWithEdge } from "./edge.js";',
              'import { BOT, buildApp as makeApp } from "./server.js";\n\n// import { buildAppWithEdge } from "./edge.js"; — runBotApp(BOT, buildAppWithEdge) reserved for D6')
s = s.replace("void runBotApp(BOT, buildAppWithEdge);", "void runBotApp(BOT, () => makeApp());")
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M5: ترطيبٌ في تعليقاتٍ فقط وalias لـbuildApp تُسقِطُ [EW-MAIN-IMPORT] و[EW-MAIN-LAUNCH]" "[EW-MAIN-IMPORT]"
out="$(bash "$EW" 2>&1)"
if [[ "$out" == *"[EW-MAIN-LAUNCH]"* ]]; then printf '  \033[32m✓\033[0m الطفرةُ M5 تُسقِطُ [EW-MAIN-LAUNCH] أيضًا (التمريرُ لا الاستيرادَ وحده)\n'; ((PASS++)); else printf '  \033[31m✗\033[0m M5 لم تُسقِطِ [EW-MAIN-LAUNCH]\n'; ((FAIL++)); fi
_ew_restore

# M6 (CLM-0693): متغيّرُ `new URL` سليمٌ قبلَ الخاصيةِ بينما قيمةُ allowlistUrl نفسُها تُشيرُ
#     إلى غائبٍ — الحارسُ يستخرجُ مسارَ **الخاصيةِ** تحديدًا لا أوّلَ `new URL` في الملفِ،
#     فتسقطُ [EW-ALLOWLIST-URL] وحدها.
python3 - "$EW_CUST_EDGE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
anchor = "    allowlistUrl: fileURLToPath("
assert anchor in s
s = s.replace(anchor, '    const diagUrl = new URL("../../../packages/channel-edge/allowlist/driver-mini-app.json", import.meta.url);\n' + anchor, 1)
s = s.replace('"../../../packages/channel-edge/allowlist/customer-mini-app.json"',
              '"../../../packages/channel-edge/allowlist/absent-file.json"')
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M6: URL سليمٌ في متغيّرٍ مجاورٍ وallowlistUrl نفسُها غائبةٌ تُسقِطُ [EW-ALLOWLIST-URL]" "[EW-ALLOWLIST-URL]" "[EW-ALLOWLIST-JSON]"
_ew_restore

# ── CLM-0893: سجلُّ حمايةِ نقاطِ الدخول (EW-PROT-*) ─────────────────────────
EW_LEDGER="docs/07-security/EDGE_PROTECTION_LEDGER.json"
EW_CE="packages/channel-edge/src/create-channel-edge.ts"
cp "$EW_LEDGER" "$EW_BK/ledger.json"; cp "$EW_CE" "$EW_BK/ce.ts"
_ew_restore_prot() { cp "$EW_BK/ledger.json" "$EW_LEDGER"; cp "$EW_BK/ce.ts" "$EW_CE"; _ew_restore; }

_ew_ledger() {  # _ew_ledger <python يعدّلُ d>
  python3 - "$EW_LEDGER" "$1" <<'PY'
import json, sys
p, code = sys.argv[1], sys.argv[2]
d = json.load(open(p, encoding="utf-8"))
exec(code)
json.dump(d, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PY
}

# مداخلُ وملفّاتٌ إضافيةٌ تمسُّها طفراتُ CLM-0894 — نسخٌ احتياطيٌّ واستعادةٌ صريحان.
EW_CUST_EV="bots/customer-bot/src/__tests__/edge-composition.test.ts"
EW_ALLOW="packages/channel-edge/allowlist/customer-mini-app.json"
cp "$EW_CUST_EV" "$EW_BK/ev.ts"; cp "$EW_ALLOW" "$EW_BK/allow.json"
_ew_restore_prot() {
  cp "$EW_BK/ledger.json" "$EW_LEDGER"; cp "$EW_BK/ce.ts" "$EW_CE"
  cp "$EW_BK/ev.ts" "$EW_CUST_EV"; cp "$EW_BK/allow.json" "$EW_ALLOW"
  rm -rf services/zz-gov-probe packages/zz-gov-probe
  _ew_restore
}
EW_CUST_SURF='next(e for e in d["roots"] if e["root"]=="bots/customer-bot/src/main.ts")["surfaces"][0]'

# M7: خدمةٌ جديدةٌ تستمعُ بلا إدراجٍ ⇒ [EW-PROT-UNLISTED]
mkdir -p services/zz-gov-probe/src/http && printf 'export const up = (a: { listen(p: number): void }) => a.listen(0);\n' > services/zz-gov-probe/src/http/server.ts
_ew_door "الطفرةُ M7: خدمةٌ جديدةٌ تستمعُ بلا إدراجٍ في السجلِّ تُسقِطُ [EW-PROT-UNLISTED]" "[EW-PROT-UNLISTED]"
_ew_restore_prot

# M8: الاسمُ حاضرٌ في الملفِّ لكن خارجَ وسائطِ النداء ⇒ [EW-PROT-WIRING] (لا مطابقةَ كلمة)
python3 - "$EW_CUST_EDGE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s = s.replace("    ...createEdgeSessionRateLimiters(),\n", "", 1)
s = s.replace("export function buildAppWithEdge", "const _unused = createEdgeSessionRateLimiters;\nexport function buildAppWithEdge", 1)
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M8: المحدِّدُ مُسمّىً في الملفِّ لا في وسائطِ createChannelEdge يُسقِطُ [EW-PROT-WIRING]" "[EW-PROT-WIRING]"
_ew_restore_prot

# M9: تعطيلٌ صريحٌ بعدَ الانتشار في التركيبِ المحميّ ⇒ [EW-PROT-OPTOUT]
python3 - "$EW_CUST_EDGE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s = s.replace("    ...createEdgeSessionRateLimiters(),\n", "    ...createEdgeSessionRateLimiters(),\n    preVerifyRateLimiter: undefined,\n", 1)
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M9: preVerifyRateLimiter: undefined في تركيبٍ محميٍّ يُسقِطُ [EW-PROT-OPTOUT]" "[EW-PROT-OPTOUT]"
_ew_restore_prot

# M10: دليلٌ لا يشترطُ 429 ⇒ [EW-PROT-EVIDENCE]
_ew_ledger "$EW_CUST_SURF"'["evidence"]["must_contain"]=["/edge/session"]'
_ew_door "الطفرةُ M10: دليلُ protected بلا toBe(429) يُسقِطُ [EW-PROT-EVIDENCE]" "[EW-PROT-EVIDENCE]"
_ew_restore_prot

# M11: استثناءٌ بلا قرار ⇒ [EW-PROT-EXEMPT]
_ew_ledger 'e=next(e for e in d["roots"] if e["root"]=="services/audit/src/http/server.ts"); e.update(status="exempt", reason="داخليٌّ")'
_ew_door "الطفرةُ M11: exempt بسببٍ قصيرٍ وبلا قرارٍ يُسقِطُ [EW-PROT-EXEMPT]" "[EW-PROT-EXEMPT]"
_ew_restore_prot

# M12: جذرٌ يستمعُ جديدٌ مُدرَجٌ gap ⇒ [EW-PROT-GAP-GROWTH] (الإدراجُ لا يُبيحُ النموّ)
mkdir -p services/zz-gov-probe/src/http && printf 'export const up = (a: { listen(p: number): void }) => a.listen(0);\n' > services/zz-gov-probe/src/http/server.ts
_ew_ledger 'd["roots"].append({"root":"services/zz-gov-probe/src/http/server.ts","class":"service-to-service","status":"gap","ref":"probe"})'
_ew_door "الطفرةُ M12: فجوةٌ إضافيةٌ فوقَ السقفِ تُسقِطُ [EW-PROT-GAP-GROWTH]" "[EW-PROT-GAP-GROWTH]" "[EW-PROT-UNLISTED]"
_ew_restore_prot

# M13: عودةُ المحدِّدِ اختياريًّا في الحزمة ⇒ [EW-PROT-OPTIONAL]
python3 - "$EW_CE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s = s.replace("readonly preVerifyRateLimiter: KeyedRateLimiter;", "readonly preVerifyRateLimiter?: KeyedRateLimiter;", 1)
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M13: preVerifyRateLimiter اختياريٌّ في createChannelEdge يُسقِطُ [EW-PROT-OPTIONAL]" "[EW-PROT-OPTIONAL]"
_ew_restore_prot

# M14: جذرٌ في السجلِّ لا وجودَ لهُ ⇒ [EW-PROT-STALE]
_ew_ledger 'd["roots"].append({"root":"services/ghost/src/http/server.ts","class":"service-to-service","status":"gap","ref":"probe"})'
_ew_door "الطفرةُ M14: جذرٌ ميّتٌ في السجلِّ يُسقِطُ [EW-PROT-STALE]" "[EW-PROT-STALE]"
_ew_restore_prot

# ── CLM-0894: ملاحظاتُ المراجعِ الثاني — المدخلُ الفعليُّ والاكتشافُ وربطُ الدليل ──

# M15: المدخلُ يعودُ إلى buildApp والتركيبُ ما زالَ موجودًا ⇒ [EW-PROT-ENTRY]
#      (هذا عيبُ driver-bot بعينِهِ: تركيبٌ سليمٌ لا تُطلقُهُ العمليةُ الحيّة)
python3 - "$EW_MAIN" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s = s.replace('import { BOT } from "./server.js";', 'import { BOT, buildApp } from "./server.js";', 1)
s = s.replace("void runBotApp(BOT, buildAppWithEdge);", "void buildAppWithEdge;\nvoid runBotApp(BOT, () => buildApp());", 1)
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M15: تركيبٌ محميٌّ لا يُطلقُهُ المدخلُ يُسقِطُ [EW-PROT-ENTRY]" "[EW-PROT-ENTRY]"
_ew_restore_prot

# M16: دليلُ 429 لا يستوردُ التركيبَ نفسَهُ ⇒ [EW-PROT-EVIDENCE-LINK]
python3 - "$EW_CUST_EV" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s = s.replace('import { buildAppWithEdge } from "../edge.js";', 'import { buildApp as buildAppWithEdge } from "../server.js";', 1)
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M16: دليلٌ نصّيٌّ غيرُ مربوطٍ بالتركيبِ يُسقِطُ [EW-PROT-EVIDENCE-LINK]" "[EW-PROT-EVIDENCE-LINK]"
_ew_restore_prot

# M17: جذرٌ protected وأحدُ أسطحِهِ gap ⇒ [EW-PROT-ROOT-STATUS]
#      (CLM-0903: الجذرُ صارَ protected حقًّا، فالطفرةُ تُعيدُ سطحَ الـwebhook gap والجذرُ باقٍ protected.)
_ew_ledger 'e=next(e for e in d["roots"] if e["root"]=="bots/customer-bot/src/main.ts"); next(s for s in e["surfaces"] if s["surface"]=="channel-webhook")["status"]="gap"'
_ew_door "الطفرةُ M17: مدخلٌ protected وسطحُ الـwebhook فيهِ gap يُسقِطُ [EW-PROT-ROOT-STATUS]" "[EW-PROT-ROOT-STATUS]"
_ew_restore_prot

# M18: استثناءٌ غيرُ إنتاجيٍّ يبتلعُ شجرةً إنتاجية ⇒ [EW-PROT-NONPROD]
_ew_ledger 'd["non_production"].append({"glob":"services/**","reason":"كلُّ الخدماتِ داخليةٌ فلا حاجةَ إلى حدٍّ لها هنا أبدًا","decision":"probe"})'
_ew_door "الطفرةُ M18: استثناءُ services/** يُسقِطُ [EW-PROT-NONPROD]" "[EW-PROT-NONPROD]"
_ew_restore_prot

# M19: مسارُ وكيلٍ يُفتَحُ إنتاجيًّا بلا حدٍّ لكلِّ مسار ⇒ [EW-PROT-ROUTE-UNLIMITED]
python3 - "$EW_ALLOW" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8"))
d["entries"][0]["production_open"] = True
json.dump(d, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PY
_ew_door "الطفرةُ M19: production_open بلا حدٍّ لكلِّ مسارٍ يُسقِطُ [EW-PROT-ROUTE-UNLIMITED]" "[EW-PROT-ROUTE-UNLIMITED]"
_ew_restore_prot

# M20: مستمعٌ في ملفٍّ لا يطابقُ أيَّ نمطِ اسمٍ (لا server.ts ولا main.ts) ⇒ [EW-PROT-UNLISTED]
mkdir -p packages/zz-gov-probe/src && printf 'import { createServer } from "node:http";\nexport const s = createServer(() => {});\n' > packages/zz-gov-probe/src/anything.ts
_ew_door "الطفرةُ M20: createServer في ملفٍّ اعتباطيِّ الاسمِ يُكتشَفُ ويُسقِطُ [EW-PROT-UNLISTED]" "[EW-PROT-UNLISTED]"
_ew_restore_prot

# M21: تركيبُ حدٍّ غيرُ منسوبٍ إلى أيِّ مدخل ⇒ [EW-PROT-UNLISTED]
#      (CLM-0903: أسطحُ المدخلِ الثلاثةُ تنسبُ edge.ts أيضًا، فتُنزَعُ كلُّ نسبةٍ إليه.)
_ew_ledger 'e=next(e for e in d["roots"] if e["root"]=="bots/driver-bot/src/main.ts"); e["surfaces"]=[s for s in e["surfaces"] if s.get("composition")!="bots/driver-bot/src/edge.ts"]'
_ew_door "الطفرةُ M21: driver-bot/src/edge.ts بلا نسبةٍ إلى مدخلٍ يُسقِطُ [EW-PROT-UNLISTED]" "[EW-PROT-UNLISTED]"
_ew_restore_prot

# ── CLM-0895: الإعفاءُ والاستثناءُ من سجلٍّ مغلقٍ في الحارسِ لا من نصٍّ حرٍّ في السجلّ ──
EW_GUARD="scripts/checks/lib/edge_wiring_guard.py"
cp "$EW_GUARD" "$EW_BK/guard.py"
_ew_restore_guard() { cp "$EW_BK/guard.py" "$EW_GUARD"; _ew_restore_prot; }

# M22: جذرٌ إنتاجيٌّ exempt بسببٍ مستوفٍ وقرارٍ وهميٍّ ⇒ [EW-PROT-EXEMPT-UNREGISTERED]
#      (قبلَ CLM-0895 كانت تمرُّ وتُنزلُ الفجواتِ إلى 22).
_ew_ledger 'e=next(e for e in d["roots"] if e["root"]=="services/partners/src/http/server.ts"); e.update(status="exempt", reason="هذه الخدمة داخلية بالكامل ولا تستقبل أي طلب من الإنترنت العام", decision="ADR-9999")'
_ew_door "الطفرةُ M22: جذرٌ إنتاجيٌّ exempt بقرارٍ وهميٍّ يُسقِطُ [EW-PROT-EXEMPT-UNREGISTERED]" "[EW-PROT-EXEMPT-UNREGISTERED]" "[EW-PROT-EXEMPT]"
_ew_restore_prot

# M23: الجذرُ في السجلِّ المغلقِ لكنّ قرارَهُ ADR مقترحٌ لا مقبول ⇒ [EW-PROT-EXEMPT-DECISION]
python3 - "$EW_GUARD" <<'PY2'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s = s.replace('EXEMPT_REGISTRY: dict[str, str] = {}', 'EXEMPT_REGISTRY: dict[str, str] = {"services/partners/src/http/server.ts": "docs/15-decisions/ADR-081-unlisted-exposed-entry-is-unlimited.md"}', 1)
p.write_text(s, encoding="utf-8")
PY2
_ew_ledger 'e=next(e for e in d["roots"] if e["root"]=="services/partners/src/http/server.ts"); e.update(status="exempt", reason="هذه الخدمة داخلية بالكامل ولا تستقبل أي طلب من الإنترنت العام", decision="docs/15-decisions/ADR-081-unlisted-exposed-entry-is-unlimited.md")'
_ew_door "الطفرةُ M23: إعفاءٌ مسجَّلٌ بقرارٍ Proposed يُسقِطُ [EW-PROT-EXEMPT-DECISION]" "[EW-PROT-EXEMPT-DECISION]" "[EW-PROT-EXEMPT-UNREGISTERED]"
_ew_restore_guard

# M24: استثناءٌ غيرُ إنتاجيٍّ يبدأُ بنمطٍ (s*) فيُخفي 17 خادمًا إنتاجيًّا ⇒ [EW-PROT-NONPROD]
#      (قبلَ CLM-0895 كان يمرُّ بستِّ فجواتٍ فقط).
_ew_ledger 'd["non_production"].append({"glob":"s*/*/src/http/server.ts","reason":"خوادم داخلية تعمل خلف شبكة خاصة ولا تُعرض للإنترنت العام","decision":"ADR-9999"}); d["roots"]=[r for r in d["roots"] if not (r["root"].startswith("services/") and r["root"].endswith("src/http/server.ts"))]'
_ew_door "الطفرةُ M24: نمطُ s*/… يُخفي خوادمَ إنتاجيةً يُسقِطُ [EW-PROT-NONPROD]" "[EW-PROT-NONPROD]"
_ew_restore_prot

# M25: استثناءٌ حرفيٌّ في شجرةٍ غيرِ إنتاجيةٍ لكنّهُ خارجَ السجلِّ المغلق ⇒ [EW-PROT-NONPROD-REG]
_ew_ledger 'd["non_production"].append({"glob":"tools/**","reason":"أدوات مطورين محلية لا تبنى في صورة الإنتاج أبدا","decision":"docs/14-runbooks"})'
_ew_door "الطفرةُ M25: استثناءٌ غيرُ مسجَّلٍ في الحارسِ يُسقِطُ [EW-PROT-NONPROD-REG]" "[EW-PROT-NONPROD-REG]" "[EW-PROT-NONPROD]"
_ew_restore_prot

# ── CLM-0903: حدودُ مدخلِ البوت (webhook · داخليّ · صحّة) ─────────────────────
EW_BR_APP="packages/bot-runtime/src/http/app.ts"
cp "$EW_BR_APP" "$EW_BK/br_app.ts"
_ew_restore_br() { cp "$EW_BK/br_app.ts" "$EW_BR_APP"; _ew_restore_prot; }

# M26: تعطيلٌ صريحٌ لحدودِ المدخلِ في تركيبٍ protected ⇒ [EW-PROT-OPTOUT]
python3 - "$EW_DRV_EDGE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s = s.replace("    ingressRateLimiters: overrides?.ingressRateLimiters ?? createBotIngressRateLimiters(),\n",
              "    ingressRateLimiters: overrides?.ingressRateLimiters ?? createBotIngressRateLimiters(),\n    ...{ ingressRateLimiters: undefined },\n", 1)
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M26: ingressRateLimiters: undefined في تركيبِ السائقِ يُسقِطُ [EW-PROT-OPTOUT]" "[EW-PROT-OPTOUT]"
_ew_restore_br

# M27: الحدودُ تصيرُ اختياريّةً في createBotApp ⇒ [EW-PROT-OPTIONAL]
python3 - "$EW_BR_APP" <<'PY'
import re, sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s2 = re.sub(r"readonly\s+ingressRateLimiters\s*:", "readonly ingressRateLimiters?:", s, count=1)
assert s2 != s, "M27: لا موضعَ للطفرة"
p.write_text(s2, encoding="utf-8")
PY
_ew_door "الطفرةُ M27: ingressRateLimiters اختياريٌّ في createBotApp يُسقِطُ [EW-PROT-OPTIONAL]" "[EW-PROT-OPTIONAL]"
_ew_restore_br

# M28: الحدُّ يُنزَعُ من نداءِ buildApp في تركيبِ العميلِ ⇒ [EW-PROT-WIRING]
python3 - "$EW_CUST_EDGE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s = s.replace("    ingressRateLimiters: overrides?.ingressRateLimiters ?? createBotIngressRateLimiters(),\n", "", 1)
s = s.replace("export function buildAppWithEdge", "const _unusedIngress = createBotIngressRateLimiters;\nexport function buildAppWithEdge", 1)
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M28: createBotIngressRateLimiters خارجَ وسائطِ buildApp يُسقِطُ [EW-PROT-WIRING]" "[EW-PROT-WIRING]"
_ew_restore_br

# ── CLM-0904: حدودُ مدخلِ الخدمات (قبلَ الهويّة · بعدَها · صحّة) ───────────────
EW_AUDIT_APP="services/audit/src/http/app.ts"
EW_BILL_APP="services/billing/src/http/app.ts"
EW_SVC_IRL="packages/service-auth/src/ingress-rate-limit.ts"
cp "$EW_AUDIT_APP" "$EW_BK/audit_app.ts"; cp "$EW_BILL_APP" "$EW_BK/bill_app.ts"; cp "$EW_SVC_IRL" "$EW_BK/svc_irl.ts"
_ew_restore_svc() {
  cp "$EW_BK/audit_app.ts" "$EW_AUDIT_APP"; cp "$EW_BK/bill_app.ts" "$EW_BILL_APP"; cp "$EW_BK/svc_irl.ts" "$EW_SVC_IRL"
  _ew_restore_prot
}

# M29: حدُّ serviceName يُنقَلُ قبلَ هويّةِ الخدمةِ في التدقيق ⇒ [EW-PROT-ORDER]
python3 - "$EW_AUDIT_APP" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
post = "  registerServiceIngressPostVerifyLimit(app, ingressLimiters, rateLimitedBody);\n"
assert post in s, "M29: لا موضعَ للطفرة"
s = s.replace(post, "", 1).replace("  if (options.serviceIdentity) {\n", post + "  if (options.serviceIdentity) {\n", 1)
p.write_text(s, encoding="utf-8")
PY
_ew_door "الطفرةُ M29: حدُّ الخدمةِ قبلَ الهويّةِ في التدقيقِ يُسقِطُ [EW-PROT-ORDER]" "[EW-PROT-ORDER]"
_ew_restore_svc

# M30: حدُّ النظيرِ يُنزَعُ من تركيبِ الفوترةِ (المحدِّدُ يُنشأُ ولا يُوصَل) ⇒ [EW-PROT-WIRING]
python3 - "$EW_BILL_APP" <<'PY'
import re, sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
s2 = re.sub(r"  const ingressLimiters = registerServiceIngressPreVerifyLimit\(app, \{.*?\n  \}\);\n",
            "  const ingressLimiters = createServiceIngressRateLimiters();\n  void registerServiceIngressPreVerifyLimit;\n", s, count=1, flags=re.S)
assert s2 != s, "M30: لا موضعَ للطفرة"
p.write_text(s2, encoding="utf-8")
PY
_ew_door "الطفرةُ M30: حدُّ النظيرِ غيرُ موصولٍ في الفوترةِ يُسقِطُ [EW-PROT-WIRING]" "[EW-PROT-WIRING]"
_ew_restore_svc

# M31: حدُّ مدخلِ الخدمةِ يثقُ بوكيلٍ (المهاجمُ يختارُ مفتاحَهُ عبرَ XFF) ⇒ [EW-PROT-OPTIONAL]
python3 - "$EW_SVC_IRL" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
old = "const NO_TRUSTED_PROXIES: ReadonlySet<string> = new Set();"
assert old in s, "M31: لا موضعَ للطفرة"
p.write_text(s.replace(old, 'const NO_TRUSTED_PROXIES: ReadonlySet<string> = new Set(["0.0.0.0/0"]);', 1), encoding="utf-8")
PY
_ew_door "الطفرةُ M31: وكيلٌ موثوقٌ في حدِّ مدخلِ الخدمةِ يُسقِطُ [EW-PROT-OPTIONAL]" "[EW-PROT-OPTIONAL]"
_ew_restore_svc

# M32: جذرُ التدقيقِ يعودُ gap والسقفُ مُنزَّلٌ إلى 16 ⇒ [EW-PROT-GAP-GROWTH]
_ew_ledger 'e=next(e for e in d["roots"] if e["root"]=="services/audit/src/http/server.ts"); e["status"]="gap"; e.pop("surfaces", None)'
_ew_door "الطفرةُ M32: عودةُ جذرِ التدقيقِ فجوةً تتخطّى السقفَ 16 وتُسقِطُ [EW-PROT-GAP-GROWTH]" "[EW-PROT-GAP-GROWTH]"
_ew_restore_svc

# M33 (CLM-0935): جذرُ الهويّةِ يعودُ gap والسقفُ 16 ⇒ [EW-PROT-GAP-GROWTH]
_ew_ledger 'e=next(e for e in d["roots"] if e["root"]=="services/identity/src/http/server.ts"); e["status"]="gap"; e.pop("surfaces", None)'
_ew_door "الطفرةُ M33: عودةُ جذرِ الهويّةِ فجوةً تتخطّى السقفَ 16 وتُسقِطُ [EW-PROT-GAP-GROWTH]" "[EW-PROT-GAP-GROWTH]"
_ew_restore_svc

# ضابطٌ موجبٌ: الشجرةُ النظيفةُ تُمرِّرُ الحارسَ.
_ew_pass "الشجرةُ النظيفةُ تُمرِّرُ الحارسَ (لا جدارًا أعمى)"

rm -rf "$EW_BK"
