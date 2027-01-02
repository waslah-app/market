# CLM-0935 — حدودُ مدخلِ الخدمات: الدفعةُ 1ب (identity · support)، مقسومةً من #169

- **Work Item:** M1-08 · **Branch:** `sec/service-ingress-rate-limit-identity-support` · **القاعدة:** `sec/service-ingress-rate-limit-audit-billing` (#191، CLM-0934).
- **الجزءُ الثالثُ من تقسيمِ #169:** #190 ← #191 ← هذا الطلب. وطريقةُ البناءِ كما في CLM-0934: فرقُ #169 وحدَه من `ac6313df884aa639be7605198a418c4fa5594a72` إلى `4b5d8e04a101669b9db94827d06842ff5ba578bc`، مقصوراً على مساراتِ identity وsupport.
- **المنقول:**
  - `services/{identity,support}/src/http/app.ts`، ومعها `contracts/api.openapi.yml` و`contracts/errors.md` واختبارُ `ingress-composition.test.ts`.
  - `packages/contracts/{identity,support}/src/api-types.ts`.
  - جذرا identity وsupport في `EDGE_PROTECTION_LEDGER.json` كما هما في رأسِ #169.
- **السقف:** في `edge_wiring_guard.py` من 18 إلى 16. وأُضيفت الطفرةُ M33: يعودُ جذرُ الهويّةِ `gap` فيُكتشَفُ `[EW-PROT-GAP-GROWTH]` (17 > 16). وهي طفرةُ M32 الأصليّةُ في #169.

## الدليل (FACT، محلّيّاً)

| الأمر | النتيجة |
|---|---|
| vitest في `services/identity` | 10 ملفّات · 93/93 |
| vitest في `services/support` | 9 ملفّات · 134/134 |
| `tsc --noEmit` في `services/identity` و`services/support` و`packages/contracts/identity` و`packages/contracts/support` | 0 |
| `python3 scripts/checks/lib/edge_wiring_guard.py` | يمرّ |
| `gov-cases-edge-wiring.sh` (في worktree) | 36/36، ومنها M32 على audit وM33 على identity |

- طفراتُ الاختبارِ M1–M4 لكلِّ خدمة **لم تُعَد هنا (NOT RE-RUN)**. ملفّاتُ الاختبارِ منقولةٌ كما هي.
- **BLOCKED_BY_OWNER:** لا يُدمجُ هذا الطلبُ قبلَ قرارِ المالك R13-01 (`docs/governance/OWNER_DECISION_R13-01_SERVICE_RATE_LIMITED.md`).
