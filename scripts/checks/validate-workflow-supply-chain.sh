#!/usr/bin/env bash
# validate-workflow-supply-chain.sh — كلُّ سيرِ عملٍ يجري في هذا المستودعِ مُعلَنٌ ومُثبَّتٌ وأقلُّ صلاحيّةً.
#
#   bash scripts/checks/validate-workflow-supply-chain.sh [ROOT]
#
# ── لماذا وُجدَ هذا الحارسُ (M0-31) ─────────────────────────────────────────
# العطبُ مقيسٌ لا متوقَّعٌ. في 2026-09-13 أُضيفَ إلى `main` بالالتزامِ `2d604c4`
# ملفُّ `.github/workflows/gemini-review.yml`: يجري على **كلِّ** طلبِ دمجٍ،
# ويمنحُ `pull-requests: write`، ويُمرِّرُ السرَّ الوحيدَ في المستودعِ
# (`GEMINI_API_KEY` — مقيسٌ: `total_count: 1`) إلى فعلٍ **خارجيٍّ** مربوطٍ
# بوسمٍ **متحرِّكٍ** `sshnaidm/gemini-code-review-action@v2` (مقيسٌ: مستودعٌ
# عامٌّ بستِّ نجماتٍ · الوسمُ يشيرُ إلى `ecc2434`). ومَن يملكُ تحريكَ الوسمِ
# يملكُ تشغيلَ شفرتِه بذلكَ السرِّ وبصلاحيّةِ الكتابةِ على كلِّ طلبِ دمجٍ.
#
# وحرّاسُ CI القائمةُ **لم تَرَ ذلكَ إطلاقاً**، لا لأنّها أخفقت بل لأنّ نطاقَها
# مكتوبٌ ملفَّينِ بعينِهما: `validate-ci-mandatory.sh` يقرأ `.gitlab-ci.yml` و
# `.github/workflows/ci.yml` (السطرانِ 52–53 فيه)، و`validate-merge-blocking.sh`
# يقارنُ السياقاتِ الواحدَ والثلاثينَ بوظائفِ `ci.yml` وحدَها. فالمقيسُ يومَ
# كتابةِ هذا الحارسِ: **ثلاثةُ سيرِ عملٍ في الشجرةِ · واحدٌ محروسٌ**. أي أنّ
# إضافةَ سيرِ عملٍ جديدٍ — بأيِّ فعلٍ وأيِّ صلاحيّةٍ وأيِّ سرٍّ — كانت تمرُّ
# **بلا حارسٍ ولا إعلانٍ ولا أثرٍ في أيِّ بوّابةٍ**.
#
# «حارسٌ يطمئنُّ عندَ الغيابِ أسوأُ من لا حارسٍ»: بوّابةٌ تقولُ «CI مانعٌ في
# إعدادِه» وهي لا ترى إلّا ملفّاً واحداً من ثلاثةٍ تصفُ الواقعَ وصفاً ناقصاً.
#
# ── المنعُ أصلٌ لا استثناءٌ ─────────────────────────────────────────────────
# الجردُ أدناه هو **مصدرُ الحقيقةِ الوحيدُ**: ملفٌّ في `.github/workflows/`
# غيرُ مُعلَنٍ فيه ⇒ رفضٌ. وإعلانٌ بلا ملفٍّ ⇒ رفضٌ أيضاً (لا إعلانَ يتيماً
# يُجمِّلُ الجردَ). فإضافةُ سيرِ عملٍ صارت **فعلاً مقصوداً** يُكتَبُ فيه الغرضُ
# والسرُّ والصلاحيّةُ، لا ملفّاً يهبطُ في الشجرةِ بلا أثرٍ.
#
# ولا يُستثنى ملفٌّ بالاسمِ من أبوابِ التثبيتِ والصلاحيّةِ — الجردُ يُعلِنُ
# الخصائصَ ويُقاسُ عليها، ولا يُعفي أحداً منها.
#
# المرجع: docs/00-rules/VERIFY_COMMAND.md · ADR-023 · اللوحة M0-31 · CLM-0152
set -uo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
WF_DIR="$ROOT/.github/workflows"

