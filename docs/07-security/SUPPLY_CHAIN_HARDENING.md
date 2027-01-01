# Supply Chain Hardening — M6-19C

**Last Updated:** 2026-09-28  
**Authority:** M6-19C  
**Depends on:** M6-19A (Ready for Gate)

---

## 1. Overview

This document defines the supply chain hardening controls, provenance
attestation procedures, and SBOM verification pipeline for the WASLA MARKET
platform. It builds on the container image supply chain established in M2-01.

### Current Supply Chain Posture

| Control | Status | Evidence |
|---------|--------|----------|
| Container image build | Implemented | M2-01 (Dockerfile, build-image.sh) |
| Tool pinning (SHA256) | Implemented | M2-01 (tool-pins.env) |
| SBOM generation (CycloneDX) | Implemented | M2-01 (generate-sbom.sh) |
| SBOM comparison | Implemented | M2-01 (compare-sbom.sh) |
| Vulnerability scanning | Implemented | M2-01 (scan-image.sh) |
| Image contract verification | Implemented | M2-01 (verify-image-contract.sh) |
| Entry point dry-run | Implemented | M2-01 (entry-dryrun.mjs) |
| CI supply chain job | Implemented | M2-01 (image-supply-chain job) |
| Production dependency guard | Implemented | M0-43 (check 22) |
| Dependency audit | Implemented | M0-06 (check 9) |
| Base image pinning | Implemented | M2-01 (SHA256 digest) |
| Non-root user | Implemented | M2-01 (USER node) |
| pnpm from packageManager | Implemented | M2-01 (no global install) |

---

## 2. Supply Chain Pipeline Design

### 2.1 Build Pipeline (CI)

The supply chain pipeline runs as the `image-supply-chain` job in CI:

```
┌─────────────┐    ┌─────────────┐    ┌─────────────┐    ┌─────────────┐
│ Build Image │ →  │ Verify Image│ →  │ Generate   │ →  │ Compare    │
│ (Docker)    │    │ Contract    │    │ SBOM       │    │ SBOM       │
│             │    │ (id -u,     │    │ (CycloneDX)│    │ (purl set)  │
│             │    │ entrypoint) │    │            │    │            │
└─────────────┘    └─────────────┘    └─────────────┘    └─────────────┘
                                                                │
┌─────────────┐    ┌─────────────┐                               │
│ Scan Image  │ ←  │ Reject on   │ ←─────────────────────────────┘
│ (trivy)     │    │ Diff       │
│ HIGH/CRIT   │    │            │
└─────────────┘    └─────────────┘
```

### 2.2 Build Provenance

Each build produces:

1. **Container image** — built from `Dockerfile` with pinned base image
2. **SBOM** — CycloneDX JSON, generated inside the image
3. **Build log** — CI job output with all steps
4. **Base image digest** — SHA256 of the pinned base
5. **Tool versions** — from `tool-pins.env` (SHA256-pinned)

### 2.3 Base Image Integrity

The Dockerfile uses a pinned base image with SHA256 digest. The digest is
verified at build time. The base image includes:

- Node.js version matching `NODE_VERSION` in CI
- pnpm installed from `packageManager` field (no global install)
- Non-root user (`USER node`)
- No development dependencies in the runtime layer (RISK-0047 — `tsx` required)

---

## 3. SBOM Management

### 3.1 SBOM Generation

SBOMs are generated using CycloneDX format via `scripts/container/generate-sbom.sh`.
The SBOM includes:

- All packages installed in the container image
- Package URLs (purls) for each dependency
- Package versions (exact, not ranges)
- License information (where available)

### 3.2 SBOM Comparison

`scripts/container/compare-sbom.sh` compares two SBOMs by purl set. This detects:

- New dependencies introduced between builds
- Removed dependencies (potential breaking changes)
- Version changes in existing dependencies

### 3.3 SBOM Storage

SBOMs should be stored as CI artifacts for each release. The retention period
is the same as the release artifact retention.

---

## 4. Provenance Attestation Procedure

### 4.1 SLSA Framework Alignment

