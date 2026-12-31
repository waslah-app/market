# 2026-12-30 — CLM-0893 — سجلُّ حمايةِ نقاطِ الدخول تحت الحارس 29

> **Work Item:** M1-08 (حالته لا تتغيّر) · **Base:** `sec/edge-session-rate-limit` (CLM-0892) · **Change-Type:** gates

## المشكلة (FACT)

قبل هذا التغيير، كان الحارس 29 يتحقّق فقط من أن مدخل customer-bot يبني عبر `buildAppWithEdge` وأن قوائم السماح صالحة. **لم يكن** شيء يمنع ما يلي:

- خدمة جديدة تستمع دون أي حد.
- عودة المحدِّد اختياريًا في `createChannelEdge`.
- ادعاء الحماية لمجرد ورود اسم في ملف.

## التغيير

- **`docs/07-security/EDGE_PROTECTION_LEDGER.json`** يسجّل 22 جذرًا:
  - 17 خدمة.
  - core-bridge وobservability وbot-runtime.
  - ملفا `edge.ts` للبوتَين.
  - الحالات: 20 `gap` و2 `protected`.
- **`edge_wiring_guard.py`** يضيف رموز `EW-PROT-*` (الجدول في ENTRY_POINT_PROTECTION_POLICY §6). سقف الحالات `gap` = 20.
- **`gov-cases-edge-wiring.sh`** يضيف الطفرات M7 إلى M14.
- **`docs/02-architecture/ENTRY_POINT_PROTECTION_POLICY.md`** (Proposed) يضع سياسة لكل فئة.

## الأدلة

| الفحص | النتيجة |
|---|---|
| `bash scripts/checks/validate-edge-wiring.sh` على الشجرة النظيفة | PASS، ومعه 12 تأكيدًا |
| M7: خدمة جديدة غير مدرجة | `[EW-PROT-UNLISTED]` |
| M8: الاسم في الملف خارج وسائط النداء | `[EW-PROT-WIRING]` |
| M9: `preVerifyRateLimiter: undefined` | `[EW-PROT-OPTOUT]` |
| M10: دليل بلا `toBe(429)` | `[EW-PROT-EVIDENCE]` |
| M11: استثناء بلا قرار | `[EW-PROT-EXEMPT]` |
| M12: gap فوق السقف | `[EW-PROT-GAP-GROWTH]` |
| M13: محدِّد اختياري في الحزمة | `[EW-PROT-OPTIONAL]` |
| M14: جذر ميّت في السجلّ | `[EW-PROT-STALE]` |
| M1 إلى M6 (السابقة) | لم تتغيّر، وكلها ترفض |

## حدود معلنة

- **تصحيح (CLM-0894):** تصنيف تركيب حدّ السائق `protected` في هذه الدفعة كان خطأ في السجلّ، لأن مدخل العملية لا يُطلقه. صحّحه CLM-0894: الجذر صار مدخل العملية، والسطح صار `gap`. انظر `2026-12-30-clm-0894-ledger-entry-discovery.md`.
- **NOT VERIFIED:** الحارس لا يثبت أن كل مسار داخل الإطار يمرّ بالمحدِّد. هذا يقع على اختبار الدليل.
- **FACT:** العدّ في ذاكرة النسخة (CLM-0892). العدّ في نسخ متعددة مفتوح، والقرار للمالك.
