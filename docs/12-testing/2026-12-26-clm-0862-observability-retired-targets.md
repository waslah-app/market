# 2026-12-26 — CLM-0862 — بيئاتُ الرصدِ المتقاعدةُ لا تُقلِع (OBS-L1)

**البند:** M6-18B · **الفرع:** `fix/obs-l1-retired-targets-fail-closed` (من `main` `98ab9d04`) · **المصدر:** ملاحظةُ المراجعِ OBS-L1 (الدورة الثامنة).

## المشكلة
`render-oregon-legacy.targets` موسومٌ RETIRED في التعليقِ وحدَه. `WASLA_OBS_ENVIRONMENT=render-oregon-legacy` يُقلِعُ ويجمعُ فورًا من 14 نطاقًا `*.onrender.com` محذوفًا.

## التغيير
- سطرُ `status <active|retired>` في قواعدِ ملفِّ الأهداف (اختياريّ، والافتراضُ active؛ مرّةً واحدة؛ غيرُهما ⇒ خطأ).
- `loadTargets` (محمِّلُ المجمِّع) يرمي `environment … is retired` قبلَ أيِّ اتّصال؛ `readTargets` يقرأُ الملفَّ دونَ رفض (للحرّاسِ والاختبارات).
- `prometheus-entrypoint.sh` يرفضُ البدءَ لبيئةٍ متقاعدة؛ وضعُ `WASLA_OBS_RENDER_ONLY=1` (بلا شبكة) مسموح.
- `render-oregon-legacy.targets`: `status retired`. `render-singapore` بلا تغيير (قرارُ المالكِ D4).
- `validate-observability-targets.sh` القاعدة 8 وطفرتان جديدتان.

## النتيجة (2026-12-26، محلّيًّا)
- `config.test.ts` بنسخةِ vitest مستقلّة (`config.ts` يعتمدُ على وحداتِ Node وحدَها): 14/14، منها: `loadTargets(render-oregon-legacy)` يرمي `retired` و`fetch` لا يُستدعى.
- على `config.ts` وملفِّ الأهدافِ من `main` `98ab9d04`: 7 تفشل، منها اختبارُ القبول (لا يرمي).
- `tsc --noEmit --strict` على `config.ts` نظيف.
- `validate-observability-targets.sh`: ✓، والاختبارُ الذاتيّ 11/11 طفرة (منها «إسقاطُ status retired» و«entrypoint يتجاهلُ retired»).

## حدود
- لم يُشغَّل المجمِّعُ ولا Prometheus حيًّا؛ لم يُتّصَل بأيِّ نطاقِ Render.