The supply chain aligns with SLSA (Supply-chain Levels for Software Artifacts):

| SLSA Level | Requirement | Status |
|------------|-------------|--------|
| Build L1 | Build provenance documented | Met (CI job + build log) |
| Build L2 | Hosted build platform | Met (GitHub Actions) |
| Build L3 | Hardened build platform | Partial (GitHub Actions with OIDC) |
| Source L1 | Version controlled source | Met (Git, GitHub) |
| Source L2 | Verified history | Met (branch protection, CODEOWNERS) |
| Source L3 | Two-party review | Not met (single-owner repo — RISK-0052) |

### 4.2 Provenance Evidence Collection

For each release candidate:

1. Record the Git commit SHA
2. Record the CI run ID
3. Record the container image digest
4. Record the SBOM hash
5. Record the base image digest
6. Store all in `docs/12-testing/ci-evidence/<release-tag>/`

### 4.3 Artifact Verification

Before deploying to production:

1. Verify the container image digest matches the provenance record
2. Verify the SBOM hash matches the provenance record
3. Verify no HIGH/CRITICAL vulnerabilities (scan-image.sh)
4. Verify the image contract (verify-image-contract.sh)
5. Record verification result in evidence directory

---

## 5. Vulnerability Management

### 5.1 Scanning

`scripts/container/scan-image.sh` scans the container image using `trivy`.
The scan rejects images with HIGH or CRITICAL vulnerabilities that have
available fixes.

### 5.2 Exception Process

Vulnerabilities without available fixes (e.g., Go stdlib in esbuild binary)
are documented as exceptions in `docs/07-security/IMAGE_VULN_EXCEPTIONS.yaml`
with:

- CVE ID
- Severity
- Affected package
- Reason for exception
- Expiry date
- Mitigation

### 5.4 GitHub alerts vs. the installed tree (measured 2026-12-06)

The dependency graph read **24 open alerts**, all `vite`, all `development`, 8 per app
(`admin-portal`, `customer-mini-app`, `driver-mini-app`). The lockfile already resolved
`vite@6.4.5` (the first fixed version for every one of those advisories is 6.4.4), forced by
`pnpm.overrides`, so `pnpm audit` reported **zero known vulnerabilities** in the full tree and in
the production tree. The alerts came from the **declared range** in each app's manifest
(`^5.4.11`, which spans vulnerable releases), not from the installed version.

The fix is alignment, not silence: the three app manifests now declare `^6.4.4`, matching what is
actually installed, and the overrides stay justified in §11. Using an override alone to hide a
manifest/resolution mismatch would leave the declared contract lying about what the app accepts.

### 5.3 Dependency Audit

`scripts/checks/validate-dependency-audit.sh` (check 9) runs `pnpm audit` on
the dependency tree. The check enforces:

- Production tree: 0 vulnerabilities (no exceptions)
- Development tree: vulnerabilities must have owner and expiry date
- `pnpm.overrides` must be justified in text

---

## 6. Supply Chain Hardening Roadmap

### Already Implemented (M2-01)

- Container image build with pinned base
- Tool pinning with SHA256
- SBOM generation (CycloneDX)
- SBOM comparison
- Vulnerability scanning
- Image contract verification
- CI supply chain job
- Production dependency guard

### M6-19C Deliverables

- This document (supply chain hardening plan)
- Provenance attestation procedure
- SLSA alignment assessment
- SBOM management procedure
- Vulnerability exception process (already documented in IMAGE_VULN_EXCEPTIONS.yaml)

### Future Hardening (Post-Launch)

- Image signing (cosign/sigstore)
- SBOM signing
- SLSA Build L3 (hardened build platform with OIDC)
- Binary authorization (deploy only signed images)
- Dependency pinning at lockfile level (already done via pnpm-lock.yaml)

---

## 7. Exit Criteria

The exit criteria for M6-19C is **provenance/SBOM attestations** — meaning:

1. The supply chain pipeline is documented (this document)
2. SBOM generation and comparison are in CI (already done in M2-01)
3. Provenance attestation procedure is defined (§4)
4. Vulnerability exception process is documented (§5.2)
5. SLSA alignment is assessed (§4.1)

