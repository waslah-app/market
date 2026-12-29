# قواعد الأمان الإلزامية للكود — SECURITY RULES

> **Scope:** قواعد الأمان التي يجب أن يلتزم بها كل كود يُكتب في المستودع.
>
> **المرجع الأم:** القسم 48 (Security — قواعد إلزامية) و49 (حماية الفكرة والكود) و122-124 و144 من الدليل التنفيذي.
>
> **Last Updated:** 2026-08-19 · **Status:** Active · **Related Team:** Team 11 (Security / QA) + جميع الفرق

---

## 1. القواعد الإلزامية للكود

```text
- لا Secrets داخل Git.
- Production secrets خارج التطبيق.
- 2FA للمشرفين والمستخدمين ذوي الصلاحيات العالية.
- Protected Branches.
- Mandatory Merge Requests.
- SAST.
- Dependency Scanning.
- Container Scanning.
- Secret Scanning.
- Audit لكل عملية إدارية حساسة.
- Least Privilege.
- لا Production Access للمطورين بشكل افتراضي.
```

---

## 2. لا أسرار في الكود / الـLogs

### 2.1 لا Secrets في الكود

- لا توكنات، لا مفاتيح API، لا كلمات مرور، لا شهادات داخل الكود أو Git.
- Production secrets تُحقن عبر Environment variables / Vault / CI-protected variables.
- ملف `.env` محجوب في `.gitignore`؛ يُسمح فقط بـ`.env.example` بقيم وهمية.

### 2.1a لا اعتماداتٍ في وسائطِ العمليّات (CLM-0811)

- اعتمادُ قاعدةٍ أو رمزٌ أو كلمةُ مرورٍ لا يُمرَّرُ **وسيطاً** لعمليّةٍ (`env NAME=… cmd`، `--password …`): الوسائطُ تُقرأُ من `/proc/<pid>/cmdline` و`ps` لكلِّ مستخدمٍ محلّيّ. يُمرَّرُ عبرَ البيئةِ (`export` أو إسنادٌ بادئٌ) أو ملفٍّ بصلاحيّةِ `600`.
- يحرسُه `scripts/checks/validate-no-secret-argv.sh` على `scripts/**.sh` (حالاتُه في `scripts/checks/test-governance.sh`).

### 2.2 Logs ممنوع أن تحتوي

```text
OTP
Tokens
Full phone numbers
Identity numbers
Payment secrets
Full private messages
```

يتم **masking/redaction** إلزاميًا لكل ما سبق قبل كتابته في أي log.

---

## 3. بيانات المستخدم والمدفوعات

### 3.1 بيانات شديدة الحساسية

```text
Identity docs
Phone
Government identifiers
Location history
Payment metadata
Fraud evidence
Support evidence
```

يجب:

- تشفير البيانات المناسبة.
- عزل الصلاحيات.
- تسجيل الوصول (Access Audit).
- الاحتفاظ وفق سياسة (Retention).
- منع كشفها في logs.

### 3.2 التوكن والصلاحيات

- كل توكن/مفتاح له أقل صلاحيات ممكنة (Least Privilege).
- 2FA إلزامي للمشرفين والمستخدمين ذوي الصلاحيات العالية.
- لا Production Access افتراضي للمطورين — الوصول يُمنح عبر صلاحيات مُدارة ومسجلة.

### 3.3 المدفوعات

- **ممنوع خلط نوعين من الأموال:** Trip Settlement (مباشر بين الأطراف) منفصل عن Platform Billing/Invoices.
- اشتراكات المتاجر والمنصة تُدفع عبر بوابة دفع للمنصة مع طبقة Payment Abstraction.
- لا تمر أموال المنتج والتوصيل عبر Wallet/WASLA كوسيط للرحلة في الإصدار الأساسي.
- يُسجَّل إثبات الدفع والنزاع عند الحاجة.

---

## 4. رفع الملفات (File Upload Security)

```text
File type validation
Size limit
Malware scan where available
Private storage
Signed URLs
Access audit
Metadata stripping where necessary
```

