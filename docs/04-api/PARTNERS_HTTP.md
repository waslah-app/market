# عقدُ HTTP لخدمة الشركاء (`services/partners`)

> **آخر تحديث:** 2026-12-30 · المالك: `@vvxuu (agent:perplexity)` · الحجز `CLM-0896` · عنصرُ العمل `M5-14`
> **المرجع:** [ADR-055](../15-decisions/ADR-055-partner-identity-tenant-model-enterprise-boundary.md) · [مصفوفة الصلاحيات](../07-security/AUTHORIZATION_POLICY_MATRIX.md) · [دليل الاختبار](../12-testing/2026-12-30-clm-0896-partners-boundary.md)

هذه الوثيقة تصف العقدَ كما في `services/partners/src/http/app.ts` بعد CLM-0896، ولا تَعِدُ بمسارٍ غير موجود.

## 1. هويّةُ المنادي

- كلُّ مسارٍ مصنَّف: `open` أو مقيَّدٌ بنطاقٍ (`scoped`) أو بنطاقٍ ومستفيدٍ إلزاميّ (`onBehalf`، أي `beneficiary: "required"`).
- **الفاعل** في مسارات `onBehalf` هو `obo` في رمزِ الخدمةِ الموقَّع وحدَه. ترويسةُ `x-wasla-principal` **لا تُقرأ**. وغيابُ الفاعلِ الموقَّع يُعيد 403 `AUTHZ_FORBIDDEN`.
- `serviceIdentity` إلزاميّ: كائنٌ كاملٌ (`keys` و`replayGuard`)، أو `"disabled"` في الاختبارات وحدها. والكائنُ الناقص يرمي `PartnersServiceIdentityConfigError` عند التركيب بدل التعطيل الصامت. الجذرُ الإنتاجيُّ (`server.ts`) يقرأ المفاتيح بـ`keyRegistryFromEnv`، وهو يرمي عند غيابها.

## 2. المسارات

| المسار | التصنيف | النطاق | السلوك |
|---|---|---|---|
| `GET /partners/health` | open | — | 200 |
| `GET /partners/ready` | open | — | فحصُ الجاهزيّة |
| `POST /partners/credentials` | onBehalf | `partners:credential:issue` | **403 دائمًا** `AUTHZ_FORBIDDEN`: الإصدارُ معطَّلٌ حتى يوجد مسارُ مصادقةٍ بالمفتاح في الإنتاج |
| `GET /partners/credentials?storeId=` | onBehalf | `partners:credential:read` | يتحقّق من عضويّة الفاعل في المتجر (`assertTenantMember`)، وغيرُ العضو يُعطى 403 `TENANT_ACCESS_DENIED` |
| `DELETE /partners/credentials/:id` | onBehalf | `partners:credential:revoke` | الإبطالُ مقيَّدٌ بالمستأجر، ثمّ 204 |
| `POST /partners/lifecycle/suspend` | onBehalf | `partners:lifecycle:suspend` | يشترط أن يحمل الفاعل `marketplace:store:review:decide`، وإلّا 403 |
| `POST /partners/lifecycle/reinstate` | onBehalf | `partners:lifecycle:reinstate` | الشرطُ نفسُه. ومالكُ المتجر لا يرفع تعليقَ المنصّة (قرار المالك أ) |
| `GET /partners/lifecycle?storeId=` | scoped | `partners:lifecycle:read` | 404 `LIFECYCLE_NOT_FOUND` عند الغياب |
| `GET /partners/audit?storeId=` | scoped | `partners:audit:read` | قراءةٌ على مستوى الخدمة، بلا فاعلٍ بشريّ |
| `GET /partners/usage?storeId=` | scoped | `partners:usage:read` | قراءةٌ على مستوى الخدمة، بلا فاعلٍ بشريّ |

## 3. حدودٌ مُعلَنة

- **التعليقُ وإعادةُ التفعيل غيرُ عاملين وظيفيًّا.** الجذرُ الإنتاجيّ يمرّر `denyAllModerationAuthority`، فكلُّ طلبٍ يُرفض بـ403 حتى يُوصَل منفذُ سلطةٍ حقيقيّ. هذا موقفٌ أمنيّ (فشلٌ مغلق)، وليس قدرةً جاهزة.
- **إصدارُ المفاتيح معطَّل.** `issueCredential` يبقى مختبَرًا وحده حتى يُقرَّر مسارُ المصادقة بالمفتاح.
- **مساراتُ القراءة المقيَّدة بالنطاق** (`lifecycle` و`audit` و`usage`) لا تتحقّق من عضويّةٍ بشريّة، لأنّها لا تحمل فاعلًا. حمايتُها هي النطاقُ في رمز الخدمة وحده. هذا وصفٌ للحال (FACT بالقراءة)، لا حكمٌ بأنّه عيب.