# ── الجردُ المُعلَنُ ───────────────────────────────────────────────────────
# الصيغةُ: <الملفُّ>|<secrets=yes|no>|<write=yes|no>|<الغرضُ والمسؤوليّةُ>
# secrets: هل يُمرَّرُ إليه سرٌّ من المستودعِ؟   write: هل يُمنَحُ صلاحيّةَ كتابةٍ؟
# والبابُ 6 يقيسُ الملفَّ ويُطابِقُه بهذينِ العلَمينِ **في الاتّجاهَينِ**:
# استخدامٌ غيرُ مُعلَنٍ رفضٌ (تسلُّلُ صلاحيّةٍ)، وإعلانٌ غيرُ مستخدَمٍ رفضٌ
# (صلاحيّةٌ مُعلَنةٌ بلا حاجةٍ تُطبِّعُ التوسيعَ).
DECLARED=(
  "ci.yml|no|yes|خطُّ CI المانعُ — الوظائفُ الواحدةُ والثلاثونَ المُلزِمةُ (MERGE_BLOCKING.json · ADR-023). وظيفةُ image-supply-chain تملكُ id-token: write و attestations: write لإثباتِ أصلِ البناءِ (M6-19C · ADR-056)."
  "baseline-measure.yml|no|no|#101 · CLM-0841 · M0-08: قياسُ عدّاداتِ BASELINE الحركيّةِ على مُشغِّلٍ حقيقيٍّ — workflow_dispatch فقط، يُشغِّلُ scripts/verify.sh كاملاً ويرفعُ سجلَّه ومُخرَجَ scripts/baseline.sh --log أثراً لثلاثينَ يوماً، ولا يلتزمُ شيئاً ولا يكتبُ ولا يأخذُ سرّاً، وليسَ فحصاً مطلوباً. verify.sh الفاشلُ يُفشِلُ التشغيلَ بعدَ رفعِ الأثر. contents: read وpull-requests: read وgithub.token للقراءةِ كوظيفةِ verify في ci.yml (CLM-0843). السجلُّ يُكتبُ في docs/12-testing/baseline-sources/ ويُفحصُ الأثرُ بـvalidate-baseline.sh كما هو (CLM-0845)."
  "core-pin-freshness.yml|no|no|CLM-0735: تشغيلٌ يوميٌّ (+يدويّ) يقرأُ WASLA_CORE_SHA من ci.yml ويُفشِلُ إن تغيّرَ سطحُ عقودِ CORE العامِّ بعدَ التثبيت (scripts/ci/core-e2e/pin-fresh.sh) — يكشفُ الانجرافَ يومَ دمجِه في CORE لا في طلبِ دمجٍ لاحقٍ لـMarket. بلا سرّ؛ contents: read."
  "roadmap.yml|no|no|طرافةُ ROADMAP.md مع كلِّ دفعةٍ — مستقلٌّ عن خطِّ CI بقصدٍ."
  "db-backup.yml|yes|yes|نسخٌ احتياطيٌّ مجدولٌ لقاعدةِ بياناتِ Supabase — كلَّ 6 ساعاتٍ + تشغيلٌ يدويٌّ. تخفيفُ RISK-0055 (CLM-0405 · M6-18B). سرّانِ: SUPABASE_DB_URL وBACKUP_PASSPHRASE. صلاحيّةُ المستودعِ contents: read فقط. لا يجري على طلباتِ الدمجِ — schedule وworkflow_dispatch. CLM-0415: كتابةٌ واحدةٌ فقط — issues: write في وظيفةِ التنبيهِ عندَ الفشلِ (§24-E)، بلا سرٍّ فيها؛ ويُستدعى بـworkflow_call من سيرِ ترحيلِ RISK-0056. CLM-0875 (قرارُ المالكِ D-1): لا يرفعُ أثراً — يُثبِتُ السلسلةَ (تفريغٌ ← تشفيرٌ ← فكٌّ ← استعادةٌ ← مقارنةٌ) ولا يحتفظُ بنسخة."
  "db-backup-proof.yml|yes|no|برهانُ بوّابةِ النسخِ الاحتياطيِّ على قاعدةِ الاختبارِ وحدَها (CLM-0415): SUPABASE_TEST_DB_URL فقط، وعبارةُ تشفيرٍ للبرهانِ ليست سرّاً. يجري على push إلى فرعِ CLM-0415 وحدَهُ. contents: read."
  "risk-0056-apply.yml|yes|yes|§24-A · CLM-0420: تطبيقُ مخطّطاتِ RISK-0056 على الإنتاجِ — workflow_dispatch فقط، وconfirm_sha كاملٌ وsha256 للبيان، ونسخةٌ فاشلةٌ-مُغلَقاً في needs (db-backup.yml، احتفاظ 90 يوماً)، ووظيفةُ التطبيقِ في Environment production-migration (مراجِعٌ مطلوبٌ، main فقط) بسرِّها PRODUCTION_MIGRATION_DB_URL. كتابةٌ واحدةٌ: issues: write لتنبيهِ فشلِ النسخ. لم يُشغَّل على الإنتاج. CLM-0875: وضعُ apply مرفوضٌ في guard ما دامت نسخةُ ما قبلَ الترحيلِ غيرَ محفوظة؛ preflight بلا تغيير."
  "dr-restore-drill.yml|yes|yes|M6-18B · CLM-0430: تدريبُ استعادةٍ دوريٌّ (أسبوعيٌّ + يدويٌّ + دفعُ فرعِهِ) من **الأثرِ المحفوظِ** الذي رفعَهُ db-backup.yml — تحقُّقٌ من البيانِ وsha256 ثمَّ فكُّ تشفيرٍ واستعادةٌ في postgres:17 معزولٍ ومقارنةٌ، وقياسُ RPO من سجلِّ التشغيلاتِ الفعليِّ. سرُّهُ الوحيدُ BACKUP_PASSPHRASE، ولا يتّصلُ بالإنتاجِ. لا كتابةَ: contents: read و actions: read. CLM-0720: كتابةٌ واحدةٌ — issues: write في وظيفةِ تنبيهِ الإخفاقِ وحدَها بلا سرٍّ، والمرحلتانِ 6 (مجاميعُ تحقّقِ المحتوى لكلِّ جدولٍ من ملفِّ السلامةِ المشفّرِ) و7 (حدُّ زمنِ الاستعادةِ 30 دقيقةً)."
  "dr-isolated-restore-proof.yml|no|no|M6-18B · CLM-0720: برهانُ آليّةِ النسخِ والاستعادةِ في بيئةِ اختبارٍ معزولةٍ — postgres:17 مؤقّتٌ في المُشغِّلِ بمخطّطِ Market الحقيقيِّ وبياناتٍ اصطناعيّةٍ، وعبارةُ تشفيرٍ تُولَّدُ في الوظيفةِ وتموتُ معها، ثمَّ backup.sh وrestore-drill.sh نفساهما ومقارنةُ الصفوفِ ومجاميعِ المحتوى والمخطّطِ وقياسُ الزمنِ وأربعةُ ضوابطَ سلبيّةٍ. بلا سرٍّ ولا اتّصالٍ خارجَ المُشغِّلِ. لا كتابةَ: contents: read. pull_request على مساراتِ النسخِ وجدولٌ أسبوعيٌّ ويدويٌّ."
  "dr-replacement-restore.yml|yes|no|M6-18B · CLM-0436: السيناريو 2 (قاعدةٌ غيرُ متاحةٍ) على postgres:17 مؤقّتٍ في المُشغِّلِ بلا سرٍّ، واستعادةٌ كاملةٌ **للأثرِ المحفوظِ** من db-backup.yml إلى مشروعِ Supabase البديلِ pvyuhjadrygqqdoczmnd وحدَهُ (guard-replacement.py يرفضُ غيرَهُ) ثمَّ فحصُ خدمةٍ عليهِ. سرّاهُ BACKUP_PASSPHRASE وDR_REPLACEMENT_DB_URL، ولا يتّصلُ بالإنتاجِ ولا بـRender. لا كتابةَ: contents: read و actions: read. workflow_dispatch ودفعُ فرعِهِ."
  "risk-0060-plaintext-probe.yml|yes|no|RISK-0060 · CLM-0512: قياسُ رفضِ الاتصالِ غيرِ المشفَّرِ ضدَّ قاعدةِ الإنتاجِ — workflow_dispatch فقط، main فقط، confirm_sha كاملٌ. يقرأُ السرَّ القائمَ SUPABASE_DB_URL (لا سرَّ جديدٍ)، يطبعُ المرجعَ والمضيفَ وحدَهما ويرفضُ غيرَ ppixaauyqoykrogwdxtv؛ المسبارُ A: sslmode=disable يجبُ أن يُرفَضَ برسالةِ SSL-required (نجاحُ الاتصالِ إخفاقٌ)، والمسبارُ B: sslmode=require ضابطٌ ناجحٌ. select 1 وحدَها — لا كتابةَ ولا استعلامَ غيرِها؛ أثرُ JSON بلا سرٍّ ولا عنوانِ اتصالٍ. لا كتابةَ على المستودعِ: contents: read."
  "risk-0056-apply-proof.yml|yes|yes|برهانُ risk-0056-apply.yml (CLM-0420) على قاعدةِ الاختبارِ وPostgreSQL 17 نظيفٍ وحدَهما — SUPABASE_TEST_DB_URL وBACKUP_PASSPHRASE؛ كتابةٌ واحدةٌ: issues: write المورَّثةُ لـdb-backup.yml المُنادى. يعمل على دفعِ فرعِهِ فقط."
  "merged-branch-cleanup.yml|no|yes|M0-52 · CLM-0467 · ADR-061: الدمجُ يُغلِقُ الدورة — عندَ إغلاقِ طلبِ دمجٍ مدموجٍ يحذفُ فرعَهُ إن بقيَ (إلّا ما في BRANCH_EVIDENCE.md بسببٍ مكتوبٍ) ويتحقّقُ من الحذفِ، ثمَّ يُشغِّلُ الفحصَ 27؛ ومسحٌ يوميٌّ وتشغيلٌ يدويٌّ. بلا سرٍّ؛ كتابةٌ واحدةٌ: contents: write لحذفِ المراجعِ فقط. لا يُخرِجُ شفرةَ طلبِ الدمجِ ولا يُنفِّذُها (يُخرِجُ main)."
  "risk-0067-l1-isolated-load.yml|no|no|RISK-0067 · CLM-0546 · M6-18B: الطبقةُ L1 من مصفوفةِ الاكتمالِ §5 — اختبارُ حِملٍ معزولٌ بلا سرٍّ ولا كتابةٍ ولا أيِّ مساسٍ بالإنتاجِ أو DR أو Render أو Supabase. حاويةُ postgres:17 محليّةٌ في المُشغِّلِ فقط، مضبوطةٌ على max_connections=40 (محاكاةُ 40 فتحةِ Supavisor)؛ يُشغِّلُ 17 خدمةَ DB حقيقيّةً من src/http/server.ts بمسابحِها المُسلَّمةِ (withPgPoolDefaults · max افتراضيّ 2)، وحملٌ متدرّجٌ 10←50←100←200 لكلِّ خطوةٍ 60 ث؛ القياس: pg_stat_activity الذروة (يجبُ ≤ 34 = 17×2) · 53300 · 5xx · مهلات · p95 (SLO ≤ 500 ms) · التعافي بعدَ pg_terminate_backend. يفشلُ مغلقًا. لا يُثبِتُ سلوكَ Supavisor (EMAXCONNSESSION) — ذاكَ L2/حملٌ حيّ بقرارِ مالك. contents: read. workflow_dispatch + pull_request على فرعِهِ."
  "doc-gate.yml|no|no|M8-05 · CLM-0706 · Core ADR 0023: بوابةُ التوثيقِ المصنِّفة — كلُّ ملفٍّ متغيّرٍ يُصنَّفُ ويُشترَطُ تحديثُ وثيقةِ تصنيفِه في الطلبِ نفسِه. على pull_request وحدَه (لا pull_request_target — البابُ 3)، بلا سرٍّ ولا كتابة: contents/pull-requests/issues: read. المحرّكُ والسياسةُ يُقرآنِ من الفرعِ الأساسيِّ بـgit show لا من الطلب. وظيفتانِ: doc-gate (الفحصُ المطلوبُ للدمج) وdoc-gate-selftest."
  "doc-gate-integrity.yml|no|yes|M8-05 · CLM-0708 · Core ADR 0023 (تعديل 2): المتحقّقُ المستقلُّ لبوابةِ التوثيق — على workflow_run بعدَ اكتمالِ سيرِ doc-gate، فيجري من الفرعِ الافتراضيِّ دائماً ولا يستطيعُ الطلبُ تعديلَه؛ يُخرِجُ الفرعَ الافتراضيَّ وحدَه ويقرأُ رأسَ الطلبِ بياناتٍ (git show) ولا يُنفِّذُ شفرتَه. بلا سرّ. كتابةٌ واحدةٌ: checks: write لنشرِ الفحصِ المطلوبِ doc-gate-integrity على رأسِ الطلب (وهو السيرُ الوحيدُ المسموحُ له بها — المتحقّقُ يرفضُ غيرَه)."
  "local-stack.yml|no|no|M6-18B · CLM-0791: برهانُ حزمةِ الاستضافةِ المحلّيّةِ infra/local — يبني الصورةَ بـbuild-image.sh ويُقلِعُ compose.yaml على المُشغِّلِ (postgres مثبَّتٌ ببصمةٍ · هجرةٌ بدورِ wasla_migrator ورفضُ DDL/TRUNCATE لـwasla_runtime · marketplace/search/delivery في NODE_ENV=production · حافّةُ Caddy) ثمَّ نسخةٌ مشفَّرةٌ بدورِ wasla_backup واستعادةٌ معزولةٌ (--network none) بالمفتاحِ الخاصِّ ببصمةِ محتوى، وفشلُها بمفتاحٍ آخر، ورفضُ نسخةٍ مُعبَثٍ بها، وخلوُّ السجلّاتِ من كلماتِ المرور، وبقاءُ البيانات. أسرارٌ تُولَّدُ وتموتُ مع الوظيفةِ، ولا اتّصالَ خارجَ المُشغِّل. contents: read. pull_request على مساراتِه (أيّاً كانت القاعدة) ويدويّ."
  "risk-0067-dr-calibration.yml|yes|no|RISK-0067 · CLM-0568 · M6-18B: معايرةُ مجمّعِ جلساتِ Supavisor على مشروعِ DR وحدَه (قرارُ المالكِ 2026-10-15، الخطة §12) — سرٌّ واحدٌ DR_REPLACEMENT_DB_URL بحارسٍ يرفضُ الإنتاجَ بالاسمِ والاتصالَ المباشرَ و6543، استعلاماتٌ قرائيةٌ (SELECT 1) بلا كتابةٍ، والاختبارُ الذاتيُّ على حاوٍ مؤقّتٍ بلا سرّ"
  "approval-freshness.yml|no|no|P1-1 · DIR-2026-12-27-07 · R4-G1: منقولٌ من waslah-app/core@fb3a15b5 — على pull_request يشترطُ أن تكونَ موافقةُ مالكِ كودٍ مستقلٍّ مقدَّمةً بعدَ وصولِ الرأسِ الحاليِّ (CLM-0872 · DIR-09 §3: وصولُه إلى **هذا الطلب** = الأحدثُ بين أقدمِ check_suite.created_at وأحدثِ تشغيلِ pull_request للـSHA يذكرُ هذا الطلب، وهذا التشغيلِ وهو pull_request على الرأسِ الحاليّ؛ وإلّا فشل)، ويُفشِلُ الموافقةَ القديمةَ وطلبَ التغييرات، وينجحُ بإشعارٍ إن لم يوافق أحدٌ بعد (الفرقُ المقصودُ الوحيدُ عن Core). github.token للقراءةِ فقط: contents وpull-requests وchecks وactions: read. ليسَ فحصاً مطلوباً؛ ترقيتُه قرارُ مالك (D13)."
  "approval-freshness-retrigger.yml|no|yes|P1-1 · R4-G1 · 206-L3: منقولٌ من waslah-app/core@fb3a15b5 — على pull_request_review يعيدُ تشغيلَ تشغيلاتِ approval-freshness.yml على الرأسِ **لهذا الطلبِ وحدَه** (CLM-0874 · AF-ISO-02: ترشيحٌ بـpull_requests[] الحيّةِ ورقمِ الطلبِ المتحقَّقِ منه، فلا يُعادُ تشغيلُ طلبٍ آخرَ يشتركُ في الـSHA) ليبقى فحصٌ واحدٌ بالاسمِ يُستبدَلُ ولا يتكرّر. لا حكمَ له. كتابةٌ واحدةٌ: actions: write (إعادةُ التشغيل)، بلا checks ولا statuses ولا سرّ."
  "approval-freshness-selftest.yml|no|no|CLM-0872 · DIR-09 §3: يشغّلُ .github/approval-freshness-selftest.sh على pull_request حين يتغيّرُ approval-freshness.yml أو الاختبار — يستخرجُ كتلةَ run: من الـworkflow ويشغّلُها على gh مزيَّفٍ بستَّ عشرةَ حالةً (منها SHA سبقَ دخولَه الطلب، وإعادةُ الفرعِ إلى رأسٍ أقدم، وطلبانِ يشتركانِ في SHA). بلا شبكةٍ ولا سرّ؛ contents: read فقط. ليسَ فحصاً مطلوباً."
  "approval-freshness-retrigger-selftest.yml|no|no|CLM-0874 · AF-ISO-02: يشغّلُ .github/approval-freshness-retrigger-selftest.sh على pull_request حين يتغيّرُ approval-freshness-retrigger.yml أو اختبارُه — يستخرجُ كتلةَ run: ويشغّلُها على gh مزيَّفٍ بسبعِ حالاتٍ (منها تشغيلُ طلبٍ آخرَ مفتوحٍ أو مغلقٍ على الـSHA نفسِه). بلا شبكةٍ ولا سرّ؛ contents: read فقط. ليسَ فحصاً مطلوباً."
  "d-own-db-del.yml|yes|no|CLM-0907 · قرارُ المالكِ D-OWN-DB-DEL (2026-12-31): **مؤقّتٌ** — workflow_dispatch فقط، main فقط، confirm=D-OWN-DB-DEL. يقرأُ السرَّ القائمَ SUPABASE_DB_URL، ويُقنِّعُهُ ومكوّناتِه، ويرفضُ غيرَ ppixaauyqoykrogwdxtv. inventory يطبعُ أعدادًا وأسماءَ مخطّطاتٍ وجداولَ فقط؛ wipe يرفضُ ما لم تطابقْ المخطّطاتُ المقيسةُ expected_schemas، ثم DROP SCHEMA CASCADE ومحوُ auth/storage إن سمحت الصلاحيّة. بلا أثرٍ ولا كتابة: permissions: {}. يُحذَفُ بعدَ المحو. docs/12-testing/2026-12-31-clm-0907-d-own-db-del.md."
  "codeql.yml|no|yes|M0-06 · CLM-0852: فحصُ الشيفرةِ بـCodeQL (توجيهُ المالك 2026-12-26 البند الرابع) — pull_request وpush إلى main وجدولٌ أسبوعيّ؛ لا سرّ؛ الكتابةُ الوحيدةُ security-events: write لمهمّةِ analyze وحدَها لرفعِ SARIF (docs/governance/CODE_SCANNING.md)."
)
#
# ── سجلٌّ تدقيقيٌّ: سيرُ عملٍ وُلدَ ومات في يومٍ واحدٍ (2026-09-13/14) ─────────
# `gemini-review.yml` أُضيفَ إلى `main` بالالتزامِ `2d604c4` ثمَّ حُذفَ منه
# بالالتزامِ `b700236` بقرارِ المالكِ. فهو **ليسَ في الجردِ أعلاه** لأنّ الجردَ
# يصفُ الشجرةَ كما هي لا كما كانت. ويبقى الحدَثُ مكتوباً هنا لأنّه **عينُ ما
# أوجبَ هذا الحارسَ**: سيرُ عملٍ يرى سرَّ المستودعِ ويملكُ `pull-requests: write`
# ظهرَ واختفى، ولم تُسجِّلْ ظهورَه ولا اختفاءَه **بوّابةٌ واحدةٌ**. ولو عادَ غداً
# بأيِّ اسمٍ لَرُدَّ الآنَ حتّى يُعلَنَ ويُثبَّتَ ويُصرِّحَ بسرِّه وصلاحيّتِه.

