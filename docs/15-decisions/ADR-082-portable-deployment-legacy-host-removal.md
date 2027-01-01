# ADR-082: إزالةُ منصّةِ الاستضافةِ القديمةِ نهائيًّا، والنشرُ محايدٌ عن المزوِّد

**Status:** Accepted (engineering). لا يأذنُ بأيِّ نشرٍ ولا إنفاق.
**Date:** 2026-12-31
**Decider:** المالك، قرارُ **D-OWN-DEPLOY** (2026-12-31 07:35 +03): «نشر مرن لأي منصة: محلية أو عالمية أو خوادم منزلية»، و«ارجو ان ينتهي ذكر [المنصة القديمة] الى الابد».
**Supersedes:** [ADR-039](./ADR-039-render-experimental-compute.md)، و[ADR-073](./ADR-073-render-test-environment-only.md)، وكلُّ ما بُني عليهما من مسارِ نشرٍ إلى تلك المنصّة.
- **Superseded جزئيًّا (ما يخصُّ المنصّةَ وحدَه):**
  - [ADR-048](./ADR-048-app-access-path-static-sites-rewrites.md): يبقى مبدأُ «إعادةِ الكتابةِ من نفسِ المنشأ»، لكنَّ مكانَ الجدولِ صار `infra/edge/app-rewrites.json` وتقرؤه Caddy أو أيُّ حافّة.
  - [ADR-068](./ADR-068-observability-targets-per-environment.md): يبقى مبدأُ «ملفُّ أهدافٍ لكلِّ بيئة»، لكنَّ البيئاتِ صارت `production` و`retired` بمضيفاتٍ تحت `.invalid`.
  - [ADR-025](./ADR-025-marketplace-search-read-model.md): إشاراتُه إلى خطّةِ المنصّةِ وصفٌ تاريخيّ، ولا أثرَ تشغيليًّا لها. نصوصُها لا تُعدَّل لأنّها سجلٌّ تاريخيّ؛ وهذا الـADR يُعلنها **Superseded**.
**Related:** [ADR-079](./ADR-079-local-hosting-compose-bundle.md) · [ADR-068](./ADR-068-observability-targets-per-environment.md) · P1-DEPLOY-A · P1-DEPLOY-B · CLM-0910 · M6-20

## Context

- **المنصّةُ متوقّفةٌ فعلًا:** خرجت من الخطّةِ بقرارِ المالكِ في 2026-12-17 (CLM-0787)، وحُذف مسارُ النشرِ إليها.
- **ما بقيَ في المستودع:** جذرُ Terraform بمزوِّدِها، و`infra/<platform>/`، وأدواتُ تشغيلٍ تنادي واجهتَها، وحارسان خاصّان بها، وأهدافُ مراقبةٍ بمضيفاتِها، ومضيفاتٌ افتراضيّةٌ في حِزَمِ الاختبار.

## Decision

- **D1 — حذفُ الأصولِ النشطة:**
  - جذرُ Terraform الخاصُّ بالمنصّة (الموردُ والمزوِّدُ و`apps/` و`cron/` و`observability/`). يبقى الهيكلُ المحايدُ `infra/terraform/` الذي يحرسُه `validate-terraform-scaffold.sh`، بلا أيِّ مزوِّد.
  - مجلّدُ المنصّةِ في `infra/`.
  - ملفُّ الـblueprint في `services/observability/`.
  - أدواتُ `scripts/ops` و`scripts/deploy` و`scripts/m3-07-*` و`scripts/test-env/t2_local.py` التي لا تعملُ إلّا على واجهتِها.
  - حارسا إعدادِها ومصادرِ مضيفاتِها.
- **D2 — نقلُ ما هو محايد:** جدولُ بادئاتِ الحافّةِ صار `infra/edge/app-rewrites.json`، تقرؤه Caddy على أيِّ هدف، ويقرؤه الفحص 24.
- **D3 — لا مضيفَ مضمَّنًا:**
  - حِزَمُ golden-e2e وincident-ops وload-testing تأخذُ العناوينَ من `WASLA_SERVICE_URL_TEMPLATE`، ولا قيمةَ افتراضيّةَ لها، وتفشلُ مغلقةً.
  - أهدافُ المراقبةِ صارت `production` و`retired`، بمضيفاتٍ تحت `.invalid` المحجوزِ (RFC 2606) حتى يُختارَ خادم.
  - `validate-observability-targets.sh` يرفضُ **أيَّ** مضيفٍ في القالبِ والمُجمِّعِ والمسبار، لا مضيفَ مزوِّدٍ بعينِه.
- **D4 — حارسٌ يمنعُ العودة:**
  - `scripts/checks/validate-no-legacy-hosting.sh` في `verify.sh` يفحصُ كلَّ ملفٍّ متتبَّع.
  - قائمةُ السماحِ الصريحةُ `scripts/checks/lib/legacy-hosting-allowlist.txt` لمساراتِ التاريخِ وحدَها (أدلّةُ CI، وسجلّاتُ التقدّم، والـADR المقبولةُ القديمة، وسجلُّ الحوادث، والمراجعاتُ المؤرَّخة).
  - 10 طفراتٍ سلبيّة و3 ضوابطَ سلبيّةٍ تُثبتُ أنّ الفعلَ «render» (عرضُ الواجهةِ وتوليدُ القوالب) لا يُمَسّ.
- **D5 — السجلّات:**
  - M6-20 ⇒ Cancelled.
  - RISK-0066 وRISK-0068 وRISK-0069 ⇒ closed.
  - RISK-0077 (DEPLOY-LEGACY-01، high، المالك) يحملُ ما لا يُنفَّذ إلّا بيدِ المالك: إغلاقُ الحسابِ القديم، وتدويرُ كلِّ سرٍّ كان مضبوطًا عليه.

## Out of scope

- **الدخولُ إلى حسابِ المنصّةِ القديمةِ أو مناداةُ واجهتِها:** ممنوع. إغلاقُه عملُ المالك (RISK-0077).
- **تعديلُ السجلّاتِ التاريخيّة:** لا يُعدَّل نصُّها، وسؤالُ حذفِها مرفوعٌ إلى المالك.
- **البنيةُ المرنةُ نفسُها** (Compose مرجعيّ، وKubernetes بثلاثِ طبقات، ووظيفتا `deploy-compose-smoke` و`deploy-k8s-smoke`): هي P1-DEPLOY-A، في طلبٍ مستقلّ.
