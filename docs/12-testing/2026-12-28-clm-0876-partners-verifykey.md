# CLM-0876 — `verifyKey` in partners: constant-time comparison + regression test

- **Date:** 2026-12-28 · **Owner:** @vvxuu (agent:perplexity) · **Base:** `origin/main` `a0f39e9f469ea93c572ca733941c6f1a17355834`
- **File:** `services/partners/src/domain/credentials.ts` (`verifyKey`, previously line 25–27: `hashKey(plaintext) === storedHash`).

## Measured impact (before fixing)

| Fact | How it was established |
|---|---|
| `verifyKey` has **no production caller**; only `credentials.unit.test.ts` calls it. | `rg -n "verifyKey" services --type ts` |
| The credential lookup that exists (`findByHash`, `WHERE key_hash = $1`) also has **no caller** outside its port and tests. | `rg -n "findByHash" services --type ts` |
| The compared values are SHA-256 digests of 256-bit random keys, so the caller does not control the digest prefix. | `generateApiKey()` |

Severity is therefore **Info (hardening)**, not an exploitable weakness today. The fix keeps any future caller safe.

## Change

`verifyKey` refuses a stored hash that is not 64 lowercase hex characters, decodes both digests, checks lengths, and compares with `crypto.timingSafeEqual`.

## Regression test (executed, vitest 5.1.2, isolated copy of the two files)

| Code | Result |
|---|---|
| New `credentials.ts` | 13/13 passed |
| `origin/main` `credentials.ts` | 12 passed, **1 failed**: `compares with crypto.timingSafeEqual, not ===` |

The behavioural cases (wrong length, non-hex, last-nibble difference) pass on both versions, because `===` already rejects them. Only the source-level assertion separates old from new. This is stated as it is, not as a timing measurement.

## CodeQL `js/insufficient-password-hash` on `hashKey` (triage)

CodeQL flags `hashKey` because the value comes from a function named `generateApiKey`. It is triaged as a **false positive**:

- The input is 32 bytes from `randomBytes`, not a human password. The stored `key_prefix` reveals 4 hex characters, leaving 240 bits.
- A slow KDF adds nothing against brute force at that entropy.
- The credential lookup is `WHERE key_hash = $1` on a `UNIQUE` column, which needs a deterministic, unsalted digest (ADR-055, Decision 4).

The algorithm is unchanged. A comment above `hashKey` records the reason in the code.