### Current Status

| Criterion | Met | Evidence |
|-----------|-----|----------|
| Pipeline documented | Yes | This document |
| SBOM in CI | Yes | M2-01 (image-supply-chain job) |
| Provenance procedure | Yes | §4 |
| Vulnerability exceptions | Yes | IMAGE_VULN_EXCEPTIONS.yaml |
| SLSA assessment | Yes | §4.1 |

Status: Ready for Gate (§9 — owner decision to Completed).

---

## 8. References

- [CONTAINER_IMAGES.md](../08-infrastructure/CONTAINER_IMAGES.md) — Container image documentation (M2-01)
- [IMAGE_VULN_EXCEPTIONS.yaml](IMAGE_VULN_EXCEPTIONS.yaml) — Vulnerability exceptions
- [RISK_REGISTER.md](RISK_REGISTER.md) — RISK-0047 (dev deps in image), RISK-0048 (missing start cmd)
- [PENTEST_PLAN.md](PENTEST_PLAN.md) — Pentest plan (M6-19A)
- [ACCESS_SECRET_AUDIT_REVIEW.md](ACCESS_SECRET_AUDIT_REVIEW.md) — Access/secret/audit review (M6-19B)

---

## 9. Audit addendum — 2026-09-28T05:55Z (CLM-0391)

Added by the gate readiness audit ([`M6-19C_GATE.md`](../12-testing/M6-19C_GATE.md)). Nothing above is deleted; the
statements below **override** the ones they name.

1. **§4.1 SLSA table is corrected.** Build L1 requires a provenance document describing the build, and Build L2 a signed
   provenance generated by the hosted platform. The workflow produces neither (no `attest`/`id-token`/`cosign` step exists).
   → **Build L0**. Source L2 "Met (branch protection, CODEOWNERS)" is wrong: CODEOWNER review is not enforced (GOV-002 BLOCKED)
   and merges with 0 approvals succeeded (RISK-0054) → **not met**.
2. **`RISK-0052` was mis-cited** as "single-owner repo". RISK-0052 is the stuck-`main`-CI concurrency risk. The single-reviewer
   situation is tracked by GOV-002 and RISK-0054.
3. **§6 "M6-19C Deliverables" / §7 "Exit Criteria — all met" / "Ready for Gate" are withdrawn.** The exit criterion is
   "provenance/SBOM attestations"; none is produced. What exists and is measured in CI is the M2-01 pipeline (SBOM ×2, purl
   comparison, scan, image contract). Gate verdict: **BLOCKED**; the implementation path is in `M6-19C_GATE.md` §2.


## إضافةُ اعتمادٍ داخليٍّ: `@wasla/core-client` في marketplace (CLM-0731)

`services/marketplace/package.json` صارَ يعتمدُ على الحزمةِ الداخليةِ `@wasla/core-client` (`workspace:*`).
هذه ليست حزمةً خارجيةً جديدةً ولا تزيدُ سطحَ التوريد: تُبنى من الشجرةِ نفسِها، ولا تجلبُ أيَّ حزمةٍ من السجلِّ
العامِّ لم تكن في `pnpm-lock.yaml` أصلًا (فرقُ القفلِ ثلاثةُ أسطرٍ: `link:` واحد). الحزمةُ كانت مراجَعةً في
CLM-0703 وتُستخدمُ اليومَ في `services/customers` و`services/delivery`، فالمخاطرُ تُقاس بنفسِ ضوابطِها:
لا `postinstall`، ولا اتصالَ شبكيًّا في زمنِ البناءِ، والعميلُ يُصادِقُ CORE برمزِ خدمةٍ لا يُسجَّل.

## ترقياتُ الإصدارِ الفرعيِّ والترقيعِ — 2026-12-10 (CLM-0749)

بدلَ Dependabot #17 (مجموعة npm-minor-patch)، مُعادٌ بناؤها على `main` الحاليِّ وقفلٌ مُعادُ الحلِّ:

