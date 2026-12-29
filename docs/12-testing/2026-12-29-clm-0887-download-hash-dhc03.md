# CLM-0887 — حارسُ التنزيلات: DHC-03 (`&&` على سطرِ التحقّق، وbusybox)

- **المصدر:** توجيهُ skyosv10-art للجولة 9د، البند 2 (LOW).
- **الأساس:** `d8a3207c4e7d22b868b9097fb75fbe5aac332026` (CLM-0886).
- **الملف:** `scripts/checks/download-hash-check.py`، مطابقٌ بايتاً ببايت لنسخةِ move-pro (`scripts/download-hash-check.py`).

## الفرضيّة والإعادة

1. `sha256sum -c … && exit 0` ثمّ استعمالُ الملفّ: في `bash -eo pipefail` يُستعمَلُ الملفُّ بعدَ فشلِ التحقّق. أُعيدَ تنفيذاً محلّياً:
   ```
   bash -eo pipefail -c 'echo "0000…0000  age.sh" | sha256sum -c --status && exit 0; bash age.sh; echo "rc=$?"'
   PAYLOAD-RAN
   rc=0
   ```
   والسبب أنّ فشلَ أمرٍ غيرِ أخيرٍ في قائمةِ `&&` لا يُفعِّلُ `errexit`. ولهذا يُحيِّدُ `&&` قبلَ التحقّقِ أيضاً: `[ -n "$X" ] && sha256sum -c …` يتخطّى التحقّقَ بصمتٍ إن فشلَ الشرط.
2. `curl … | busybox sh`: يمرّ على `d8a3207c`. لم يُشغَّل busybox محلّياً (غيرُ مثبّت)، فالدليلُ هنا فحصٌ ثابتٌ للحارس.

## القواعد

- `NEUTERED`: يُضافُ `&&`، فأيُّ `&&` على سطرِ التحقّقِ يُسقِطُه.
- `_INTERP`: يُقبَلُ `busybox [-opts]` قبلَ المفسِّر، وأُضيفَ ash وhsh.
- `USE`: `busybox sh FILE` قبلَ التحقّقِ استعمال.
- لا سطرَ تحقّقٍ في شجرتَيْ market وmove-pro يحوي `&&` اليوم (`rg`)، فالقاعدةُ لا تكسرُ استعمالاً مشروعاً.
- عُدِّلت حالتانِ قديمتان: `(4)` صار `tar` فيها سطراً مستقلاً بعدَ التحقّق، و`(3) … && echo ok` صارت مرفوضة.

## الاختبار

- الاختبارُ الذاتيّ: 108 PASS / 0 FAIL.
- الحالاتُ الجديدةُ والمعدَّلةُ على كودِ `d8a3207c`: 9 FAIL، و5 ضوابطَ تنجحُ على الكودَين.
- الطفرات: 29/29 مكشوفة (M20–M48). M37 (فحصُ ما يسبقُ التحقّقَ على سطرِه) نجا أوّلاً لأنّ حالتَه الوحيدةَ كانت بـ`&&`؛ فأُضيفت حالةٌ بـ`;` فكُشِف.
- الشجرة: 0 غيرُ مفحوص.

## بعدَ هذه الجولة

هذه آخرُ جولةِ ترقيعٍ للملف. أيُّ تجاوزٍ جديدٍ يُوثَّقُ في رأسِ الملفِّ وفي §14 قيداً معروفاً مع حالةِ اختبارٍ ثابتة.

## الطفرات

| ID | الطفرة | النتيجة | الحكم |
|---|---|---|---|
| M20 | absolute-path interpreter dropped (1) | 2 FAIL | killed |
| M21 | env prefix dropped (1) | 3 FAIL | killed |
| M22 | xargs … sh dropped (1) | 2 FAIL | killed |
| M23 | perl\|ruby\|php dropped (1) | 3 FAIL | killed |
| M24 | source and dot dropped (1) | 2 FAIL | killed |
| M25 | backtick substitution dropped (2) | 2 FAIL | killed |
| M26 | any \|\| back to \|\| true/: only (3) | 2 FAIL | killed |
| M27 | negation check dropped (3) | 2 FAIL | killed |
| M28 | if ! form dropped, bare ! kept (3) | 1 FAIL | killed |
| M29 | set +e check dropped (3) | 3 FAIL | killed |
| M30 | set -e no longer turns errexit back on (3) | 1 FAIL | killed |
| M31 | set +o errexit form dropped (3) | 1 FAIL | killed |
| M32 | run-by-path use dropped (4) | 2 FAIL | killed |
| M33 | chmod +x use dropped (4) | 2 FAIL | killed |
| M34 | tar use dropped (4) | 2 FAIL | killed |
| M35 | install use dropped (4) | 1 FAIL | killed |
| M36 | download-line remainder not checked (4) | 1 FAIL | killed |
| M37 | verification-line prefix not checked (4) | 1 FAIL | killed |
| M38 | use-before-verification ignored entirely (4) | 12 FAIL | killed |
| M39 | sudo -u USER form dropped (1, extra) | 1 FAIL | killed |
| M40 | $SHELL dropped (1, extra) | 1 FAIL | killed |
| M41 | eval dropped (1, extra) | 1 FAIL | killed |
| M42 | background & dropped (3, extra) | 1 FAIL | killed |
| M43 | unzip/Expand-Archive use dropped (4, extra) | 2 FAIL | killed |
| M44 | bash/sh/source/. FILE use dropped (4, extra) | 3 FAIL | killed |
| M45 | && on the verification line not a neutraliser (DHC-03 1) | 3 FAIL | killed |
| M46 | busybox prefix in pipe dropped (DHC-03 2) | 5 FAIL | killed |
| M47 | ash/hsh dropped (DHC-03 2) | 1 FAIL | killed |
| M48 | busybox sh FILE use dropped (DHC-03 extra) | 1 FAIL | killed |
