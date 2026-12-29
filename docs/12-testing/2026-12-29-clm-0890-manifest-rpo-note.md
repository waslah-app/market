# CLM-0890 — مانيفست النسخ الاحتياطي لا يدّعي RPO

**القاعدة:** `2bad0b1b`. **البند:** M6-18B.

## التناقض (FACT)
- الملف `scripts/ops/db-backup/backup.sh` يكتب في المانيفست:
  `rpo_note: "Scheduled every 3 h at :23 against a 6 h target — holds only if scheduled runs succeed. Not PITR."`
- في المقابل، الملف `.github/workflows/db-backup.yml:10` ينص على:
  `RPO: none since CLM-0875 — the run verifies but retains no copy`.

## الاختبار أولًا ثم الإصلاح
أضفت إلى `scripts/checks/validate-db-backup-schedule.py` الدالة `manifest_problems()`، وهي:
- ترفض أي «N h target» في `rpo_note`.
- تشترط أن تحتوي الملاحظة على «No RPO» وعلى «CLM-0875».

| الحالة | المتوقع | النتيجة |
|---|---|---|
| الفحص على main (قبل الإصلاح) | FAIL | FAIL (exit 1، رسالتان) |
| الفحص بعد الإصلاح | PASS | PASS |
| `--self-test`: طفرة «6 h target» | مرفوضة | PASS |
| `--self-test`: غياب `rpo_note` | مرفوضة | PASS |
| `--self-test`: ملاحظة بلا «No RPO» | مرفوضة | PASS |
| `--self-test`: الطفرات الخمس القديمة | مرفوضة | PASS |
| إرجاع `backup.sh` إلى نصّه القديم | الفحص يفشل | PASS (الطفرة قُتلت) |
| `bash -n backup.sh` | ناجح | PASS |

## ما يبقى غير مثبت
- **NOT RUN:** لم يُشغَّل أي سير نسخ احتياطي، لذلك لم يُنتَج مانيفست حقيقي بالنص الجديد.
- لا يوجد أي RPO فعلي ما دامت لا توجد وجهة خارج GitHub، وتحديد هذه الوجهة قرار للمالك.