| الحزمة | من | إلى | ملاحظة |
|---|---|---|---|
| `pg` | 8.23.0 | 8.23.1 | ترقيع |
| `fastify` | 5.12.7 | 5.12.8 | ترقيع |
| `tsx` | 4.23.12 | 4.23.15 | ترقيع، أداةُ تطوير |
| `drizzle-orm` | 0.45.2 | 0.45.4 | ترقيع |
| `drizzle-kit` | 0.28.1 (بعضُ الخدمات) | 0.31.11 | **0.x: الفرعيُّ قد يكسر** — قيسَ في الخدماتِ الخمسَ عشرةَ ذاتِ `drizzle.config.ts`: `check` = «Everything's fine» فيها كلِّها؛ و`generate` يكتبُ هجرةً في 13 منها **على `main` قبلَ الترقيةِ بالمحتوى نفسِه** (انجرافٌ سابقٌ في اللقطاتِ لا تُحدِثُه الترقية، ولا يمسُّ مسارَ التشغيلِ الذي يطبّقُ `schema.sql`؛ مسجَّلٌ في `MIGRATION_OWNERS.md`، CLM-0752) |
| `@axe-core/playwright` | 4.13.0 | 4.14.1 | اختباراتُ الوصوليّة |
| `@playwright/test` | 1.63.0 | 1.65.2 | اختباراتٌ طرفيّة |

**الدليل:** `pnpm audit` = لا ثغراتٍ معروفة؛ `pnpm -r typecheck` خرجَ 0؛ `bash scripts/run-tests.sh` = «الشِّقّانِ نجحا (59 متوازيةً · 16 مُسلسَلةً)» خرجَ 0. لا حزمةَ جديدةً في الشجرة، ولا `postinstall` جديد.

## vitest 5 · zustand 5 · jest-dom 8 — 2026-12-11 (CLM-0757)

- `vitest` 5.1.2 (devDependency في كلِّ الحزم، ومنها `packages/authz-policy` و`packages/service-auth` و`services/identity`): أداةُ اختبارٍ لا تدخلُ صورةَ الإنتاج؛ لا تتغيّرُ شيفرةُ الصلاحياتِ ولا سياساتُها.
- `zustand` 5.1.0 (اعتماديّةُ تشغيلٍ في التطبيقاتِ الثلاثة): لا اعتماديّاتٍ تشغيليّةً عابرةً جديدة؛ الإصدارُ منشورٌ من المستودعِ الرسميّ `pmndrs/zustand`.
- `@testing-library/jest-dom` 8.0.0 (devDependency): يشترطُ `vitest >=5 <6` و`@testing-library/dom >=10` (10.4.2 مُثبَّتة).
- القفلُ يُثبِّتُ السلامةَ (`integrity`) لكلِّ حزمةٍ، و`pnpm install --frozen-lockfile` في CI يرفضُ أيَّ انحراف.

## وقتُ التشغيلِ Node 26 والإصداراتُ الكبرى — 2026-12-11 (CLM-0754)

**السبب:** Node 20 خارجَ الدعمِ منذ 2026-04-30 ولا يتلقّى إصداراتِ أمان، وكانَ القيدَ الوحيدَ المقيسَ وراءَ تجاهلاتِ CLM-0750 ووراءَ إخفاقِ Dependabot #46/#48/#49/#50. Core انتقلَ إلى Node 26 في wasla-core#72.

