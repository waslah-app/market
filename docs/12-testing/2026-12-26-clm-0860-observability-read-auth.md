# 2026-12-26 — CLM-0860 — مسارات القراءة في مجمِّعِ الرصد (134-M1)

**البند:** M2-08 · **الفرع:** `fix/134-m1-observability-read-auth` (فوق `fix/r5-s2-observability-bind`، market#134) · **المصدر:** نتيجةُ المراجعِ 134-M1 (الدورة السادسة).

## المشكلة
رمزُ `OTLP_INGEST_TOKEN` كان يحمي `POST /v1/traces` وحدَه؛ مساراتُ `GET` (`/` و`/metrics` و`/api/v1/traces|targets|alerts`) بلا مصادقة مع CORS `*`، فربطٌ شبكيٌّ يكشفُ الآثار.

## ما يُختبَر
`services/observability/src/__tests__/ingest.test.ts` (17 اختبارًا؛ 6 جديدة):

- `readAllowed`: بلا رمزٍ ⇒ مفتوح؛ برمزٍ ⇒ `GET /healthz` وOPTIONS وحدَهما بلا رمز؛ كلُّ مسارٍ آخرَ يرفضُ الغيابَ والرمزَ الخاطئ ويقبلُ الصحيح.
- خادمُ HTTP حقيقيّ بإعدادِ `OBS_BIND_HOST=0.0.0.0` ورمز، يمرُّ بـ`guardRead` نفسِها التي يستدعيها `index.ts`: `GET /api/v1/traces` بلا Authorization ⇒ 401 مع `WWW-Authenticate: Bearer` ولا يحملُ الردُّ بياناتِ آثار؛ `/` و`/metrics` و`/api/v1/targets` و`/api/v1/alerts` ⇒ 401؛ رمزٌ خاطئ ⇒ 401؛ الصحيح ⇒ 200؛ `/healthz` ⇒ 200.

## النتيجة (2026-12-26، محلّيًّا)
- `vitest run` على `ingest.test.ts` بنسخةِ vitest مستقلّة (`ingest.ts` يعتمدُ على وحداتِ Node وحدَها): 17/17. `tsc --noEmit --strict` على `ingest.ts` نظيف.
- طفرةٌ: `guardRead` تعيدُ `true` دائمًا ⇒ 3 اختباراتِ HTTP تفشل. الاختبارُ يكشفُ غيابَ الحارس.

## حدود
- خادمُ الاختبارِ يستمعُ على loopback؛ إعدادُ الحارسِ هو إعدادُ `0.0.0.0`. لا إقلاعَ حيًّا لـ`index.ts` (المُكشِطُ يخاطبُ مضيفي الأهدافِ الحقيقيّين).
- لوحةُ `/` من متصفّحٍ لا ترسلُ Bearer تلقائيًّا: مع الربطِ الشبكيِّ تُقرأُ بـcurl أو نفقِ SSH.