- المستندات الحساسة لا تستخدم public URLs مباشرة.
- كل `MediaAsset` يملك: `id`, `owner_id`, `purpose`, `mime_type`, `size`, `storage_key`, `checksum`, `created_at`, `retention_policy`.

---

## 5. الاحتفاظ بالبيانات (Data Retention)

القيم النهائية يحددها Compliance/Legal حسب الدولة. لكن التصميم يجب أن يدعم Retention Policies لكل نوع:

```text
GPS
Messages
Audit Logs
Documents
Orders
Payments
Fraud evidence
```

لا يجوز تحويل قيم Retention النهائية إلى Hard-coded values قبل ADR أو Configuration policy.

---

## 6. حماية الفكرة والكود

المخاطر التي يُصمَّم النظام ضدها:

1. تسريب الفكرة قبل الإطلاق.
2. نسخ المنتج من المنافسين.
3. سرقة Source Code.
4. Insider Backdoor.
5. تسريب Secrets.
6. اختطاف حسابات GitLab.
7. Dependency compromise.
8. إساءة استخدام صلاحيات Admin.

الإجراءات المعتمدة:

```text
GitLab 2FA
Protected branches
MR approval
CODEOWNERS
Security review
Dependency pinning
SBOM
Secret scanning
Production access control
Audit logging
Backup
Incident response
```

---

## 7. مسار الحوادث (Incident Management)

كل Incident إنتاجي يمر بالحالات:

```text
Detected
Acknowledged
Contained
Resolved
Reviewed
Closed
```

يجب أن ينتج **Postmortem** للحوادث المهمة (Impact, Timeline, Root Cause, Contributing Factors, Detection, Response, Resolution, Why tests missed it, Preventive actions, Documentation updates).

> لا نبحث عن «شخص مذنب»، بل عن فشل العملية — إلا في حالة خرق أمني متعمد.

التفاصيل في [/SECURITY.md](../../SECURITY.md).

---

## 8. مسؤوليات فريق Security / QA

```text
Test strategy
Security standards
Threat model
SAST/DAST
Contract tests
E2E
Load tests
Abuse tests
Privacy tests
Release gates
```

فريق Security / QA (Team 11) مسؤول عن Release gates — لا يصل الكود إلى الإنتاج قبل اجتياز فحوصات الأمان.

---

## 9. الإبلاغ عن الثغرات

إذا اكتشفت ثغرة أمنية:

1. **لا** تفتح Issue عام.
2. أبلغ فريق Security / QA عبر القناة الخاصة المحددة داخليًا.
3. وثّق: الوصف، الخطوات، الأثر، الأصول المتأثرة.
4. لا تنشر الثغرة قبل إصلاحها والتقييم.

التفاصيل في [/SECURITY.md](../../SECURITY.md).

---

## 10. الروابط ذات الصلة