| البند | من | إلى | ملاحظة |
|---|---|---|---|
| Node (CI `NODE_VERSION` في 11 سيرَ عمل، حاوياتُ `db-integration`، `Dockerfile`، Terraform `build_env`) | 20.20.1 | 26.15.0 (LTS «Lithium») | `node:26.15.0-alpine@sha256:86e5f875…424e`؛ `engines.node` = `>=26.0.0`. سيرا البوابةِ المثبَّتانِ بالبصمة (`doc-gate.yml` · `doc-gate-integrity.yml`) يبقيانِ على Node 20 لأنّهما يشغّلانِ `node --test` وحدَه، كما في Core |
| `corepack` | مُرفَقٌ بـNode | `corepack@0.37.0` عبرَ `npm install -g` قبلَ `corepack enable` | Node ≥25 لا يُرفِقُه. في الصورةِ: طبقةُ البناءِ وحدَها؛ طبقةُ التشغيلِ تبقى بلا npm ولا corepack |
| `react` · `react-dom` | 18.3.1 | 19.3.1 | #46 رفعَ `react` دونَ `react-dom` فانكسرَ؛ هنا الاثنانِ و`@types/react` 19.3.3 · `@types/react-dom` 19.3.0. تعديلان: `import type { JSX }` في `Earnings.tsx`، و`act()` حولَ تقديمِ المؤقّتاتِ الوهميّةِ في `MyOrders.test.tsx` (React 19 يُثبِّتُ التحديثَ عبرَ مُجدوِلِه) |
| `jsdom` | 25.0.1 | 31.2.0 | `engines` ‎`^22.22.2 \|\| ^24.15.0 \|\| >=26`؛ و`execArgv: ["--no-experimental-webstorage"]` في إعدادِ vitest للتطبيقاتِ الثلاثة لأنّ `localStorage` الخاصَّ بـNode ≥25 يحجبُ Storage الخاصَّ بـjsdom (قِيسَ: `session.test.ts` يفشلُ بدونِه) |
| `vite` (+ `pnpm.overrides.vite`) · `@vitejs/plugin-react` | 6.4.5 · 4.7.0 | 8.4.2 · 6.3.1 | التثبيتُ القسريُّ يتبعُ البيانَ (`^8.4.2`) كي لا يُعلِنَ البيانُ مدىً والقفلُ آخر؛ مبرِّرُه الأصليُّ (أقلُّ إصدارٍ مُصلَحٍ لثغراتِ vite) قائمٌ |
| `i18next` · `react-i18next` | 26.7.2 · 15.7.4 | 27.2.12 · 18.0.3 | `react-i18next` 18 تشترطُ `i18next >=27.0.1` و`node >=22` |
| `@testing-library/jest-dom` | 6.10.0 | 7.0.1 | 8.x تبقى متجاهَلةً (تشترطُ vitest 5) |
| `json-schema-to-typescript` | 15.0.4 | 16.0.0 | أداةُ توليد، `engines >=16` |
| `@types/node` | ^20 | ^26.6.12 | يتبعُ وقتَ التشغيلِ الجديد (61 بياناً) |

**الدليل (Node 26.15.0 محلّيّاً):** `pnpm audit` = لا ثغراتٍ معروفة؛ `validate-dependency-audit.sh` نظيف (7 تثبيتاتٍ قسريّةٍ مبرَّرة)؛ `pnpm -r typecheck` = 0؛ `pnpm -r build` = 0؛ `bash scripts/run-tests.sh` = «الشِّقّانِ نجحا (59 متوازيةً · 16 مُسلسَلةً)». الحكمُ لـCI على الطلب (بما فيه e2e المتصفّحِ وصورةُ الحاوية).

### 5.6 ترقياتُ Dependabot الترقيعيّةُ التطويريّة (سجلّ)

