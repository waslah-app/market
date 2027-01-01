# CHANNEL_HTTP — واجهةُ HTTP لطبقةِ القنوات (بوتاتُ العميلِ والسائقِ والشريك)

> **Last Updated:** 2026-12-30 · **CLM:** CLM-0903 · **Work Item:** M1-08
> **العقدُ المرجعيّ:** [`packages/channel-core/contracts/api.openapi.yml`](../../packages/channel-core/contracts/api.openapi.yml) · [`errors.md`](../../packages/channel-core/contracts/errors.md) · `@wasla/contracts-channel`

هذه الوثيقةُ دليلُ قراءةٍ للعقد، ولا تحلُّ محلَّه. وإن اختلفا فالعقدُ هو المرجع.

## حدودُ المدخلِ وترتيبُ الرفض (CLM-0903)

| المسار | الترتيب | الرموز |
|---|---|---|
| `POST /channel/:bot/webhook` | 413 ← 429 ← 401 ← 400 ← 202 | `CHANNEL_PAYLOAD_TOO_LARGE` · `CHANNEL_RATE_LIMITED` · `CHANNEL_UNAUTHORIZED_WEBHOOK` · `CHANNEL_INVALID_UPDATE` |
| مساراتُ الخدمة (`/channel/messages` · `/channel/:bot/mini-app` · `/channel/:bot/deep-links`) | 413 ← 429 (لكلِّ نظير) ← 401/403 ← 429 (لكلِّ خدمة) ← 400/422 | `CHANNEL_PAYLOAD_TOO_LARGE` · `CHANNEL_RATE_LIMITED` · رموزُ رفضِ هويّةِ الخدمةِ من `@wasla/service-auth` · رموزُ التحقّقِ الخاصّةُ بكلِّ مسار |
| `GET /health` | 429 ← 200 | `CHANNEL_RATE_LIMITED` |

- تحملُ كلُّ استجابةِ 429 الترويسةَ `Retry-After` بالثواني، والرمزُ `CHANNEL_RATE_LIMITED` يقبلُ إعادةَ المحاولة.
- أمّا 413 `CHANNEL_PAYLOAD_TOO_LARGE` فلا يقبلُها. يُرفضُ الجسمُ فوقَ `bodyLimit` (1 MiB) من `Content-Length` قبلَ أيِّ حدٍّ أو تحليل، أو أثناءَ القراءةِ إن غابت الترويسة.
- سرُّ الويب هوك يُفحصُ قبلَ تحليلِ الجسم، فالسرُّ الخاطئُ يُردُّ 401 ولو كان الجسمُ مشوَّهًا.
- القيمُ المقترحةُ وحدودُها المعلنة في [`ENTRY_POINT_PROTECTION_POLICY.md`](../02-architecture/ENTRY_POINT_PROTECTION_POLICY.md) §6.4.
