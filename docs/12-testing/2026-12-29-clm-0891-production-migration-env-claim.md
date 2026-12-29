# CLM-0891 — R10-ENV-DOC-01: ادعاء حماية لـ`production-migration` وهي غير موجودة

**القاعدة:** `2bad0b1b`. **البند:** M6-18B. **الخطورة:** MEDIUM، كما صنّفها المراجع في الجولة 10ب.

## العيب (FACT)
- **ما يدّعيه الملف:** تقول الأسطر 11 إلى 13 من `.github/workflows/risk-0056-apply.yml` إن بيئة `production-migration` لها «required reviewer, self-review prevented, `main` only». ويقول السطر 4 إن القصر على main يتم بـ«Environment branch policy».
- **ما في المستودع فعلًا:** الأمر `gh api repos/waslah-app/market/environments` أعاد `total_count=0` بتاريخ 2026-12-29.
- **الادعاء نفسه في دليل التشغيل:** `docs/14-runbooks/DB_BACKUP_SECRETS.md:94` يقول «Lives in Environment `production-migration` (required reviewer…)».
- **الخطر:** يُنشئ GitHub البيئة الغائبة بلا أي قواعد عند أول تشغيل يشير إليها ([GitHub Docs](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)). أي أن الادعاء يصف حماية غير موجودة.

## الاختبار أولًا
أضفت فاحصًا جديدًا، `scripts/checks/validate-environment-claims.py`، وشغّلته في `ci.yml`. يقرأ الفاحص الملف `infra/github/environments.json`، وهو سجلّ نتيجة الـAPI، وقيمته اليوم `{}`.

| الحالة | المتوقع | النتيجة |
|---|---|---|
| الفاحص على main قبل الإصلاح | FAIL | FAIL، exit 1، بخطأين على `risk-0056-apply.yml` |
| الفاحص بعد الإصلاح، على 23 سيرًا | PASS | PASS |
| `--self-test`: 4 ادعاءات كاذبة (مراجع إلزامي، ادعاء ملفوف على سطرين، بيئة بلا ذكر، اسم بين علامتي اقتباس) | مرفوضة | PASS |
| `--self-test`: تعليق صادق، وادعاء مسجَّل في السجل | مقبولان | PASS |
| طفرة: «does not exist» ← «exists» | يفشل الفاحص | PASS (قُتلت) |
| طفرة: إعادة «required reviewer» على سطر البيئة | يفشل الفاحص | PASS (قُتلت) |
| `check-apply-workflow.py` | PASS | PASS |
| actionlint على `risk-0056-apply.yml` و`ci.yml` | 0 | 0 |
| `validate-workflow-supply-chain.sh` | PASS | PASS |

## ما لم يتغيّر
- **رفض `apply` (CLM-0875):** بقي في `guard` كما هو.
- **رفض كل الأوضاع (CLM-0879):** موجود في #151 لا في main، وهو ينتظر قرار المالك O-5. هذا الطلب لا يلمسه.
- **إنشاء البيئات ونقل الأسرار:** لم يُنشأ أي Environment ولم يُنقل أي سر. ذلك من عمل المالك وحده (O-9).

## ما يبقى غير مثبت
- **NOT RUN:** لم يُشغَّل السير، عمدًا.
- الفاحص لا يعرف إن كان `environments.json` نفسه حديثًا. تحديثه خطوة على المالك كلما غيّر بيئة.
- على main اليوم، يستطيع أي حساب بصلاحية write تشغيل `mode: preflight` يدويًا. هذا يُنشئ `production-migration` بلا قواعد، ويشغّل job النسخ الذي يقرأ `SUPABASE_DB_URL`. الإغلاق هو #151 (CLM-0879)، وهو بانتظار O-5.

## ENV-CLAIM-01 (مراجعة skyosv10-art، الجولة 10، LOW): استخراج اسم البيئة

**الخلل (FACT على `0413de8c`):** التعبير `^\s*environment:\s*…` يعبر السطر الجديد.
- `environment:` ثم `name: prod-x` في السطر التالي: التقط الاسمَ `name`، وأبلغ عن بيئة خاطئة.
- `environment: {name: prod-x}`: لم يلتقط شيئًا (0 مشكلات).
- `environment: ${{ inputs.env }}`: قُبل بصمت (0 مشكلات).

**الإصلاح:**
- `environments_used()` يعالج سطرًا سطرًا، باستخدام `[ \t]*`.
- يستخرج الاسم من ثلاث صيغ: `environment: X`، و`environment:` ثم `name: X` في سطر أعمق، و`environment: {name: X}`.
- يرفض `${{` في الكتلة، ويرفض أي صيغة أخرى. كلاهما رفض مغلق عند الفشل (fail-closed).

| الحالة | المتوقع | النتيجة |
|---|---|---|
| `--self-test`: الحالات الأربع السابقة، وصيغة الكتلة بلا ذكر، وصيغة `{name: X}` بلا ذكر، وتعبير `${{ }}`، وصيغة غير مفهومة `[prod-x]` | 8 مرفوضة، كلٌّ بسببه الصحيح (يُطابَق نص الرسالة) | PASS |
| `--self-test`: تعليق صادق بالصيغ الثلاث، وادعاء مسجَّل | مقبولة، والاسم المستخرج `prod-x` | PASS |
| الشجرة: الـworkflows الـ23 | `OK · 23 workflows` | PASS |

**الطفرات:**

| الطفرة | النتيجة |
|---|---|
| M1: إلغاء رفض `${{` | قُتلت |
| M2: إلغاء تحليل `{name:}` | قُتلت |
| M3: إلغاء تحليل الكتلة | قُتلت |
| M4: إلغاء الرفض المغلق عند الفشل للصيغة المجهولة | قُتلت |
| M5: إعادة `\s*` | نجت |

M5 طفرة مكافئة: المعالجة سطرًا سطرًا لا تسمح لأي تعبير بعبور السطر.

**الحد:** هذا تحليل نصّي، وليس محلل YAML. ما لا يُفهم يُرفض، ولا يُقبل.