RC=0
fail() { printf '\033[31m  ✗\033[0m %s\n' "$1" >&2; RC=1; }
ok()   { printf '\033[32m  ✓\033[0m %s\n' "$1"; }

[[ -d "$WF_DIR" ]] || { printf '\033[31m✗ رفضُ سلسلةِ التوريدِ:\033[0m لا مجلَّدَ %s\n' "$WF_DIR" >&2; exit 1; }

declare_field() { # <سطرُ الجردِ> <رقمُ الحقلِ>
  awk -F'|' -v n="$2" '{print $n}' <<< "$1"
}

# أسطرٌ فعليّةٌ لا تعليقيّةٌ — فتعليلُ عطبٍ مكتوبٌ لا يُحسَبُ استخداماً.
live_lines() { grep -v '^[[:space:]]*#' "$1"; }

# ── البابُ 1: الجردُ مطابِقٌ للشجرةِ في الاتّجاهَينِ ─────────────────────────
mapfile -t ON_DISK < <(cd "$WF_DIR" && ls -1 *.yml *.yaml 2>/dev/null | sort)
DECLARED_NAMES=()
for d in "${DECLARED[@]}"; do DECLARED_NAMES+=("$(declare_field "$d" 1)"); done

for f in "${ON_DISK[@]}"; do
  found=no
  for n in "${DECLARED_NAMES[@]}"; do [[ "$n" == "$f" ]] && { found=yes; break; }; done
  [[ "$found" == yes ]] || fail "سيرُ عملٍ غيرُ مُعلَنٍ: $f — يجري بلا غرضٍ مكتوبٍ ولا إعلانِ سرٍّ وصلاحيّةٍ. أضِفه إلى DECLARED في هذا الحارسِ."
