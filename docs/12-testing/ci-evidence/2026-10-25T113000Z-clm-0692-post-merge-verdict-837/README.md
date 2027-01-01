# CLM-0692 — حكمُ ما بعدَ الدمجِ لـ#837 (CLM-0691 · وحدةُ D6)

**التاريخ:** 2026-10-25 · **البند:** M0-53 (G-S9.7) · **الفرع:** `fix/clm-0692-post-merge-verdict-837` · **الأساس:** `main` عندَ `9ef059d8` (دمجُ #837).

سابقةُ CLM-0666/CLM-0668: توثيقٌ فقط — لا يرفعُ حالةً ولا يغلقُ خطرًا؛ يسجِّلُ أحكامَ CI على main للدمجِ بأدلةٍ خامّةٍ قابلةٍ لإعادةِ التشغيلِ.

## الدمج

- **PR #837** — MERGED (squash) في 2026-10-25T11:19:47Z ← `9ef059d8abade9a836f10455ec730d71cb820a62` عبرَ `merge-on-approved-head.sh` (سياسةُ ADR-071: 42 فحصًا ناجحًا · صفرُ فاشلٍ · صفرُ معلَّقٍ · لا `--admin`).
- **حذفُ الفرعِ وتحقُّقُه:** `fix/clm-0691-channel-edge-main-wiring` غيرُ موجودٍ (404) بعدَ الدمجِ — «الدمجُ يُغلِقُ الدورة».

## أحكامُ CI على main (`9ef059d8`)

| السيرُ | الرقمُ | النتيجةُ | الرابطُ |
| --- | --- | --- | --- |
| WASLA CI | 40188403736 | **success** (كلُّ الفحوصِ بما فيها governance-guard الـ29) | [السير](https://github.com/skyosv10-art/wasla/actions/runs/40188403736) |
| Roadmap freshness | 40188403702 | **success** | [السير](https://github.com/skyosv10-art/wasla/actions/runs/40188403702) |

السجلّاتُ الخامّةُ: `raw/main-ci-verdicts.json` · `raw/pr-837-merge.json`.

## الحكمُ والحدودُ المُعلَنة

- **D6 مُسلَّمٌ إلى main بأدلةٍ كاملةٍ:** الترطيبُ مقيسٌ بالحارسِ 29 وطفراتِه، وCI أخضرُ على رأسِ الدمجِ وrأسِ main بعدَه.
- **لا يعني هذا تشغيلَ T1 ولا إثباتَ D4.3:** يبقى `approved=false` + `approval=null` في `deploy-target.json`، و`WASLA_EDGE_ENABLED` غيرُ مسجَّلٍ في env-registry، وD4.3 «غيرُ منفَّذٍ» حتى قياسٍ من البيئةِ الحيّةِ بإذنِ المالكِ.
- **لا نشرَ ولا أثرٌ حيٌّ:** LegacyHost مجمَّدٌ · `production_open=false` · NO-GO سارٍ.
