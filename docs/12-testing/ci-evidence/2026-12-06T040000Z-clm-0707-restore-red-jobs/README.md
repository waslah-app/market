# CLM-0707 · M8-06 — Restoring the three red WASLA CI jobs on `main`

**Date:** 2026-12-06 · **Branch:** `ci/clm-0707-restore-red-jobs` · **Base:** `main@0b66e021`
**Environment:** test/CI only. No production change, no secret read or set, no deploy.

## 1. Baseline (measured, not assumed)

WASLA CI on `main@0b66e021` (run `47601183231`, same failure set as the handover baseline run `47377674877`):
`governance-guard` ✗ · `verify` ✗ · `image-supply-chain` ✗ — all other 38 jobs green.
Normalised failure lines: [`raw/baseline-failed-lines-run-47601183231.txt`](raw/baseline-failed-lines-run-47601183231.txt).

| Job | Root cause (measured) |
| --- | --- |
| `governance-guard`, `verify` — check 9 | `pnpm audit --prod`: `i18next@23.16.8` GHSA-6jcc-5g8w-32mx (moderate, fix >=26.3.4) in the production tree of the three apps; full tree: `ws@8.21.3` GHSA-37g9-w4hg-h9qr (high, fix >=8.23.0) via `jsdom@25`. |
| `governance-guard`, `verify` — check 10 | 26 risks with a lapsed `review:` date; and all §11 override expiries (2026-11-25) lapsed, so gate 3 (risk review must precede exception expiry) would also fail once the dates were touched. |
| `governance-guard`, `verify` — check 23 | `validate-platform-branch-freshness.sh` defaulted to the **previous repository** slug `skyosv10-art/wasla` (HTTP 404 since the move), so reading open PRs failed and the check correctly failed closed in CI. Once fixed it found one real stale branch: `fix/clm-0576-attestation-verify-gate`. |
| `verify` — `test-governance.sh` | Two cases ("the real register passes", "verify-governance runs in git context") fail only because checks 9/10 fail on the real tree. Not a defect of the suite. |
| `image-supply-chain` | Trivy: `ws (package.json) CVE-2026-140009 HIGH 8.21.3 → 8.23.0` inside the image ([`raw/baseline-trivy-ws.txt`](raw/baseline-trivy-ws.txt)). |

**Note on "T2 self-test 15/16 (S12 CUSTOMER_BOT_TOKEN)":** those lines appear in `verify` as `caught by: T2 local self-test failed: …` under `✓` mutation cases of the deploy-target guard. They are mutation tests proving the guard rejects a broken preflight — **expected failures, not a real failure**. No secret is needed and nothing was changed there.

## 2. Fix (no gate weakened, no permanent exemption)

- `i18next` `^23.15.2` → `^26.3.4` (resolved 26.7.2) in `apps/admin-portal`, `apps/customer-mini-app`, `apps/driver-mini-app`. `react-i18next@15.7.4` peer range is `>=23.4.0`, so it stays.
- `pnpm.overrides`: `ws@8` `^8.23.0` (resolved 8.23.1), justified in `SECURITY_RULES.md` §11 and mapped to RISK-0004.
- `pnpm.overrides.vitest` removed (its §11 reason — `^2.1.0` ranges in 39 packages — no longer exists; every package declares `^4.1.12`; resolution unchanged at 4.1.12).
- Remaining overrides re-measured one by one (remove alone → re-audit): `vite`, `esbuild`, `js-yaml@4` still required; `fast-uri@3`, `fast-uri@4`, `brace-expansion@2` kept as floors. Expiries renewed to 2027-03-05; RISK-0004 review 2027-01-05.
- 26 lapsed risks re-reviewed by addition (`RISK_REGISTER.md`, each line ends with "Review 2026-12-06 (CLM-0707 · M8-06, by addition)"). Production/LegacyHost-dependent risks (0058, 0066–0069, 0072) were **not re-measured** — no operational mandate — and are flagged as owner actions. The four `accepted` risks (0005, 0006, 0008, 0064) moved to `open`: an expired owner acceptance is not renewed by an agent.
- Check 23: repo slug defaults to `$GITHUB_REPOSITORY`, then `uxxxug/wasla-market` (same fix in `ci-evidence.sh` and `merge-on-approved-head.sh`; `audit-ci-verdicts.sh` deliberately keeps the previous-repository default because the rows of `CI_VERDICT_AUDIT.md` are historical runs of that repository — switching it was measured to produce 15 false `no_verdict` failures in check 15). The fail-closed behaviour is unchanged. The stale branch is declared in `BRANCH_EVIDENCE.md` as held work (old PR #730, HOLD pending owner key-rotation evidence); deleting or reopening it is an owner decision.
- `STATE_SYNC_RULE.md` §11 corrected by addition: `main` has no classic protection (404), no `enforce_admins`, no enforced CODEOWNERS review; the only enforcement is Ruleset `28847702` with required checks `doc-gate`, `doc-gate-selftest`, `roadmap`.

## 3. Measurements after the fix (local, this branch)

- [`raw/pnpm-audit-prod.txt`](raw/pnpm-audit-prod.txt): `No known vulnerabilities found` · [`raw/pnpm-audit-full.txt`](raw/pnpm-audit-full.txt): `No known vulnerabilities found` · [`raw/resolved-versions.txt`](raw/resolved-versions.txt).
- Apps (typecheck + vitest): admin-portal 101/101 · customer-mini-app 133/133 · driver-mini-app 159/159.
- `validate-dependency-audit.sh` ✓ · `validate-risk-register.sh` ✓ (73 risks, 7 exceptions mapped) · `validate-platform-branch-freshness.sh` (CI mode) ✓.
- CI verdict on the PR and on `main` after merge: recorded in `TASK_LOG.md` (CLM-0707) and in the follow-up claim that documents adding the three jobs to the ruleset.
