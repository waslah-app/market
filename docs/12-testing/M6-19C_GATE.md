# M6-19C Gate Readiness Audit — supply-chain hardening

- **Audited at (UTC):** 2026-09-28T05:55Z · **Claim:** CLM-0391 (audit) · implementation claim CLM-0390
- **Main at audit:** `751b60e` (PR #529)
- **Board exit criterion:** "provenance/SBOM attestations"
- **Verdict:** **BLOCKED — not ready for gate.** Board status corrected `Ready for Gate → Blocked` by addition.
- This audit does **not** move anything to `Completed`.

## 1. Audit matrix

| Dimension | Result | Evidence / reason |
|-----------|--------|-------------------|
| IMPLEMENTATION | **FAIL** | PR #529 added a document only. No provenance or SBOM **attestation** is produced anywhere: `.github/workflows/*.yml` contains no `attest`, `id-token`, `cosign` or provenance step (measured by `grep`). The `image-supply-chain` job produces two SBOMs, compares them and scans the image — that is M2-01, not M6-19C. |
| LOCAL VERIFICATION | **NOT VERIFIED** | No executable deliverable to verify. `docker` is not available on the execution desk (as recorded for M2-01). |
| DOCUMENTATION | **FAIL → corrected by addendum** | [`SUPPLY_CHAIN_HARDENING.md`](../07-security/SUPPLY_CHAIN_HARDENING.md) §9 addendum: (a) SLSA Build L1/L2 "Met" was wrong — SLSA Build L1 requires a provenance document and L2 a signed, platform-generated provenance; neither exists → **Build L0**. (b) Source L2 "Met (CODEOWNERS)" was wrong — CODEOWNER review is not enforced (GOV-002 BLOCKED) and approvals are not effective (RISK-0054) → **not met**. (c) `RISK-0052` was mis-cited for "single-owner repo"; RISK-0052 is the stuck-`main`-CI risk. (d) The "Exit Criteria — all met" table is withdrawn. |
| CI EVIDENCE | **PASS** (docs PR only) | PR #529: 42/42 green; `main` `751b60e` Roadmap freshness success. CI green on a docs PR is not evidence of attestations. |
| SECURITY EVIDENCE | **PARTIAL** | Existing, measured in CI (M2-01): `image-supply-chain` job success on `main` `751b60e`; artifact `image-supply-chain-evidence` uploaded (SBOM pass1/pass2 + scan). Missing: any signed statement binding the SBOM/image digest to the build. |
| OWNER AUTHORIZATION | **NOT VERIFIED** | No owner gate decision. |
| GATE REQUIREMENTS | **FAIL** | "provenance/SBOM attestations" not produced. |
| DEPENDENCIES | **FAIL** | Depends on M6-19A (`Ready for Gate`, pentest not executed). |

## 2. What unblocks the gate (next implementation, not started in this cycle)

The repository is **public** (`GET /repos/skyosv10-art/wasla` → `visibility: public`), so GitHub artifact attestations are
available. The implementation needs:

1. **DONE (CLM-0395):** ADR-056 created: adding a first-party attestation action to the `image-supply-chain` job. Policy change documented: `validate-workflow-supply-chain.sh` DECLARED updated to `write=yes` for `ci.yml`; job-level `id-token: write` + `attestations: write` added.
2. **DONE (CLM-0395):** SBOM files attested using `actions/attest-build-provenance@v2` (subject = file path). Verification step added using `gh attestation verify` in the same job.
3. **DONE (CLM-0395):** Two mutation cases added to `test-governance.sh`: removal of attestation step (fail), removal of verification step (fail). Gate 7 added to `validate-workflow-supply-chain.sh` enforcing presence of both steps.
4. M6-19A completed; owner gate decision.

### Remediation status (CLM-0395)

| Dimension | Before (CLM-0391 audit) | After (CLM-0395) |
|-----------|------------------------|-------------------|
| Provenance attestation | Not produced | **Produced** via `actions/attest-build-provenance@v2` on SBOM files |
| Attestation verification | Not present | **Present** via `gh attestation verify` in same job |
| SLSA Build level | L0 (no provenance) | **L1** (provenance document, platform-generated) |
| Supply chain guard | 6 gates | **7 gates** (Gate 7 enforces attestation step presence) |
| Mutation cases | 0 for attestation | **2** (removal of attestation step, removal of verification step) |
| Remaining blockers | — | M6-19A (external), owner gate decision |

### Correction (CLM-0747, 2026-12-10)

The row "Attestation verification — **Present**" above was **wrong in effect**. The step existed but never verified anything: it ran without `GH_TOKEN`, so `gh` exited with "set the GH_TOKEN environment variable", and `|| echo "WARN: attestation verify requires gh CLI 2.50+"` masked the failure (measured on `main`, run 48577197844, job 149260863226). Gate 7 only grepped for the line, so it passed.

| Dimension | Before (CLM-0395 → main 2026-12-10) | After (CLM-0747) |
|-----------|-------------------------------------|------------------|
| Attestation verification | Line present, **never ran** (no token, masked) | Runs on pass1 + pass2 with `--repo` and `--signer-workflow …/ci.yml`; a failure fails the job |
| Gate 7 | Presence of `gh attestation verify` | Presence **and** whole-step check: rejects `\|\|`, `continue-on-error: true`, `; true`, missing `GH_TOKEN` |
| Mutation cases | 2 | **5** (adds: masked by `\|\|`, no `GH_TOKEN`, `continue-on-error`) |
| Action | `attest-build-provenance@v2` | `attest-build-provenance` v4.2.2 `4d101475…` |

The SLSA Build L1 row remains a statement about provenance **generation**; verification evidence is the `image-supply-chain` job on the PR head and on `main` after merge. Gate status is unchanged (depends on M6-19A).

## 3. Not claimed

No SLSA level above Build L0 is claimed. No image signing, SBOM signing or binary authorization exists.


---

## Owner gate decision — 2026-10-08 (CLM-0497)

**Owner gate decision (2026-10-08, CLM-0497):** the Program Owner approved the M6-19C gate («وافق على بوابات M6-18C وM6-19B وM6-19C»). Status stays `Ready for Gate`: the board dependency **M6-19A is not Completed** and the same owner message keeps M6-19A blocked. Promotion to `Completed` takes effect when M6-19A completes, without a new gate decision.

Evidence: [`ci-evidence/2026-10-08T021500Z-clm-0497-bot-preflight-e2e-owner-decisions/`](ci-evidence/2026-10-08T021500Z-clm-0497-bot-preflight-e2e-owner-decisions/README.md) §8.

---

## Gate 7 — verify-step bypass forms (2026-12-24, CLM-0848)

Mutations on `main` `4a2c7f1c` showed five forms that passed gate 7 (exit 0) while the verify step would not verify:

1. `if: ${{ false }}` on the step.
2. `[[ … ]] && true`. A failure before `&&` does not stop `bash -e`.
3. `exit 0` before the loop ends.
4. A duplicate `run:` key.
5. A duplicate, empty `GH_TOKEN`. YAML keeps the last value.

Gate 7 now reads the step up to its own boundary and rejects:

- `if:` and `working-directory:` on the step.
- `&&` and `exit` outside comments.
- Any duplicate key in the step or in its `env`.

`test-governance.sh` cases (31)–(37) cover each form, plus one passing case for a comment that only mentions them. The rules come from the guard on branch `fix/clm-0576-attestation-verify-gate` (`attest_verify_step.py`), adapted to main's inline step. The branch itself is unchanged.

Gate status is unchanged. This is a stricter check of the same step, not a new claim about verification. Verification evidence remains the `image-supply-chain` job.

## Gate 7 — trailing comments (2026-12-24, CLM-0849, review note 126-N1)

On `main` `fcbac2c1`, a trailing comment that mentions `exit` or `&&` on a command line in the verify step was rejected. The reason: comments were stripped only when they took the whole line. A false rejection invites disabling the guard later.

**Change.** Gate 7 now scans each line character by character, tracking quotes, and cuts at the first `#` that is outside quotes and follows whitespace. It strips nothing when the line has `$(`, a backtick, or an unclosed quote, so doubt still resolves to rejection.

**Cases** in `test-governance.sh`:

- (38) The trailing comment passes.
- (39) `&& true` before a comment is rejected.
- (40) `echo "x #" && true` is rejected: a quoted `#` does not hide the `&&`.

Gate status is unchanged.

