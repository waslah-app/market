#!/usr/bin/env bash
# golden-journey.sh — رحلةٌ ذهبيّةٌ واحدةٌ على حزمةٍ مُقلِعة، على أيِّ هدفِ نشر (CLM-0911 · ADR-083).
#
#   GJ_BASE=<عنوانُ الحافّةِ أو marketplace كما يُرى من داخلِ الحاوية> \
#     bash scripts/deploy/golden-journey.sh <أمرُ تنفيذٍ داخلَ حاويةِ marketplace…>
#
#   Compose:     GJ_BASE=http://edge:80 bash scripts/deploy/golden-journey.sh docker compose … exec -T marketplace
#   Kubernetes:  GJ_BASE=http://marketplace:8080 bash scripts/deploy/golden-journey.sh kubectl -n wasla-market exec -i deploy/marketplace --
#
# الرحلة: مسارُ القراءةِ الحقيقيُّ لـsearch على marketplace (هويّةُ `search`، وصلاحيّاتُها المُعلَنةُ
# نفسُها في SEARCH_MARKETPLACE_SCOPES، والموقِّعُ نفسُه `createServiceRequestSigner`، ومفاتيحُ الحاويةِ
# نفسُها من بيئتِها). يُوقِّعُ داخلَ الحاوية، فلا يغادرُها مفتاح:
#   1. GET /stores/store-1 موقَّعًا ⇒ 200 وstore_slug=store-1 (StoreResource)
#   2. GET /stores/store-1/products موقَّعًا ⇒ 200 وفيه منتجات
#   ضوابطُ سالبة: 3. بلا توقيع ⇒ 401 · 4. الرمزُ نفسُه مرّةً ثانية (إعادةُ تشغيل) ⇒ 401
#   5. رمزٌ مربوطٌ بـ/stores/store-1 على /stores/store-2 ⇒ 401
# يفترضُ بياناتِ seed-synthetic.sql (متجرُ store-1 بـ25 منتجًا). لا يكتبُ شيئًا.
set -euo pipefail
: "${GJ_BASE:?GJ_BASE مطلوب}"
[ "$#" -gt 0 ] || { echo "usage: GJ_BASE=… golden-journey.sh <exec prefix…>" >&2; exit 2; }
"$@" env GJ_BASE="$GJ_BASE" sh -c 'cd /app/services/marketplace && exec node --conditions=wasla-runtime --input-type=module -' <<'JS'
import { createServiceRequestSigner, keyRegistryFromEnv } from "@wasla/service-auth";
const base = process.env.GJ_BASE.replace(/\/+$/, "");
const sign = createServiceRequestSigner({
  serviceName: "search", audience: "marketplace", keys: keyRegistryFromEnv(process.env),
  scopes: ["marketplace:product:read", "marketplace:store:read"],
});
let fail = 0;
const ok = (c, m) => { console.log(`${c ? "✓" : "✗"} golden: ${m}`); if (!c) fail = 1; };
const get = async (path, headers = {}) => {
  const r = await fetch(base + path, { headers: { accept: "application/json", ...headers } });
  let body = null; try { body = await r.json(); } catch {}
  return { status: r.status, body };
};
// رمزُ الخطأِ وحدَه (لا الجسمُ كاملًا) يُطبَعُ عندَ الإخفاق ليُعرَفَ السبب.
const why = (r) => (r.status === 200 ? "" : ` code=${r.body?.error?.code ?? r.body?.code ?? "-"}`);
const s = await get("/stores/store-1", sign("GET", "/stores/store-1"));
ok(s.status === 200 && s.body?.store_slug === "store-1", `GET /stores/store-1 signed → ${s.status} store_slug=${s.body?.store_slug}${why(s)}`);
const p = await get("/stores/store-1/products", sign("GET", "/stores/store-1/products"));
const n = Array.isArray(p.body?.products) ? p.body.products.length : -1;
ok(p.status === 200 && n > 0, `GET /stores/store-1/products signed → ${p.status} products=${n}${why(p)}`);
const u = await get("/stores/store-1");
ok(u.status === 401, `unsigned → ${u.status} (want 401)`);
const h = sign("GET", "/stores/store-1");
const first = await get("/stores/store-1", h);
const replay = await get("/stores/store-1", h);
ok(first.status === 200 && replay.status === 401, `same token twice → ${first.status} then ${replay.status} (want 200 then 401)`);
const bound = await get("/stores/store-2", sign("GET", "/stores/store-1"));
ok(bound.status === 401, `token bound to /stores/store-1 used on /stores/store-2 → ${bound.status} (want 401)`);
process.exit(fail);
JS