| التاريخ | الطلب | الحزمة | من → إلى | النطاق | الحكم |
| --- | --- | --- | --- | --- | --- |
| 2026-12-14 | #62 (`CLM-0767`) | `@playwright/test` | 1.65.2 → 1.66.0 | `apps/admin-portal`، `apps/customer-mini-app`، `apps/driver-mini-app` (devDependency) + `pnpm-lock.yaml` | فرقٌ مراجَع؛ تطويريّةٌ فقط، لا تبعيّةَ إنتاجٍ تغيّرت. |
| 2026-12-21 | #106 (`CLM-0826`) | `fastify` · `tsx` · `i18next` · `@playwright/test` · `@types/react` · `jsdom` · `vite` (+ `pnpm.overrides.vite`) | 5.12.8→5.12.10 · 4.23.15→4.23.16 · 27.2.12→27.2.13 · 1.66.0→1.66.1 · 19.3.3→19.3.4 · 31.2.0→31.3.0 · 8.4.2→8.4.4 | ملفاتُ `package.json` للتطبيقاتِ والبوتاتِ والحزمِ والخدماتِ + `pnpm-lock.yaml` + `package.json` الجذر (التثبيتُ القسريُّ لـ`vite`) | فرقٌ مراجَع؛ `fastify` تشغيلٌ (إصدارٌ أمنيٌّ بحسبِ وصفِ الطلب)، والباقي تطويريّ. مبرِّرُ التثبيتِ القسريِّ لـ`vite` قائمٌ (قسمُ CLM-0749)، ورُفعَ ليطابقَ البيانَ والقفل. |
| 2026-12-31 | #171 (`CLM-0905`) | `js-yaml` (`pnpm.overrides["js-yaml@4"]`) | 4.3.2 → 4.3.3 | `package.json` (override) + `pnpm-lock.yaml`؛ شجرةُ التطويرِ وحدَها (`json-schema-to-typescript`، `openapi-typescript`) | يغلقُ GHSA-2xrw-5p2q-h55j (high، نُشرت 2026-12-30T21:02Z) التي أسقطت `verify` على main `e55ec084`؛ شجرةُ الإنتاجِ نظيفةٌ قبلَ وبعد. |

## رابطُ مساحةِ عملٍ داخليّ في `partners-e2e` — 2026-12-30 (CLM-0896)

- **التغيير:** أُضيف `"@wasla/service-auth": "workspace:*"` إلى `dependencies` في `packages/partners-e2e/package.json`، ومعه ثلاثةُ أسطرٍ في `pnpm-lock.yaml` (`link:../service-auth`).
- **السبب:** اختبارُ بوّابة الطور 14 (`phase14-exit-gate.e2e.test.ts`) يوقّع رموزَ خدمةٍ حقيقيّةً تحمل `obo`، بدل ترويسة `x-wasla-principal` التي لم تعد تُقرأ.
- **الأثرُ على سلسلة التوريد:** لا حزمةَ خارجيّةً جديدة، ولا إصدارَ تغيّر، ولا `postinstall` جديد. الرابطُ يشير إلى حزمةٍ داخل المستودع. و`partners-e2e` حزمةُ اختبارٍ لا تدخل صورةَ الإنتاج.
- **الدليل:** `pnpm install --frozen-lockfile` في CI يرفض أيَّ انحرافٍ بين البيان والقفل.

## إضافةُ اعتمادٍ داخليٍّ: `@wasla/channel-edge` في bot-runtime (CLM-0903)

صارَ `packages/bot-runtime/package.json` يعتمدُ على الحزمةِ الداخليّة `@wasla/channel-edge` (`workspace:*`)، ليعيدَ استعمالَ `createInMemoryKeyedRateLimiter` و`resolveClientAddress` بدلَ نسخةٍ ثانية. الحزمةُ ليست خارجيّةً ولا تجلبُ من السجلِّ العامِّ شيئًا لم يكن في `pnpm-lock.yaml`، وفرقُ القفلِ ثلاثةُ أسطر (`link:` واحد). ولا `postinstall` ولا اتصالَ شبكيًّا في زمنِ البناء.

## تصديرانِ فرعيّانِ في `@wasla/service-auth` (CLM-0904 · CLM-0920)

أضافَ `packages/service-auth/package.json` تصديرَينِ فرعيَّين: `./keyed-rate-limit` و`./ingress-rate-limit`. الملفّانِ داخلَ الحزمةِ نفسِها، فلا اعتمادَ جديدًا، خارجيًّا أو داخليًّا، ولا تغييرَ في `pnpm-lock.yaml`. و`packages/channel-edge/src/rate-limit.ts` يعيدُ تصديرَ الدلوِ من الموضعِ الجديد. الأثرُ على سلسلةِ التوريدِ صفر. سُجِّلَ هنا لأنّ `doc-gate` يصنّفُ كلَّ `package.json` «تغييرَ اعتماديات» (R10-169-01).