done
for n in "${DECLARED_NAMES[@]}"; do
  found=no
  for f in "${ON_DISK[@]}"; do [[ "$n" == "$f" ]] && { found=yes; break; }; done
  [[ "$found" == yes ]] || fail "إعلانٌ يتيمٌ: $n مُعلَنٌ في الجردِ ولا ملفَّ له."
done
(( RC == 0 )) && ok "الجردُ مطابِقٌ للشجرةِ: ${#ON_DISK[@]} سيرَ عملٍ · لا غيرَ مُعلَنٍ ولا إعلانَ يتيماً"

PINS=0; THIRD=0
for f in "${ON_DISK[@]}"; do
  P="$WF_DIR/$f"
  LIVE="$(live_lines "$P")"

  # ── البابُ 2: كلُّ فعلٍ من طرفٍ ثالثٍ مُثبَّتٌ ببصمةٍ كاملةٍ وبوسمٍ مقروءٍ ──
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    ref="$(sed -E 's/.*uses:[[:space:]]*//; s/[[:space:]]*$//' <<< "$line")"
    [[ "$ref" == ./* || "$ref" == .github/* ]] && continue          # فعلٌ محليٌّ من الشجرةِ نفسِها
    if [[ "$ref" == docker://* ]]; then
      grep -Eq '@sha256:[0-9a-f]{64}' <<< "$ref" \
        || fail "$f: صورةُ حاوٍ بلا بصمةٍ: $ref — الوسمُ متحرِّكٌ."
      continue
    fi
    spec="${ref%% *}"; comment="${ref#* }"
    owner="${spec%%/*}"; at="${spec##*@}"
    case "$owner" in
      actions|github)
        # طرفٌ أوّلٌ (GitHub). يُقبَلُ وسمُ إصدارٍ (`@v4`) أو بصمةٌ كاملةٌ من 40 خانةً
        # مع تعليقٍ يسمّي الوسمَ — وهو ما تفرضُه قاعدةُ GIT_RULES §9. والمرفوضُ ما هو
        # أسوأُ من الاثنَينِ: مرجعُ فرعٍ متغيِّرٌ (`@main`).
        if grep -Eq '@[0-9a-f]{40}$' <<< "$spec"; then
          (( PINS++ ))
          grep -Eq '^#[[:space:]]*\S' <<< "$comment" \
            || fail "$f: $spec مُثبَّتٌ ببصمةٍ بلا وسمٍ مقروءٍ في تعليقٍ لاحقٍ — بصمةٌ بلا اسمٍ غيرُ قابلةٍ للمراجعةِ."
        else
          grep -Eq '@v[0-9]+(\.[0-9]+)*$' <<< "$spec" \
            || fail "$f: فعلُ طرفٍ أوّلٍ بمرجعٍ متغيِّرٍ: $spec — يُربَطُ بوسمِ إصدارٍ (@vN) أو ببصمةٍ كاملةٍ، لا بفرعٍ."
        fi
        ;;
      *)
        (( THIRD++ ))
        if grep -Eq '@[0-9a-f]{40}$' <<< "$spec"; then
          (( PINS++ ))
          grep -Eq '^#[[:space:]]*\S' <<< "$comment" \
            || fail "$f: $spec مُثبَّتٌ ببصمةٍ بلا وسمٍ مقروءٍ في تعليقٍ لاحقٍ — بصمةٌ بلا اسمٍ غيرُ قابلةٍ للمراجعةِ."
        else
          fail "$f: فعلٌ من طرفٍ ثالثٍ بوسمٍ متحرِّكٍ: $spec — مَن يُحرِّكُ الوسمَ يُشغِّلُ شفرتَه بأسرارِ هذا المستودعِ. يُثبَّتُ ببصمةِ الالتزامِ الكاملةِ (40 خانةً) مع '# <الوسمُ>'."
        fi
        ;;
    esac
  done <<< "$(grep -E '^[[:space:]]*-?[[:space:]]*uses:' <<< "$LIVE")"

  # ── البابُ 3: لا مُشغِّلَ pull_request_target ────────────────────────────
  # يُطابَقُ الرمزُ **أينما وقعَ** في سطرٍ فعليٍّ لا في أوّلِه: أوّلُ صياغةٍ هنا
  # كانت تُلزِمُ بدايةَ السطرِ أو شرطةَ قائمةٍ، فمرَّت الطفرةُ `on: [pull_request_target]`
  # — وهي الصياغةُ المضمَّنةُ الأشيعُ — بـ`rc=0`. مقيسٌ في حالةِ الطفرةِ قبلَ الإصلاحِ.
  grep -Eq '(^|[^A-Za-z_-])pull_request_target([^A-Za-z_-]|$)' <<< "$LIVE" \
    && fail "$f: pull_request_target — يجري بأسرارِ القاعدةِ على شفرةِ طلبِ دمجٍ غيرِ مراجَعةٍ. ممنوعٌ بلا خطرٍ مُسجَّلٍ وإعلانٍ."

  # ── البابُ 4: صلاحيّةٌ مُعلَنةٌ صراحةً في كلِّ ملفٍّ ──────────────────────
  grep -Eq '^permissions:' <<< "$LIVE" \
    || fail "$f: لا كتلةَ permissions على مستوى الملفِّ — فيُوَرَّثُ الافتراضيُّ للمستودعِ (قد يكون write). تُكتَبُ أقلُّ صلاحيّةٍ صراحةً."

  # ── البابُ 5: لا نصَّ يُجلَبُ ويُنفَّذُ من الشبكةِ في خطوةٍ ─────────────────
  grep -Eq '(curl|wget)[^|]*\|[[:space:]]*(sudo[[:space:]]+)?(ba)?sh' <<< "$LIVE" \
    && fail "$f: جلبٌ من الشبكةِ يُنفَّذُ مباشرةً (curl|bash) — شفرةٌ غيرُ مُثبَّتةٍ تجري بصلاحيّةِ الوظيفةِ."

  # ── البابُ 6: علَمُ السرِّ وعلَمُ الكتابةِ مطابقانِ للمقيسِ في الاتّجاهَينِ ──
  for d in "${DECLARED[@]}"; do
    [[ "$(declare_field "$d" 1)" == "$f" ]] || continue
    want_sec="$(declare_field "$d" 2)"; want_wr="$(declare_field "$d" 3)"
    got_sec=no; grep -Eq '\$\{\{[[:space:]]*secrets\.' <<< "$LIVE" && got_sec=yes
    got_wr=no;  grep -Eq '^[[:space:]]+[a-z-]+:[[:space:]]*write([[:space:]]|$)' <<< "$LIVE" && got_wr=yes
    [[ "$want_sec" == "$got_sec" ]] \
      || fail "$f: إعلانُ الأسرارِ غيرُ مطابقٍ للمقيسِ (مُعلَنٌ secrets=$want_sec · مقيسٌ $got_sec)."
    [[ "$want_wr" == "$got_wr" ]] \
      || fail "$f: إعلانُ صلاحيّةِ الكتابةِ غيرُ مطابقٍ للمقيسِ (مُعلَنٌ write=$want_wr · مقيسٌ $got_wr)."
  done

  # ── البابُ 8: لا مستودعَ يُسحَبُ باسمٍ سابقٍ لنقلِ المنظّمة (F-07 · CLM-0777) ──
  # المستودعاتُ في `waslah-app/*`. الاسمُ السابقُ (`uxxxug/wasla-core` مثلاً) يعملُ
  # عبرَ إعادةِ توجيهِ GitHub وحدَها. فلو أُنشئَ الاسمُ القديمُ من جديدٍ، لسحبَ السيرُ
  # مستودعاً آخرَ بلا أيِّ تنبيه. و`uxxxug/waslah-move` مستودعٌ قائمٌ ممنوعٌ مصدراً.
  # يُرفَضُ السطرُ الفعليُّ وحدَه (repository: · uses: · github.com/)، والتعليقُ
  # التاريخيُّ يمرُّ لأنّه دليلٌ لا مصدرٌ.
  grep -Eq '(repository:[[:space:]]*["'"'"']?|uses:[[:space:]]*|github\.com[/:])(uxxxug|skyosv10-art)/' <<< "$LIVE" \
    && fail "$f: مرجعُ مستودعٍ باسمٍ سابقٍ لنقلِ المنظّمة ($(grep -Eo '(uxxxug|skyosv10-art)/[A-Za-z0-9_.-]+' <<< "$LIVE" | sort -u | tr '\n' ' ')) — يُسحَبُ عبرَ إعادةِ التوجيهِ. يُكتَبُ waslah-app/<repo>."

  # ── البابُ 7: إثباتُ أصلِ البناءِ في وظيفةِ image-supply-chain (M6-19C · ADR-056) ──
  # لا يُكتَبُ البيانُ بعدَ البناءِ. يُوقَّعُ أصلُ البناءِ ويُربَطُ بقوائمِ الموادِ.
  # حذفُ خطوةِ الإثباتِ من ci.yml عطلٌ يُكشَفُ لا توسُّعٌ يُمرَّرُ.
  if [[ "$f" == "ci.yml" ]]; then
    grep -Eq 'actions/attest-build-provenance' <<< "$LIVE" \
      || fail "$f: خطوةُ إثباتِ أصلِ البناءِ (actions/attest-build-provenance) مفقودةٌ — M6-19C يتطلّبُ توقيعَ قوائمِ الموادِ."
    grep -Eq 'gh attestation verify' <<< "$LIVE" \
      || fail "$f: خطوةُ تحقُّقِ الإثباتِ (gh attestation verify) مفقودةٌ — الإثباتُ بلا تحقُّقٍ بيانٌ لا ضمانٌ."
    # وجودُ السطرِ لا يكفي: على main حتّى 2026-12-10 كانَ التحقّقُ يفشلُ بلا GH_TOKEN
    # ويُقنَّعُ بـ`|| echo "WARN…"`، فمرّ الحارسُ والتحقّقُ لم يجرِ قطّ. الخطوةُ تُقرأُ
    # كاملةً (من بدايتِها إلى الخطوةِ التالية) وتُرفَضُ إن قُنِّعَت أو خلَت من الرمز.
    VERIFY_STEP="$(awk '
      /^[[:space:]]+- (name|uses|run|id|if|env|with):/ { if (cur ~ /gh attestation verify/) printf "%s", cur; cur = "" }
      { cur = cur $0 "\n" }
      END { if (cur ~ /gh attestation verify/) printf "%s", cur }' <<< "$LIVE")"
    if [[ -n "$VERIFY_STEP" ]]; then
      grep -Eq '\|\||continue-on-error:[[:space:]]*true|;[[:space:]]*(true|:)([[:space:]]|$)' <<< "$VERIFY_STEP" \
        && fail "$f: خطوةُ تحقُّقِ الإثباتِ مُقنَّعةٌ (|| أو continue-on-error أو ; true) — فشلُ التحقّقِ يجبُ أن يُسقِطَ الوظيفة."
      grep -Eq 'GH_TOKEN:' <<< "$VERIFY_STEP" \
        || fail "$f: خطوةُ تحقُّقِ الإثباتِ بلا GH_TOKEN — gh يرفضُ بلا رمزٍ فلا يجري التحقّقُ أصلاً."
      # CLM-0848 (2026-12-24): صيغٌ تتخطّى ما سبقَ والخطوةُ لا تتحقّق (قِيسَت طفراتٍ على main `4a2c7f1c`،
      # وكلُّها مرّت قبلَ هذا): `if:` على الخطوة، و`&&` (فشلُ ما قبلَه لا يُسقِطُ bash -e)، و`exit`
      # قبلَ إتمامِ الحلقة، ومفتاحٌ مكرَّر (YAML يأخذُ الأخيرَ فيُنفَّذُ غيرُ ما قِيس). مأخوذٌ من حارسِ
      # الفرع fix/clm-0576-attestation-verify-gate (attest_verify_step.py) ومُكيَّفٌ لصيغةِ main المضمَّنة.
      VS_IND="$(awk 'NR==1 { match($0, /^ */); print RLENGTH + 2; exit }' <<< "$VERIFY_STEP")"
      # الخطوةُ وحدَها: حتّى أوّلِ سطرٍ غيرِ فارغٍ بإزاحةٍ لا تتجاوزُ شرطةَ الخطوة (لا تدخلُ الوظيفةُ التالية).
      VS_OWN="$(awk -v d="$((VS_IND - 2))" 'NR == 1 { print; next } /^[[:space:]]*$/ { print; next }
        { match($0, /^ */); if (RLENGTH <= d) exit; print }' <<< "$VERIFY_STEP")"
      # CLM-0849 (126-N1): ذيلُ التعليقِ يُجرَّدُ أيضًا. يُمسَحُ السطرُ حرفًا حرفًا مع تتبُّعِ الاقتباس، ويُقطَعُ عند أوّلِ
      # `#` خارجَ اقتباسٍ يسبقُه فراغ. فـ`echo "x #" && true` لا يُجرَّدُ ويبقى مرفوضًا. وعند `$(` أو علامةِ
      # backtick أو اقتباسٍ غيرِ مُغلَقٍ لا يُجرَّدُ شيء، فيبقى اتّجاهُ الشكِّ مغلقًا.
      VS_CODE="$(awk '
        {
          line = $0; q = ""; cut = 0; n = length(line)
          for (i = 1; i <= n; i++) {
            c = substr(line, i, 1)
            if (q == "") {
              if (c == "\\") { i++; continue }
              if (c == "\"" || c == "'\''") { q = c; continue }
              if (c == "`" || (c == "$" && substr(line, i + 1, 1) == "(")) { cut = -1; break }
              if (c == "#" && (i == 1 || substr(line, i - 1, 1) ~ /[ \t]/)) { cut = i; break }
            } else if (q == "\"") {
              if (c == "\\") { i++; continue }
              if (c == "\"") q = ""
            } else if (c == "'\''") q = ""
          }
          if (cut > 0 && q == "") print substr(line, 1, cut - 1); else print line
        }
      ' <<< "$VS_OWN")"
      grep -Eq "^ {${VS_IND}}(if|working-directory):" <<< "$VS_OWN" \
        && fail "$f: خطوةُ تحقُّقِ الإثباتِ مشروطةٌ (if: أو working-directory:) — قد لا تجري فتمرُّ الوظيفة."
      grep -Eq '&&' <<< "$VS_CODE" \
        && fail "$f: خطوةُ تحقُّقِ الإثباتِ فيها && — فشلُ ما قبلَه لا يُسقِطُ الخطوةَ تحتَ bash -e."
      grep -Eq '(^|[[:space:];(])exit([[:space:];)]|$)' <<< "$VS_CODE" \
        && fail "$f: خطوةُ تحقُّقِ الإثباتِ فيها exit — الخروجُ قبلَ إتمامِ التحقّقِ يُمرِّرُ ما لم يُتحقَّقْ منه."
      VS_DUP="$(awk -v k="$VS_IND" '
        { match($0, /^ */); ind = RLENGTH }
        ind == k && /^ *[A-Za-z_-]+:/ { sub(/^ */, ""); sub(/:.*/, ""); if (seen["s" $0]++) print "step:" $0; inenv = ($0 == "env") ; next }
        ind <= k { inenv = 0 }
        inenv && ind == k + 2 && /^ *[A-Za-z_][A-Za-z0-9_]*:/ { sub(/^ */, ""); sub(/:.*/, ""); if (seen["e" $0]++) print "env:" $0 }
      ' <<< "$(tail -n +2 <<< "$VS_OWN")")"
      [[ -n "$VS_DUP" ]] \
        && fail "$f: خطوةُ تحقُّقِ الإثباتِ فيها مفتاحٌ مكرَّر ($(tr '\n' ' ' <<< "$VS_DUP")) — YAML يأخذُ الأخيرَ فيُنفَّذُ غيرُ ما قِيس."
    fi
  fi
done

if (( RC == 0 )); then
  printf '\033[32m✓ سلسلةُ توريدِ سيرِ العملِ:\033[0m %d سيرَ عملٍ مُعلَناً · %d فعلَ طرفٍ ثالثٍ كلُّها مُثبَّتةٌ ببصمةٍ (%d) · لا pull_request_target · صلاحيّةٌ صريحةٌ في كلٍّ · إعلانُ الأسرارِ والكتابةِ مطابقٌ للمقيسِ · لا مستودعَ باسمٍ سابقٍ.\n' \
    "${#ON_DISK[@]}" "$THIRD" "$PINS"
else
  printf '\n\033[31m✗ رفضُ سلسلةِ توريدِ سيرِ العملِ.\033[0m المرجع: اللوحة M0-31 · docs/00-rules/VERIFY_COMMAND.md\n' >&2
fi
exit $RC
