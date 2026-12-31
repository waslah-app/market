# CLM-0787 — بصمةُ CA في ملفٍّ مستقلّ (اختبارُ `pool-tls-coverage`)

**السياق:** حذفُ مساراتِ LegacyHost (CLM-0787، قرارُ المالك 2026-12-17) يحذفُ `scripts/ops/risk-0060/legacy-tls-activate.py`،
وهو الملفُّ الذي كان يحملُ `CA_SHA256`. واختبارُ `packages/resilience/src/__tests__/pool-tls-coverage.test.ts`
(RISK-0060 · CLM-0455) كان يقرأُ البصمةَ منه ليُثبتَ أنّ `infra/tls/supabase-root-2021-ca.pem` يُشحَنُ مع الشجرة ولم يُسقِطه `.gitignore`.

**التغيير:** نُقلت البصمةُ كما هي إلى `infra/tls/supabase-root-2021-ca.pem.sha256` (بصيغة `sha256sum`: البصمةُ ثمّ اسمُ الملف)،
وصار الاختبارُ يقرؤها من هناك بـ`/^([0-9a-f]{64})\s/`. لم تتغيّر أيٌّ من تأكيداتِ الاختبار: البصمةُ مُعرَّفة، وDER SHA-256 للشهادةِ
يساويها، وحقلُ الموضوعِ يحوي `CN=Supabase Root 2021 CA`، والشهادةُ شهادةُ CA.

**القياس (محلّيّ، node 20 `crypto.X509Certificate`):**
- DER SHA-256 للشهادة = `807025ad50d4ed219d2c9c7d299c004f824eb00cf7f65afef607d07b72e6cafa`، وهي القيمةُ نفسُها التي كانت في `legacy-tls-activate.py:50`.
- التعبيرُ النمطيُّ على الملفِّ الجديد يُخرجُ القيمةَ نفسَها.
- **غيرُ المقيس محلّيًّا:** شوطُ vitest الكامل (لا `node_modules`)؛ يقيسُه CI في `test` على هذا الرأس.

**لماذا لم تُحذَف الشهادة:** يستعملُها كلُّ تجمّعِ اتصالاتٍ في `packages/resilience` للتحقّقِ من TLS أمامَ Supabase، ولا علاقةَ لها بـLegacy.