- [/SECURITY.md](../../SECURITY.md) — سياسة الأمان الكاملة والإبلاغ
- [ENGINEERING_DOCUMENTATION_LAW.md](ENGINEERING_DOCUMENTATION_LAW.md) — قانون التوثيق
- [DEFINITION_OF_DONE.md](DEFINITION_OF_DONE.md) — DoR/DoD (Security impact)
- [/docs/07-security/](../07-security/) — وثائق الأمان التفصيلية
- [/docs/14-runbooks/](../14-runbooks/) — Runbooks الحوادث
- [§11 اعتماديات الطرف الثالث](#11-اعتمادياتُ-الطرفِ-الثالثِ-وتدقيقُ-الثغرات) — تدقيقُ الثغراتِ وقبولُ الخطرِ المؤقّت
- [`RISK_REGISTER.md`](../07-security/RISK_REGISTER.md) — سجلُّ المخاطرِ والاستثناءاتِ (`M0-07`): كلُّ خطرٍ بمالكٍ ومهلةِ مراجعةٍ، محروسٌ بالفحصِ 10

---

## 11. اعتمادياتُ الطرفِ الثالثِ وتدقيقُ الثغرات

**القاعدة:** ما يُشحَن للمستخدمِ لا ثغرةَ معروفةً فيه، وما يبقى في أدواتِ التطويرِ لا يبقى **بلا تاريخِ انتهاء**.

**الحارسُ:** `scripts/checks/validate-dependency-audit.sh` — يجري في البوّابةِ (الفحصُ 9) وفي `pnpm verify`، وأبوابُه أربعةٌ:

1. `pnpm audit --prod` = **صفرُ ثغراتٍ**، ولا استثناءَ في هذا الباب.
2. كلُّ ثغرةٍ في الشجرةِ كاملةً (شاملةً أدواتِ التطوير) يجب أن يكون معرِّفُها `GHSA` مكتوباً في الكتلةِ أدناه **بمالكٍ وتاريخِ انتهاء**؛ وغيرُ المكتوبِ يُسقِط البوّابةَ، والمنقضيةُ مهلتُه يُسقِطها كذلك.
3. `packageManager` مثبَّتٌ بنسخةٍ صريحةٍ و`pnpm-lock.yaml` موجودٌ — بغيرِهما التدقيقُ خبرٌ عن آلةٍ لا عن مستودع.
4. كلُّ مفتاحٍ في `pnpm.overrides` مُبرَّرٌ في الكتلةِ أدناه — فالتثبيتُ القسريُّ يُغلق ثغرةً اليومَ ويُجمِّد نسخةً مثقوبةً غداً إن لم يُراجَع.

**متى يُقبَل الخطرُ مؤقّتاً؟** حين تكون الثغرةُ في أداةِ تطويرٍ لا تُشحَن، **ولا يُشغَّل** في المستودعِ المسارُ الذي تُستغلُّ منه (مثالٌ: خادمُ `vitest --ui`)، **ولا نسخةَ مُصلَحةً** متاحةً دون كسرٍ واسع. ويُكتب القبولُ بمالكٍ ومهلةٍ **لا تزيد على 90 يوماً**، ويُعاد النظرُ فيه عند انتهائها لا قبلَه ولا بعدَه.

**الكتلةُ المُعلَنة** — سطرٌ لكلِّ سجلٍّ، والحارسُ يقرأها حرفيّاً:

```text
# استثناءاتُ الثغرات: GHSA-… | expires:YYYY-MM-DD | owner:@من | السبب
# (تدقيقُ 2026-09-09 رصدَ ثلاثَ استشاراتٍ جديدةٍ نُشرت بعدَ تدقيقِ 2026-09-02: js-yaml أُغلقت بالرفعِ، وvitest قُبلت بمهلةٍ أدناه. وشجرةُ الإنتاجِ ما زالت صفراً.)
# تثبيتاتٌ قسريّةٌ: override:<الحزمة> | expires:YYYY-MM-DD | owner:@من | السبب
# (2026-12-06 · CLM-0707) override:vitest أُزيلَ من pnpm.overrides لا جُدِّد: سببُه (نطاقاتُ ^2.1.0 في 39 حزمةً) زالَ — كلُّ الحِزَمِ تُعلِنُ ^4.1.12 والحلُّ 4.1.12 قبلَه وبعدَه، وتغيُّرُ القفلِ محصورٌ في عمودِ specifier.
override:vite | expires:2027-03-05 | owner:@uxxxu | يضمن vite ≥ 6.4.3 (CVE-2026-53571 عاليةٌ · CVE-2026-53632 · CVE-2026-39365) — وهي اعتماديةٌ غيرُ مباشرةٍ تأتي مع vitest، فلا مالكَ لنسختِها في أيِّ package.json. **Renewal 2026-12-06 (CLM-0707 · M8-06):** previous expiry 2026-11-25 lapsed; re-measured 2026-12-06 (CLM-0707): still required — removing it alone re-introduces 8 vite advisories (GHSA-4w7w-66w2-5vf9 and 7 others) in the full tree.
override:esbuild | expires:2027-03-05 | owner:@uxxxu | يضمن esbuild ≥ 0.25.12 (GHSA-67mh-4wv8-2f99) في سلسلتَين: vitest>vite>esbuild، وdrizzle-kit>@esbuild-kit/*>esbuild@0.18.20 — و@esbuild-kit مهجورٌ وdrizzle-kit 0.31.10 أحدثُ المتاحِ، فلا مخرجَ إلّا التثبيتُ القسريّ. **Renewal 2026-12-06 (CLM-0707 · M8-06):** previous expiry 2026-11-25 lapsed; re-measured 2026-12-06 (CLM-0707): still required — removing it alone re-introduces GHSA-67mh-4wv8-2f99 via drizzle-kit>@esbuild-kit.
override:fast-uri@3 | expires:2027-03-05 | owner:@uxxxu | يرفع fast-uri إلى ^3.1.8 (كان ^3.1.6؛ رُفعَ 2026-09-30 · CLM-0414 لإغلاقِ GHSA-hrr3-gc8f-f4qj moderate، المُصلَحُ >=3.1.8 — وهي في شجرةِ الإنتاجِ فلا استثناءَ لها في البابِ 1) في سلسلةِ ajv 8.20.0 لإغلاقِ أربعِ ثغراتٍ (high) رُصدت 2026-09-02 في التدقيقِ: GHSA-5jgf-p345-68v8 · GHSA-f65p-4m7j-42xc · GHSA-fph4-wmhf-6fwf · GHSA-jqff-g426-hqxp — وهي اعتماديّةٌ غيرُ مباشرةٍ تأتي مع fastify 5.12.1، فلا مالكَ لنسختِها في أيِّ package.json، والخطَّانِ 3.x و4.x يتعايشانِ في الشجرةِ فيُثبَّتُ كلٌّ منهما على حِدةٍ لئلّا يُقحَمَ ajv على واجهةِ 4.x. · (2026-10-24 · CLM-0672 — إضافةٌ): صارَ ^3.1.9 (كان ^3.1.8) لإغلاقِ GHSA-w74x-v6f9-j3xg وGHSA-wjr9-j795-jxcr (moderate) وGHSA-xhq7-xmqj-769h وGHSA-333x-w4r6-6crp (low) المنشورةِ 2026-10-23، المُصلَحُ >=3.1.9 — ترقيعٌ فقط. **Renewal 2026-12-06 (CLM-0707 · M8-06):** previous expiry 2026-11-25 lapsed; re-measured 2026-12-06 (CLM-0707): a fresh resolution without it currently yields no advisory (the registry now resolves a patched version), so it is kept only as a floor against re-locking a vulnerable version; removal is reviewed under RISK-0004.
override:js-yaml@4 | expires:2027-03-05 | owner:@uxxxu | يرفع js-yaml إلى ^4.3.2 لإغلاقِ GHSA-2883-xcg3-v3hh (high: maxTotalMergeKeys لا يحدُّ استهلاكَ المعالجِ عندَ مصادرِ دمجٍ فارغةٍ) — وهي اعتماديّةٌ غيرُ مباشرةٍ تأتي مع json-schema-to-typescript وopenapi-typescript (@redocly/openapi-core)، فلا مالكَ لنسختِها في أيِّ package.json. والخطُّ 4.x وحدَه هو المُصابُ فيُثبَّتُ بمفتاحٍ مُقيَّدٍ بالنسخةِ الرئيسيّةِ. **Renewal 2026-12-06 (CLM-0707 · M8-06):** previous expiry 2026-11-25 lapsed; re-measured 2026-12-06 (CLM-0707): still required — removing it alone re-introduces GHSA-2883-xcg3-v3hh.
override:fast-uri@4 | expires:2027-03-05 | owner:@uxxxu | يرفع fast-uri إلى ^4.1.4 في سلسلةِ @fastify/ajv-compiler وfast-json-stringify لإغلاقِ الثغراتِ الأربعِ نفسِها — والحدُّ الأدنى المُصلَحُ لهذا الخطِّ 4.1.3 لا 3.1.6، فلا يُغني تثبيتٌ واحدٌ عن الآخر. (2026-09-30 · CLM-0414: صار ~4.1.5 لإغلاقِ GHSA-hrr3-gc8f-f4qj وGHSA-jvvf-x445-j334 moderate، المُصلَحُ >=4.1.5 — والقيدُ `~` لا `^` عمداً: `^4.1.5` يُحَلُّ إلى 4.2.1 وهي قفزةٌ ثانويّةٌ لم تُراجَع، فالدفعةُ الأمنيّةُ ترقيعٌ فقط.) (2026-10-24 · CLM-0672 — إضافةٌ): صارَ ~4.2.3 (كان ~4.1.5) لإغلاقِ الثغراتِ الأربعِ نفسِها (المُصلَحُ >=4.2.3) — **قفزةٌ ثانويّةٌ بقرارِ المالكِ 2026-10-24** لأنّه لا إصدارَ مُصلِحًا في 4.1.x (4.1.5 آخرُه)، بعدَ مراجعةِ فرقِ المصدرِ (الواجهةُ المُصدَّرةُ متطابقةٌ، إضافةُ `ipv6Zone?` الاختياريّةِ وحدَها في الأنواع) وتطابقِ اختباراتِ المستودعِ (5968 ناجحًا قبلُ وبعدُ)؛ ويبقى `~` لئلّا تُقبَلَ 4.3 بلا مراجعة. **Renewal 2026-12-06 (CLM-0707 · M8-06):** previous expiry 2026-11-25 lapsed; re-measured 2026-12-06 (CLM-0707): same as fast-uri@3 — kept as a floor; removal reviewed under RISK-0004.
override:brace-expansion@2 | expires:2027-03-05 | owner:@skyosv10-art | يرفع brace-expansion إلى ^2.1.7 لإغلاقِ GHSA-6j4f-fj2g-mc7p وGHSA-qhr7-859c-m2p7 (high · DoS) وGHSA-q2hr-2g5m-vwhr (moderate)، المُصلَحُ >=2.1.5/2.1.6/2.1.7 — وهي اعتماديّةٌ غيرُ مباشرةٍ لأداةِ تطويرٍ فقط: openapi-typescript@7.13.0 > @redocly/openapi-core@1.34.19 > minimatch@5.1.9 (يطلب ^2.0.1)، فلا مالكَ لنسختِها في أيِّ package.json. لكنّها **تُشحَن في الصورةِ** (RISK-0047) فيُسقِطُ trivy بوّابةَ الصورةِ بها. والتحقّقُ: توليدُ api-types.ts لستَّ عشرةَ حزمةَ عقدٍ بـ2.1.4 ثمّ بـ2.1.7 أعطى ملفّاتٍ متطابقةً بايتاً ببايت (CLM-0414). **Renewal 2026-12-06 (CLM-0707 · M8-06):** previous expiry 2026-11-25 lapsed; re-measured 2026-12-06 (CLM-0707): same as fast-uri@3 — kept as a floor; removal reviewed under RISK-0004.
override:ws@8 | expires:2027-03-05 | owner:@uxxxug | يرفع ws إلى ^8.23.0 لإغلاقِ GHSA-37g9-w4hg-h9qr (high · CVE-2026-140009، المُصلَحُ >=8.23.0) — اعتماديّةٌ غيرُ مباشرةٍ لـjsdom@25 (أداةُ اختبارٍ في التطبيقاتِ الثلاثة) لكنَّ Trivy يجدُها داخلَ صورةِ الحاوية فأسقطَت image-supply-chain على main (التشغيل 47377674877)؛ وقُفلُ 8.21.3 كانَ ثابتاً فلا يُصلِحُه إلا تثبيتٌ قسريٌّ أو ترقيةُ jsdom الرئيسيّة. أُضيفَ 2026-12-06 (CLM-0707 · M8-06) ويُراجَعُ تحتَ RISK-0004.
```

**كلُّ سجلٍّ في الكتلةِ أعلاه له خطرٌ مُسجَّلٌ** في [`RISK_REGISTER.md`](../07-security/RISK_REGISTER.md) (`M0-07`) بمالكٍ وتاريخِ مراجعةٍ **أسبقَ من `expires:`** — يقابلهما البابُ الثالثُ في `validate-risk-register.sh` صفّاً بصفٍّ، فلا استثناءَ هنا يمضي بلا خطرٍ يُراجَع هناك.

**إعادةُ التدقيقِ:** `pnpm audit` و`pnpm audit --prod` قبلَ كلِّ دفعٍ يمسُّ `package.json` أو `pnpm-lock.yaml`، ونتيجتُهما تُكتب في `TASK_LOG.md` رقماً لا وصفاً.

## 12. أسرارُ النسخِ الاحتياطيِّ: فحصُ الشكلِ بلا كشفِ القيمة (CLM-0737)

- قبلَ أيِّ اتّصالٍ بقاعدةِ الإنتاجِ يُفحَصُ شكلُ `SUPABASE_DB_URL` و`BACKUP_PASSPHRASE` بـ`scripts/ops/db-backup/check-secret-shape.py` وفقَ [`DB_BACKUP_SECRETS.md`](../14-runbooks/DB_BACKUP_SECRETS.md) §1.1، وتُذكَرُ كلُّ العيوبِ في تشغيلٍ واحد.
- لا يطبعُ الفحصُ الرابطَ ولا المستخدمَ ولا المضيفَ ولا كلمةَ المرورِ ولا العبارة، ويخفي كلمةَ المرورِ في سجلِّ Actions؛ يطبعُ أسماءَ القواعدِ والمنفذَ وفئةَ المضيفِ والمرجعَ العامَّ وحدَها.
- الحارسُ `scripts/checks/test-backup-secret-shape.sh` (الفحص 30 في `verify-governance.sh`) يُثبتُ القبولَ والرفضَ لكلِّ قاعدةٍ ويُسقِطُ أيَّ حالةٍ يظهرُ في مخرجاتِها جزءٌ من قيمةٍ اصطناعيّة. حذفُه أو تخفيفُه يحتاجُ قرارًا مكتوبًا.

---

## 12-أ. لا ادّعاءَ حمايةٍ لبيئةٍ غيرِ مسجَّلة (CLM-0891 · R10-ENV-DOC-01)

- لا يصفُ أيُّ تعليقٍ في سيرٍ بيئةً (`environment:`) بمراجعٍ إلزاميٍّ أو منعِ موافقةٍ ذاتيةٍ أو قصرٍ على فرعٍ ما لم تكن مسجَّلةً بتلك الحمايةِ في `infra/github/environments.json`؛ والبيئةُ غيرُ المسجَّلةِ يُكتبُ عنها «does not exist».
- السبب: GitHub يُنشئُ البيئةَ الغائبةَ بلا قواعدَ عندَ أوّلِ تشغيلٍ يُشيرُ إليها، فالادّعاءُ يُخفي أنّه لا حمايةَ.
- السجلُّ نتيجةُ `gh api repos/waslah-app/market/environments`؛ يُحدِّثُه المالكُ مع كلِّ تغييرٍ للبيئات (O-9).
- الفاحص: `scripts/checks/validate-environment-claims.py` (في `verify`).

## 13. صورُ الحاوياتِ في أوامرِ docker: بالبصمةِ لا بالوسم (CLM-0835)

- كلُّ `docker run|pull|create` لصورةِ PostgreSQL في `.github/workflows/` و`scripts/**/*.sh` يُسمّي الصورةَ `postgres:<tag>@sha256:<digest>`؛ الوسمُ وحدَه أو الاسمُ المجرّدُ (`latest`) ممنوع، ولكلِّ وسمٍ بصمةٌ واحدةٌ في الـworkflows والسكربتات و`infra/local/compose.yaml`.
- الحارس: `scripts/checks/validate-container-image-pins.py`، واختباراتُه `scripts/checks/test_validate_container_image_pins.py`، ويعملانِ في وظيفةِ `verify` المطلوبة. حاوياتُ الخدمةِ (`image:`) يحرسُها `tools/doc-gate/action-pins.mjs`.
- السبب: فشلُ تحقّقِ الاستعادةِ في 2026-12-16 (التشغيل 49899259476) عندَ سحبِ `postgres:17` بالوسم. الأدلّة: `docs/12-testing/2026-12-22-clm-0835-postgres-image-digest.md`.
- خارجَ النطاقِ (معلَن): الصورةُ الممرَّرةُ عبرَ متغيّرِ shell. تحديثُ البصمةِ يكونُ بطلبٍ مراجَعٍ فقط.

---

## 14. التنزيلاتُ في السيور: لا ملفَّ بلا فحصِ بصمةٍ أو توقيع (CLM-0884 · CLM-0885 · CLM-0886 · CLM-0887)

- **ما يُعدُّ تنزيلاً** في كتلِ `run:` تحتَ `.github/`:
  - `curl -o/--output/-O`؛
  - `curl` أو `wget` مع `>` أو `>>` أو `&>` أو `| tee [-a]` أو `| sudo tee`؛
  - أيُّ `wget`؛
  - `Invoke-WebRequest -OutFile`.
- **الشرط:** يتبعُه، في الكتلةِ نفسِها، سطرٌ يذكرُ الملفَّ نفسَه **كلمةً كاملة** مع `sha256sum -c` أو `Get-FileHash` أو `gpg --verify`.
- **سطرُ التحقّقِ لا يُحتسَبُ (CLM-0886)** إن:
  - احتوى `||` أيّاً كان ما بعدَه، أو `&&` في أيِّ موضع (CLM-0887): `sha256sum -c … && exit 0` يتخطّى الفشل، و`[ "$X" ] && sha256sum -c …` قد يتخطّى التحقّق؛
  - أو انتهى بـ`; true` أو بـ`&`؛
  - أو كان منفيّاً (`if ! …` أو `! …`)؛
  - أو سبقَه في الكتلةِ `set +e` أو `set +o errexit` دونَ `set -e` بعدَه.
  - ملاحظة: `if ! sha256sum -c …; then exit 1; fi` صحيحٌ في الـshell لكنّه مرفوضٌ عمداً. اكتبِ التحقّقَ سطراً عادياً، فـbash الافتراضيُّ يعملُ بـ`-e`.
- **الاستعمالُ قبلَ التحقّقِ فشل (CLM-0886):** تشغيلُ الملفِّ بمسارِه (`./tool` أو `$RUNNER_TEMP/tool`)، أو `bash|sh|source|. FILE`، أو `chmod +x`، أو `tar`، أو `unzip`، أو `Expand-Archive`، أو `install`. ويشملُ ذلك سطرَ التنزيلِ نفسَه بعدَ `&&` أو `;`، وما يسبقُ التحقّقَ في سطرِه.
- **مرفوضٌ دائماً:**
  - تمريرُ التنزيلِ إلى مفسِّرٍ أو أداةِ فكّ: sh وbash وzsh وdash وksh وperl وruby وphp وpython وnode وbun وdeno وpwsh وgpg وtar و`eval` و`"$SHELL"` و`source` و`.` وash؛ مباشرةً، أو عبرَ `busybox` (CLM-0887)، أو بمسارٍ مطلق (`| /bin/bash`)، أو عبرَ `env` أو `sudo [-u USER]` أو `xargs … sh` (CLM-0886)؛
  - التنزيلُ داخلَ `<( )` أو `$( )` أو علاماتِ backtick (CLM-0886)؛
  - بصمةٌ مولَّدةٌ من الملفِّ نفسِه في الكتلةِ نفسِها (`sha256sum FILE > X`).
- **الاستثناء:** `-o /dev/null` و`> /dev/null` و`| tee /dev/null`، أو تعليقُ `# download-hash-exempt: <سبب>` بسببٍ لا يقلُّ عن 10 أحرف، ويُطبَعُ في السجلّ.
- **الحارس:** `scripts/checks/download-hash-check.py` (`--self-test` ثمّ الشجرة) في وظيفةِ `verify`. الأدلّة: `docs/12-testing/2026-12-29-clm-0884-download-hash-check.md`.
- **حدودٌ معلنة (غيرُ مغطّاة):**
  - `gh release download` و`actions/download-artifact`، والتنزيلُ بـpython أو node أو أيِّ لغةٍ أخرى.
  - `scripts/` لا تُفحَص، ولا أيُّ سكربتٍ يستدعيه السير. `pgdg-apt.sh` يفحصُ مفتاحَه بالبصمة (CLM-0883).
  - `gpg --verify` يُقبَلُ تحقّقاً، لكنّ الحارسَ لا يُثبتُ أنّ مفتاحَ التوقيعِ مثبّت.
  - مصدرُ البصمةِ المتوقَّعةِ لا يُفحَص: بصمةٌ منسوخةٌ من خادمِ الملفِّ نفسِه تمرّ. هذا بندُ مراجعة.
  - الحارسُ فحصٌ نصّيّ، لا محلّلُ shell. تجاوزاتٌ معروفةٌ تمرّ (الجولة 9ج): اسمُ الأمرِ في متغيّر (`C=curl; $C -o f`)، و`curl -K config`، والتحقّقُ داخلَ دالّةٍ لا تُستدعى، ونسخُ الملفِّ إلى مسارٍ آخرَ ثمّ تشغيلُه.
  - الجولة 9د (CLM-0887) آخرُ جولةِ ترقيع: أيُّ تجاوزٍ يُكتشَفُ بعدَها يُوثَّقُ هنا وفي رأسِ الملفِّ قيداً معروفاً مع حالةِ اختبارٍ ثابتة، ولا يُطارَدُ بقاعدةٍ جديدة.

## 15. خطواتُ التثبيتِ في السيور: بلا أسرار (CLM-0888 · SC-INST-01)

- أيُّ اسمٍ في `env:` السيرِ أو الوظيفةِ قيمتُه `secrets.*` يُعادُ تعريفُه `""` في `env:` كلِّ خطوةِ تثبيت: `actions/setup-*`، و`npm|pnpm|yarn|bun install|ci|add`، و`corepack`، و`npx`، و`pip install`، و`apt-get install`، و`gem|cargo|go install`. ولا تُضيفُ خطوةُ التثبيتِ سرّاً خاصّاً بها.
- السبب: هذه الخطواتُ تشغّلُ شيفرةَ طرفٍ ثالث، و`env:` الوظيفةِ يُورَّثُ لكلِّ خطوة.
- **الحالة: PARTIAL MITIGATION — لا يُغلقُ خطرَ سلسلةِ التوريد.** يُزيلُ الأسرارَ من `env:` خطواتِ التثبيتِ فقط. يبقى مساران مفتوحان (SC-INST-02، HIGH، OPEN):
  1. شيفرةٌ تعملُ أثناءَ التثبيتِ تستطيعُ قراءةَ الأسرارِ من ذاكرةِ `Runner.Worker` بـ`sudo` (أسلوبُ tj-actions، CVE-2025-30066: https://github.com/tj-actions/changed-files/security/advisories/GHSA-mw4p-6x4p-x5m5).
  2. شيفرةٌ تُزرَعُ في `node_modules` أثناءَ التثبيت ثمّ تعملُ في الخطوةِ التي تحملُ السرّ: `db-backup.yml` (خطوةُ `Snapshot dump …`، قربَ السطر 207، `BACKUP_SOURCE_DB_URL`) تشغّلُ `scripts/ops/risk-0056/snapshot-dump.mjs`، وهو يحمّلُ `require("pg")` من `node_modules` (FACT).
- خياراتُ SC-INST-02 (قرارٌ لاحق، لا يُنفَّذُ شيءٌ منها في CLM-0888): التثبيتُ في job بلا أسرار؛ أو `--ignore-scripts` حيث تسمحُ الاعتماديات؛ أو تقليلُ شيفرةِ الطرفِ الثالثِ في jobs أسرارِ الإنتاج؛ أو مراقبةُ الخروجِ الشبكيّ (harden-runner).
- الفاحص: `scripts/checks/validate-install-steps-no-secrets.py` (في `verify`). حدودُه في رأسِ الملفّ: التثبيتُ المخفيُّ داخلَ سكربتٍ لا يُكشَف، فالتثبيتُ يبقى سطراً ظاهراً في `run:`.
