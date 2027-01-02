# CLM-0934 — حدودُ مدخلِ الخدمات: الدفعةُ 1أ (audit · billing)، مقسومةً من #169

- **Work Item:** M1-08 · **Branch:** `sec/service-ingress-rate-limit-audit-billing` · **القاعدة:** `docs/baseline-remeasure-main-a4516c6f` (#190، CLM-0933) على `a4516c6f5ed260103a914643647935c0526e33cb`.
- **لماذا التقسيم (توجيهُ الدورة 15 §5أ):** يغيّرُ #169 ‏37 ملفّاً بإضافةِ 5,960 سطراً وحذفِ 177 (`git diff --shortstat <merge-base> <رأس #169>`). وجزؤُه المشتركُ على `main` حرفاً منذ CLM-0926. بصماتُ sha256 (أوّلُ 12 حرفاً) متطابقةٌ على `main` ورأسِ #169:
  - `packages/service-auth/src/keyed-rate-limit.ts`: `a40ed30f018f`
  - `packages/service-auth/src/ingress-rate-limit.ts`: `436449a97aa7`
  - `packages/channel-edge/src/rate-limit.ts`: `d22a094fd44d`
- **الأجزاء:** #190 للأساس وحده، ثم هذا الطلبُ للحارسِ مع audit وbilling، ثم CLM-0935 لـidentity وsupport.
- **طريقةُ البناء:** `git diff <merge-base> <رأس #169> -- <المسارات> | git apply -3`. فيُنقَلُ تغييرُ #169 وحدَه، ولا يُنقَلُ أثرُ دمجِه القديم. فرعُ #169 يحذفُ تصديرَ `./route-rate-limit` من `packages/service-auth/package.json`، ويحذفُ قسمَه من `SUPPLY_CHAIN_HARDENING.md`، وكلاهما أُضيفَ على `main` بعدَ قاعدتِه.
- **الجذورُ التي انتقلت إلى `protected` (2):** `services/audit` و`services/billing` (`src/http/server.ts`). والسقفُ في `edge_wiring_guard.py` من 20 إلى 18.
- **لا تعديلَ لفحصِ `validate-no-legacy-hosting`، ولا استثناء.** لم يُنقَل سجلُّ القياسِ الخامُ المؤرَّخُ 2026-12-30، والأساسُ من سجلِّ #190.

## الدليل (FACT، محلّيّاً على هذا الفرع)

| الأمر | النتيجة |
|---|---|
| `pnpm exec vitest run` في `services/audit` | 2 ملفّ · 31/31 |
| `pnpm exec vitest run` في `services/billing` | 10 ملفّات · 123/123 |
| `pnpm exec tsc --noEmit -p .` في `services/audit` و`services/billing` و`packages/contracts/billing` | 0 |
| `python3 scripts/checks/lib/edge_wiring_guard.py` | يمرّ |
| حالاتُ `gov-cases-edge-wiring.sh` وحدَها (في worktree) | 35/35، ومنها طفراتُ الحارسِ الأربعُ في الجدولِ التالي |

| الطفرة | الخدمة | ما يكتشفُها |
|---|---|---|
| M29 | audit | `[EW-PROT-ORDER]` |
| M30 | billing | `[EW-PROT-WIRING]` |
| M31 | — | `[EW-PROT-OPTIONAL]` |
| M32 | audit | `[EW-PROT-GAP-GROWTH]`: ‏19 > 18 |

- M32 يعملُ على audit بدلَ identity، لأنّ identity ليسَ في هذه الدفعة.
- طفراتُ الاختبارِ M1–M4 لكلِّ خدمةٍ في وصفِ #169 **لم تُعَد هنا (NOT RE-RUN)**. ملفّاتُ الاختبارِ منقولةٌ كما هي.
- **قرارُ المالك:** `docs/governance/OWNER_DECISION_R13-01_SERVICE_RATE_LIMITED.md` ما زالَ مفتوحاً، ولا يُدمجُ هذا الطلبُ قبلَه (BLOCKED_BY_OWNER).
