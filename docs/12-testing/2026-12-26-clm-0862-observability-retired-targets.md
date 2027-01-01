# 2026-12-26 — CLM-0862 — بيئاتُ الرصدِ المتقاعدةُ لا تُقلِع (OBS-L1)

**البند:** M6-18B · **الفرع:** `fix/obs-l1-retired-targets-fail-closed` (من `main` `98ab9d04`) · **المصدر:** ملاحظةُ المراجعِ OBS-L1 (الدورة الثامنة).

## المشكلة
`legacy-oregon-legacy.targets` موسومٌ RETIRED في التعليقِ وحدَه. `WASLA_OBS_ENVIRONMENT=legacy-oregon-legacy` يُقلِعُ ويجمعُ فورًا من 14 نطاقًا `*legacy-host.invalid` محذوفًا.

## التغيير
- سطرُ `status <active|retired>` في قواعدِ ملفِّ الأهداف (اختياريّ، والافتراضُ active؛ مرّةً واحدة؛ غيرُهما ⇒ خطأ).
- `loadTargets` (محمِّلُ المجمِّع) يرمي `environment … is retired` قبلَ أيِّ اتّصال؛ `readTargets` يقرأُ الملفَّ دونَ رفض (للحرّاسِ والاختبارات).
- `prometheus-entrypoint.sh` يرفضُ البدءَ لبيئةٍ متقاعدة؛ وضعُ `WASLA_OBS_RENDER_ONLY=1` (بلا شبكة) مسموح.
- `legacy-oregon-legacy.targets`: `status retired`. `legacy-singapore` بلا تغيير (قرارُ المالكِ D4).
- `validate-observability-targets.sh` القاعدة 8 وطفرتان جديدتان.

## النتيجة (2026-12-26، محلّيًّا)
- `config.test.ts` بنسخةِ vitest مستقلّة (`config.ts` يعتمدُ على وحداتِ Node وحدَها): 14/14، منها: `loadTargets(legacy-oregon-legacy)` يرمي `retired` و`fetch` لا يُستدعى.
- على `config.ts` وملفِّ الأهدافِ من `main` `98ab9d04`: 7 تفشل، منها اختبارُ القبول (لا يرمي).
- `tsc --noEmit --strict` على `config.ts` نظيف.
- `validate-observability-targets.sh`: ✓، والاختبارُ الذاتيّ 11/11 طفرة (منها «إسقاطُ status retired» و«entrypoint يتجاهلُ retired»).

## حدود
- لم يُشغَّل المجمِّعُ ولا Prometheus حيًّا؛ لم يُتّصَل بأيِّ نطاقِ LegacyHost.

## 138-L1 (الدورة التاسعة، CLM-0864) — 2026-12-26، محلّيًّا
- **المشكلة:** `scripts/ops/health/check-health.py` لا يقرأُ سطرَ `status`، فيحاولُ الاتّصالَ بالنطاقاتِ الأربعةَ عشرَ للبيئةِ المتقاعدة.
- **التغيير:** `load_targets()` يطبّقُ قاعدةَ `config.ts`؛ `retired` أو قيمةٌ مجهولة أو سطرٌ مكرّرٌ أو مشوّه ⇒ `SystemExit` قبلَ أيِّ `urlopen`. القاعدة 8 تشغّلُ `check-health.py` والمقابسُ و`getaddrinfo` محجوبة، مع طفرةِ «health probe ignores retired».
- `test_health_targets.py`: 17/17؛ منها `legacy-oregon-legacy` ⇒ `SystemExit` و`urlopen` (mock) لم يُستدعَ ولا مقبسٌ فُتح ولا تقريرٌ كُتب. بإزالةِ الرفضِ (`if False:`) ⇒ يفشل.
- `config.test.ts` (138-I2): اختبارُ الإقلاعِ يثبتُ ألّا `net.Socket.prototype.connect` ولا `dns.lookup`؛ 14/14، وباتّصالٍ مُدسوسٍ في `loadTargets` ⇒ يفشل.
- الحارس: ✓ و12/12 طفرة.
- القبول: `WASLA_OBS_ENVIRONMENT=legacy-oregon-legacy unshare -rn python3 scripts/ops/health/check-health.py` ⇒ رمزُ خروجٍ 1، رسالةُ `retired`، بلا تقرير.
