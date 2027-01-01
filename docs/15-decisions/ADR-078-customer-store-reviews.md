# ADR-078: تقييماتُ العملاءِ للمتاجر — مدّةُ تعديلٍ قابلةٌ للضبط، ثمّ مسارٌ إداريّ، وسجلُّ تدقيقٍ كامل

**Status:** Accepted (engineering). Three items await the owner (see Open decisions). · **Amendment 1 (2026-12-13, CLM-0764):** open decision 1 is resolved by the owner (72 h); four gaps found in audit are recorded below — read the amendment before the open decisions.
**Date:** 2026-12-12
**Decider:** مالكُ البرنامج — «WASLA — MASTER COMPLETION EXECUTION DIRECTIVE» (2026-12-12)، بندُ التقييمات: «السماح بالتعديل أو السحب خلال مدة محددة. بعد انقضاء المدة، يلزم مسار مراجعة إدارية. ابنِ سجل تدقيق كاملًا. لا تخترع مدة زمنية؛ اجعلها إعدادًا قابلًا للضبط، وارفع القيمة الافتراضية المقترحة للمالك.»
**Related:** [ADR-076](./ADR-076-integration-through-wasla-core-ownership-freeze.md) (CORE owns reputation; `services/reputation` is frozen) · [Runbook](../14-runbooks/MARKETPLACE_REVIEW_SIGNAL_RELAY.md) · CLM-0760 · M5-16

## Context

- Under ADR-076, MARKET may not extend `services/reputation`; CORE owns scores and publishes `market.review.rated` / `market.review.retracted` v1 as the inputs MARKET sends.
- A first attempt (CLM-0759, branch `reputation/rating-amend-retract`) built the feature inside the frozen service. It was not merged and is kept as a reference only (`BRANCH_EVIDENCE.md`).
- MARKET had no place where a customer reviews a store. The review itself (stars, text, who wrote it) is MARKET data; the score derived from it is CORE's.

## Decision

- **D1 — Storage in `services/marketplace`.** Migration `0005_customer_reviews` adds three tables:
  - `customer_reviews` — one row per review; `status` `active|retracted`, `revision`, `submitted_at`, `revised_at`, `retracted_at`. A partial unique index allows one *active* review per (store, reviewer).
  - `customer_review_revisions` — append-only audit: revision n, action, actor type (`reviewer|admin`), actor public id, admin reason code, previous and new stars and text, time. CHECK constraints tie admin ⇔ reason code.
  - `customer_review_core_signals` — the outbox to CORE (see D6).
- **D2 — Self-service window is configuration, with no default in code.** `MARKETPLACE_REVIEW_REVISION_WINDOW_HOURS` (whole hours 1..8760; the bound is a typo guard, not policy), measured from the **first** submission so that amending never extends it. Absent ⇒ `CUSTOMER_REVIEW_REVISION_DISABLED` (422). Malformed ⇒ the service refuses to start. After the window ⇒ `CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED` (422, `details.window_hours`, `details.window_closed_at`).
- **D3 — Routes** (scopes `marketplace:customer-review:read|write|moderate`):
  - `GET /stores/{storeSlug}/customer-reviews` — paged, newest first, `status` filter.
  - `POST /stores/{storeSlug}/customer-reviews` — the reviewer is the token's `obo` beneficiary, never a body field. The store must be `approved`; its owner and active staff get `CUSTOMER_REVIEW_SELF_REVIEW` (422).
  - `POST …/{reviewId}/amend` and `/retract` — the reviewer only; anyone else gets `CUSTOMER_REVIEW_NOT_FOUND` (404, no existence leak).
  - `POST …/{reviewId}/admin-revisions` — `moderate` scope; the `obo` beneficiary is recorded as the administrator. Requires `reason_code` from a locked list: `reviewer_request_after_window`, `policy_violation`, `abusive_content`, `data_correction`. Works at any time, including with no window configured.
  - `GET …/{reviewId}/revisions` — `moderate` scope; the audit trail.
- **D4 — Optimistic concurrency.** Every revision carries `expected_revision`; the write is one conditional update, and the loser of a race gets `CUSTOMER_REVIEW_REVISION_STALE` (409, `details.current_revision`). A unique (review, revision) index is the second line of defence.
- **D5 — Retraction is final and non-destructive.** The row stays with `status = retracted`; further changes get `CUSTOMER_REVIEW_RETRACTED` (409). The customer may then submit a new review.
- **D6 — Signals to CORE.** A signal is written in the same transaction only when both `WASLA_CORE_ORGANIZATION_ID` is set and the store has `core_owner_identity_id`. Submit ⇒ `rated` for `review_id:1`; amend ⇒ `retracted` for the old reference, then `rated` for the new one; retract ⇒ `retracted`. Review text never leaves MARKET. A one-shot relay (`review-relay` script) sends them with the published builders, keeps per-review order, retries transient failures with capped exponential backoff, and dead-letters permanent rejections. Scheduling is the server's job.
- **D7 — Idempotency.** All four writes require `Idempotency-Key`; the fingerprint covers store, review, actor and input.

## Consequences

- `SERVICE_ROUTES` 176→182; `ENFORCED_OPERATIONS` 172→178; `ENFORCED_SCOPES` 137→140; `TOKEN_BOUND_OPERATION_COUNT` 45→49; seven new error codes (32 in total).
- Thirteen marketplace tables. The `.down.sql` drops the three tables and is the only destructive step; it is not run in production without an owner decision.
- Not built yet: customer and admin screens that call these routes (C-07a), and a live run against a production CORE.

## Open decisions (owner)

1. **Self-service window value.** Options:
   - (a) 24 h — short, close to the purchase, fewer late disputes.
   - (b) 72 h — the same span used elsewhere for ratings. Engineering suggestion, for one consistent span.
   - (c) 168 h — most lenient; more scores move after decisions were taken on them.
   Until set, only administrators can revise.
2. **Reason-code list** and **who holds `marketplace:customer-review:moderate`.** Changing the list is a contract change (OpenAPI, CHECK constraint, migration).
3. **Verified purchase.** Whether a review requires a delivered order from that store. Today any verified customer may review an approved store once.

## Amendment 1 — 2026-12-13 (CLM-0764, market audit)

Added after the fact; the text above is unchanged as the record of what was decided on 2026-12-12.

**Source:** owner directive «WASLA — MASTER ENGINEERING DIRECTIVE» §4.2 (ratings): a rating only after a completed, verified transaction; edit or withdraw within **72 h**; 72 h is an approved value and must stay centrally configurable; after the window, changes go through a documented administrative review; Market and Move Pro ratings are not mixed.

### A1 — Open decision 1 is resolved: 72 h

- The value is **72**. *Superseded in part by Amendment CLM-0765 (PR #60), once merged; until #60 merges, the code default on `main` stays `null`:* the first draft of this amendment kept the code default `null` and carried `72` only as the `.env.example` value; CLM-0765 instead makes `72` the code default (`CUSTOMER_REVIEW_REVISION_WINDOW_HOURS_DEFAULT`), keeps it centrally configurable, and fails closed on a malformed value. That draft's `env-registry.json` / `.env.example` / `registry.test.ts` changes were withdrawn from this PR so the two do not contradict each other; CLM-0765 is authoritative on the default.
- **Not done here, on purpose:** no production or LegacyHost value is set. Market's LegacyHost workspace is frozen (directive §4.6; `infra/legacy-host/deploy-target.json` `mode: frozen`); setting it there is an owner step. `infra/environments/*/environment.json` hold environment facts, not runtime variables, so there is no non-production manifest in this repository that carries runtime values.

### A2 — Gap against §4.2: no verified-transaction requirement (was open decision 3)

Found in audit: any customer with a verified beneficiary could review any `approved` store once (`services/marketplace/src/app/customer-reviews.ts`, submit path checked store status and self-review only). **Addressed by Amendment CLM-0765 (PR #60):** submission requires `order_public_id`, verified against `services/delivery` on behalf of the reviewer, and fails closed (`503`) while delivery cannot answer. Until PR #60 is merged the gap stands on `main`. Still open for the owner after CLM-0765: whether a refund after publication changes the review (today the review stays; the directive asks that ambiguous cases go to human review).

### A3 — No role holds any `marketplace:customer-review:*` scope (open decision 2, part)

`packages/authz-policy/src/grants.ts` `PRODUCTION_GRANTS` gives no role `marketplace:customer-review:read`, `:write` or `:moderate`; only delivery and search hold marketplace scopes. No app or bot calls these routes (C-07a not built). So in the production composition the routes are unreachable, and **no one** holds `moderate`. Who holds it (a support/ops admin role, not the store owner) remains the owner's decision; granting it is a policy change with its own tests.

### A4 — Retract-then-resubmit restarted the window

Found in audit: a new review after retraction had its own `submitted_at`, so a reviewer could keep changing a rating indefinitely by retracting and resubmitting every 72 h. **Addressed by Amendment CLM-0765 (PR #60)** — option (a): `revision_window_started_at` is inherited from the earliest review by the same reviewer for the same store, so withdrawal does not reopen the window. Until PR #60 is merged the gap stands on `main`.

### A5 — The reviewer is caller-asserted

The review routes use the `tenantScoped` binding (beneficiary `required`: the calling service names the `obo` beneficiary) rather than `asserted` (a user assertion signed for that beneficiary). With the service-auth key holders limited to Market's own services this is the existing trust model, but for a rating that feeds CORE reputation, binding the reviewer to a user assertion is stronger. Recorded as an engineering follow-up, not changed here.

### A6 — Document conflict with the CLM-0759 branch

Branch `reputation/rating-amend-retract` (head `f2b161e6`, PR #55 closed unmerged 2026-12-12) carries its own `docs/15-decisions/ADR-078-rating-amendment-and-retraction.md`. That file **is not** this ADR: the number collided before CLM-0760 took it. This file is the only ADR-078 on `main`; the branch's file is a historical artefact of the superseded attempt and must not be merged (see `docs/16-progress/BRANCH_EVIDENCE.md`).

## Amendment CLM-0765 (2026-12-13) — verified purchase, 72 h default, no window reopening

Directive §5.2 (owner, 2026-12-13) settles Open decisions 1 and 3. Named by claim, not by number, because PR #59 (CLM-0764, not merged) carries its own "Amendment 1".

- **A — Verified purchase (Open decision 3).** `POST /stores/{storeSlug}/customer-reviews` requires `order_public_id`. MARKET trusts nothing from the client: it reads the order from `services/delivery` (`GET /store-orders/{id}`, signed **on behalf of the reviewer** (`obo`) with the incoming ADR-060 user assertion forwarded as-is, scope `delivery:store-order:read`, new `PRODUCTION_GRANTS[marketplace]` role — **owner approval required**, security-policy change) and requires: owner = the `obo` beneficiary; store = the reviewed store, compared by the server-held slug from both services (delivery hides `store_id` from its responses by design; the slug is unique and immutable); `fulfillment_state = delivered` and `payment_state = captured`. Missing / another customer's / another store's order ⇒ one answer, `CUSTOMER_REVIEW_PURCHASE_NOT_FOUND` (422, no existence leak). Refund states (`refunding`, `partially_refunded`, `refunded`) ⇒ `CUSTOMER_REVIEW_PURCHASE_REFUNDED`. Anything else ⇒ `CUSTOMER_REVIEW_PURCHASE_NOT_COMPLETED`. Delivery down, unexpected answer, or `DELIVERY_SERVICE_URL` absent ⇒ `503`, never acceptance. Owner and active staff stay `CUSTOMER_REVIEW_SELF_REVIEW` even with a completed order in their own name. One active review per order (`ux_customer_reviews_active_order`).
- **B — Default 72 h (Open decision 1).** `MARKETPLACE_REVIEW_REVISION_WINDOW_HOURS` defaults to `72` in code (`CUSTOMER_REVIEW_REVISION_WINDOW_HOURS_DEFAULT`), `env-registry.json` and `.env.example`. Set-but-blank or malformed ⇒ the service refuses to start (fail closed). `CUSTOMER_REVIEW_REVISION_DISABLED` is kept in the contract but no longer reachable from the server's configuration.
- **C — Withdraw + resubmit does not reopen the window.** Migration `0006_customer_review_verified_purchase` adds `revision_window_started_at` (backfilled from `submitted_at`, then `NOT NULL`) and `order_public_id`. A new review inherits the earliest window start of any earlier review by the same reviewer on the same store; resubmitting after that window ⇒ `CUSTOMER_REVIEW_REVISION_WINDOW_CLOSED`; amend/retract are measured from the inherited start. After the window only the administrative path remains (unchanged).
- **Enforce-mode prerequisite (owner / platform config).** Delivery's read route is `beneficiary: "asserted"` (customer only, ADR-060 D2). With delivery in `enforce`, two separate conditions must hold. (1) **Audience:** the assertion MARKET forwards must list `delivery` in its `aud` (channel-edge route audience for `POST /stores/{slug}/customer-reviews`). (2) **Forwarder:** `via` is the channel bot that exchanged the assertion — `customer-bot`, `driver-bot` or `partner-bot`; `ASSERTION_ACTOR_BY_CALLER` in `services/identity/src/use-cases/issue-user-assertion.ts` issues for no other caller. `via` is therefore never `marketplace`. `verifyUserAssertion` (`packages/service-auth/src/user-assertion.ts`) accepts a call only when `callerService === payload.via` or `callerService` is listed in the route's `forwarders`; MARKET is not the `via`, so `delivery` must declare `marketplace` as a forwarder on the store-order read route — the same shape `services/matching/src/http/app.ts` uses (`forwarders: ["drivers"]`). Fixed in PR #105. Until both hold, delivery refuses with **403** `AUTHZ_USER_ASSERTION_MISMATCH` (`via_not_allowed` and `wrong_audience` both map to 403; 401 is reserved for missing, malformed, unknown-kid, bad-signature, bad-issuer, `ttl_too_long`, expired and not-yet-valid) and MARKET answers `503` — fail closed, no review is written. Measured on the delivery forwarder test: without the declaration the forwarder read answers 403 instead of 200. Not verified against a real delivery deployment.
- **Not decided here (owner):** whether a partial refund should still allow a review (default: refused; isolated behind a flag — see below); whether delivery should expose `store_id` to services (would allow id comparison instead of slug); who holds `marketplace:customer-review:moderate` (still no production role).
- Error codes 32→35. Tests: `customer-review.test.ts` 32 · `customer-reviews.integration.test.ts` 24 · whole marketplace integration suite 207 passed / 2 skipped (real-CORE file) on local PostgreSQL 18.

> **Superseded on partial refunds (2026-12-20):** owner directive §3.1 replaces D-04(c). Partial refunds are **always refused** until a reliable remaining-amount measurement exists; no flag can re-enable them. Row 3 below records the earlier position and is no longer the current rule. See "Owner decision 2026-12-20" below.

> **Follow-up directive (2026-12-22): grant removed from production.** `PRODUCTION_GRANTS` no longer holds `marketplace → delivery:store-order:read`, and the production composition root (`services/marketplace/src/http/server.ts`) no longer builds the purchase verifier or reads `DELIVERY_SERVICE_URL`. Production is **fail closed**: every new review answers `503 MARKETPLACE_UNAVAILABLE`; editing and withdrawing an existing review still work. The full verified-purchase path is wired and tested in non-production only (`packages/delivery-e2e`, signed with the fenced test primitive `serviceAuthHeaders`, one scope, `obo` = the reviewer; and the marketplace integration suite with an injected verifier). `FLEET_GRANTS`, `TEST_FLEET_ROLES` and the authorization gate are unchanged. How test grants should be modelled is put to a Code Owner; wiring the verifier in production needs a later owner decision and its own change. Row 1 below records the earlier position.

### Owner decisions isolated (2026-12-19, CLM-0765 update)

The four owner decisions named in review are each isolated so that the engineering part can be reviewed on its own, and each defaults to the safe outcome:

| # | Decision | How it is isolated | Default (no owner action) |
|---|---|---|---|
| 1 | Grant `delivery:store-order:read` to `marketplace` in `PRODUCTION_GRANTS` | One self-contained hunk in `packages/authz-policy/src/grants.ts`. It cannot be a runtime flag: the signer's scope set is validated against `PRODUCTION_GRANTS`, so the grant is code. It is inert unless `DELIVERY_SERVICE_URL` is set. | `DELIVERY_SERVICE_URL` unset ⇒ new reviews answer `503` (fail closed). The merge itself needs owner approval. |
| 2 | Who holds `marketplace:customer-review:moderate` | Not changed by this PR. | No production role holds it ⇒ the administrative path answers `403` for everyone. |
| 3 | Partial refund | `MARKETPLACE_REVIEW_ALLOW_PARTIAL_REFUND` (`env-registry.json`, `.env.example`): unset / `""` / `0` ⇒ refuse, `1` ⇒ allow, anything else ⇒ the service refuses to start. `allow` only lets `payment_state = partially_refunded` with `fulfillment_state = delivered` through; `refunding` and `refunded` are always refused. | Refused (`422 CUSTOMER_REVIEW_PURCHASE_REFUNDED`). |
| 4 | Channel-edge `aud` must include `delivery` in enforce mode | Platform configuration outside this repo's code. | Delivery answers **403** `AUTHZ_USER_ASSERTION_MISMATCH` (`wrong_audience`; 401 is reserved for missing, malformed, unknown-kid, bad-signature, bad-issuer, `ttl_too_long`, expired and not-yet-valid assertions), MARKET answers `503`; no review is written. |

Also still open, not decided here: whether a refund after publication changes a review (today it stays), and whether delivery should expose `store_id` to services.

### Tamper-evident audit trail (migration `0007_customer_review_audit_chain`)

- `customer_reviews.genesis_hash` is a SHA-256 over the review's identity and first-revision content; `customer_review_revisions.prev_hash` / `entry_hash` chain every revision to the previous one, starting from the genesis hash. The database computes all three in triggers; values sent by a caller are overwritten.
- Triggers make the trail append-only for every role, including the table owner in a normal session: revisions cannot be updated or deleted, reviews cannot be deleted, and a review's identity, `submitted_at`, `revision_window_started_at` and `genesis_hash` cannot change (SQLSTATE `42501`).
- `customer_review_audit_problems()` recomputes the chain and reports `genesis_hash`, `prev_hash`, `entry_hash`, `missing_revision`, `discontinuity`, `revision_count` and `current_state` problems. Existing rows are backfilled by the migration. The down migration refuses while any review exists, so hashes are never dropped silently.
- Tests: `customer-reviews.integration.test.ts` (chain intact after amend/amend/admin retract; UPDATE/DELETE refused; tampering with triggers bypassed via `session_replication_role = replica` is detected) and `customer-review-audit-chain-backfill.integration.test.ts` (0006 database with reviews ⇒ upgrade ⇒ no problems; rollback refused).
- **Limits.** This is tamper-evident, not tamper-proof. A superuser or the owner/migrator role can bypass the triggers and recompute the whole chain consistently; detecting that needs an external anchor (for example, periodically exporting the latest `entry_hash` values to WORM storage), which is not built. `TRUNCATE` is not a row event; after PR #75 the runtime role has no `TRUNCATE` privilege.

### Erasure path that keeps the chain verifiable (review F1, round 26; under CLM-0765)

Review finding F1 (HIGH): the chain hashed `reviewer_public_id`, `order_public_id` and every body directly, and the triggers refused any change to them. So the reviewer's data could never be erased without breaking the evidence. The fix is commitment-based:

- Each review gets a random 32-byte `commit_salt` (hex), set by the insert trigger. Each personal value is stored next to its commitment `sha256(salt || value)`: `reviewer_commit`, `order_commit` and `initial_body_commit` on the review, and `actor_commit`, `previous_body_commit` and `new_body_commit` on every revision. The genesis and revision digests (now `v2`) hash the commitments, not the raw values. All of these are computed by triggers; values sent by a caller are overwritten.
- `customer_review_erase_reviewer(public_id) RETURNS INTEGER` is the single erasure path. It is `SECURITY DEFINER` with `EXECUTE` revoked from `PUBLIC`, so the runtime role cannot call it. It runs in one transaction and:
  - nulls `reviewer_public_id`, `order_public_id`, `body` and `commit_salt`, and sets `erased_at`;
  - nulls every `previous_body` / `new_body`, and `actor_public_id` where `actor_type = 'reviewer'` (admin actors stay);
  - turns the review's idempotency-cache rows into tombstones (`{review_id, erased: true}`, random request hash), so the key stays consumed and a replay never returns the erased data.

  It returns the number of reviews erased; a second call returns `0`. Nothing is hard-deleted.
- The triggers allow these updates only when the transaction-local flag `wasla.customer_review_erasure` is `on` **and** `current_user` is the table owner, which is true only inside the function. A runtime role that sets the flag itself is still refused (`42501`). An erased review is frozen: no un-erase, no rating or status change, no new revision.
- `customer_review_audit_problems()` verifies the chain over the commitments for every row. For rows that are not erased, it also checks each commitment against the raw value (`genesis_hash` / `entry_hash`) and reports a missing salt (`salt_missing`). For erased rows, it reports any leftover personal value (`erasure_residue`). Once the salt is gone, a commitment cannot be tested against a guessed value.
- Reads hide erased reviews: `findReview` and the list exclude `erased_at IS NOT NULL`, so the API contract is unchanged (an erased review is `404` and is not listed).
- Tests (`customer-reviews.integration.test.ts`, CLM-0765 F1):
  - Erasing a review with two amendments leaves no original body or order reference in any table, the chain hashes are unchanged, `audit_problems()` is empty, a rerun returns `0`, and the erased review is frozen and hidden.
  - A runtime-like role with DML grants cannot execute the function and cannot erase manually, even with the flag set.
  - Tampering after erasure is detected (`entry_hash`, `current_state`, `erasure_residue`). A swapped body before erasure is detected through its commitment.
- **Not decided here (owner):** which Core event triggers erasure (Market consumes none yet), the SLA, and whether a documented retention basis replaces erasure for some reviews. This builds the mechanism; it does not call it.

### Owner decision 2026-12-20: partial refunds refused (supersedes D-04(c))

Owner directive §3.1 (2026-12-20) adopts the third option: **refuse by default until a reliable measurement of the remaining refundable amount exists**. This supersedes D-04(c) and every earlier statement that partial refunds are allowed.

- `partially_refunded` is refused exactly like `refunding` and `refunded` (`422 CUSTOMER_REVIEW_PURCHASE_REFUNDED`). `captured` or `partially_refunded` alone never authorises a review.
- No settings flag or internal policy can re-enable partial refunds while the reliable measurement is absent. `MARKETPLACE_REVIEW_ALLOW_PARTIAL_REFUND` is retired and inert: unset, `"0"` and `"1"` all refuse; an unknown value still stops startup. The reader stays only for configuration compatibility.
- The Delivery contract is not changed here. A reliable financial measurement and any new contract belong to separate, later work.
- Tests pin the refusal on the default path, on the legacy `"1"` value, on `refunding`/`refunded`, and on an undelivered partial refund. No financial operation or production data is touched.

### Owner decisions D-04 (2026-12-19) and review round 27 (under CLM-0765)

The owner's D-04 states principles. It does **not** approve F1 or the merge.

- **(a) Grant.** `marketplace → delivery:store-order:read` is the smallest scope that works. Delivery checks ownership: the buyer, the store and the order state. No change is made here.
- **(b) Moderation.** Market owns the moderation policy. Admin retraction uses its own specific, audited permission and a reason code. No change is made here.
- **(c) Partial refund. Applied.** `MARKETPLACE_REVIEW_ALLOW_PARTIAL_REFUND` now defaults to **allow**: unset, `""` and `"1"` allow, and `"0"` refuses. A partial refund leaves an amount still due, so the purchase stays verified. A full refund is still refused. Refunds are never executed here, so a review cannot repeat a financial effect. Each refund is recorded by delivery.
- **(d) Audience.** Delivery is added to `aud` only if it is an intended, authorized consumer, with a test that rejects tokens for the wrong audience. The channel edge currently exchanges tokens with audience `[entry.service]` only, and the review route is not in the edge allowlist. This is a **separate follow-up** (its own claim and PR) and is not done here.
- **(e) Open (owner):** the erasure trigger event, the SLA and the retention basis.
- **(f) F1 stays open.** Final approval waits for an independent audit and for CI.

**Round 27 fixes.**

- `customer_review_erase_reviewer` pins `search_path = <migration schema>, pg_temp`. The old `FROM CURRENT` captured whatever path the migrator session had.
- `EXECUTE` is granted to one narrow role only: `wasla_review_eraser`, which is `NOLOGIN NOINHERIT`. That role also gets `USAGE` on the schema. Operations assign it to a person or job explicitly. The runtime role stays refused, and an integration test checks both sides.
- The down migration revokes schema usage and keeps the role, because roles are cluster-wide.

**Round 29 answers.**

- **Migrator privilege (was NOT VERIFIED).** Creating `wasla_review_eraser` needs `CREATEROLE` on the migrator. If the role already exists the migration skips creation and needs no `CREATEROLE`. If it does not exist and the migrator lacks the privilege, the migration now **fails loudly** (`insufficient_privilege`, with a hint) instead of continuing. The operator either pre-creates the role (`NOLOGIN NOINHERIT`) or grants `CREATEROLE`. Whether the hosted migrator has the privilege is NOT VERIFIED: no hosted database is touched.
- **Partial refund and the remaining amount (D-04(c)).** Market cannot measure the remaining amount. Delivery's store-order contract is a payment mirror with **no financial field** (ADR-026 §3.2), so no refunded amount reaches Market. What the state machine guarantees: `partially_refunded` is reachable only from `captured` (`PARTIAL_REFUND_COMPLETED`), and any refund of the remainder passes through `refunding` → `refunded`, which are always refused. So `partially_refunded` means "a partial refund has completed and no full refund has started". It is not a measured `remaining > 0`. Proving the amount itself needs delivery to expose refunded and total minor units. That is a delivery contract change, outside CLM-0765, and stays an open follow-up. Until then, the owner can set `MARKETPLACE_REVIEW_ALLOW_PARTIAL_REFUND=0` to refuse.

**Owner decision 2026-12-22 (round 8, option (b)): no new role, no SECURITY DEFINER.** This supersedes the erasure-role points in rounds 27 and 29. After #75, `infra/db/roles/least-privilege.sql` (CLM-0779) makes the migrator `NOCREATEROLE` and allows no `SECURITY DEFINER` function in the schema, so migration 0007 failed with `permission denied to create role` (measured locally on PostgreSQL 17 and in the `image-supply-chain` job). That file and #75 are not changed. Instead:

- `customer_review_erase_reviewer` is `SECURITY INVOKER`. It borrows no privilege, keeps `search_path = <migration schema>, pg_temp`, and has `EXECUTE` revoked from `PUBLIC`.
- It runs only as the owner of `customer_reviews` (the migrator, run as an operator job). Any other caller gets `42501` from the function itself. The runtime role is also refused by the seal triggers, even if it sets the erasure flag by hand, because the triggers compare `current_user` with the table owner.
- Migration 0007 creates no role and grants no `EXECUTE`. The down migration no longer touches a role.
- **Runtime EXECUTE on the trigger helpers (found while proving this, measured on PostgreSQL 17).** `least-privilege.sql` revokes `EXECUTE` on every new migrator function from `PUBLIC` and `wasla_runtime` by default. A trigger function fires without `EXECUTE`, but the helpers it calls are checked against the caller. So under the approved roles the runtime role could not submit or amend any review (`permission denied for function customer_review_new_salt`). The integration tests run as a superuser and did not see it. Migration 0007 now grants `EXECUTE` to `PUBLIC` on six pure `SECURITY INVOKER` helpers only (`customer_review_ts`, `_commit`, `_new_salt`, `_genesis_digest`, `_revision_digest`, `_erasure_context`). They read no table and borrow no privilege, which the policy file itself does not count as excess. The block fails closed if any of them is `SECURITY DEFINER`. `customer_review_erase_reviewer` and `customer_review_audit_problems` are not granted.
- Who runs erasure, on which event, and with which SLA stays an owner decision (see (e)). Nothing is applied to production.

**Backups.** Erasure does not reach backups taken before it. They keep the raw values and the salt until their retention ends. A restore from such a backup must re-run erasure for every reviewer erased since that backup. The erasure ledger and the retention period are still owner decisions (see (e) and #69).

**Evidence for the independent F1 audit (D-04(f)).** This is Local, code-level evidence. It is not an audit and does not claim approval.

| Point | What the code does | Remaining risk |
|---|---|---|
| Salt randomness | The salt is `sha256(gen_random_uuid() ‖ gen_random_uuid() ‖ clock_timestamp())`. The two v4 UUIDs come from `pg_strong_random`, which gives about 244 random bits. | A 256-bit draw (`gen_random_bytes(32)`) would be simpler to audit, but needs pgcrypto. |
| Salt uniqueness | There is one salt per review. A collision is negligible at 244 bits. There is no unique constraint. | None material. |
| Salt storage | The salt lives only in `customer_reviews.commit_salt` and is nulled by erasure. It is not in events, signals, logs or the API. | Backups keep the salt (see above). |
| Low-entropy guessing | `WS-##########` ids, order ids, ratings and short bodies are low-entropy. Once the salt is gone, a commitment cannot be tested against guesses. | Before erasure, anyone who can read the table can already read the raw values, so commitments add no extra exposure. |
| Idempotency | Cached responses become tombstones with a random request hash. | None material. |
| Signals and outbox | `market.review.rated` / `retracted` carry `review_reference`, the store owner's Core identity, the rating and timestamps. They carry no reviewer id and no body. | Core keeps the signal. It cannot be linked to the reviewer after erasure. |
| Logs | Fastify's default request log has method, URL and remote address. It has no bodies and no headers, so it has no OBO token. Review URLs contain store and review ids only. | Proxy or edge logs outside this service are out of scope here. |
| Chain verifiable after erasure | `customer_review_audit_problems()` checks the commitment chain and reports `erasure_residue`. Tests: intact chain after erasure; tampering detected. | Tamper-evident, not tamper-proof (owner or superuser). |
| No practical recovery | Raw values and salt are nulled in the same transaction. Commitments are SHA-256 over the salt plus the value. | Only backups and copies held outside the database. |

### Concurrent submissions always answer 409, never 422 (R-124-1, CLM-0847, 2026-12-24)

`submitReview` read "an active review exists" (`findActiveByReviewer`) and "the earliest window start" (`earliestWindowStart`) as two statements. Under READ COMMITTED each statement has its own snapshot, so a competing submission that committed between them was visible to the second read but not the first. The window check then ran on the competitor's start. With no window configured that is `422 CUSTOMER_REVIEW_REVISION_DISABLED`, and with an expired window it is `…_WINDOW_CLOSED`. The answer should have been `409 CUSTOMER_REVIEW_ALREADY_EXISTS`.

This was observed in CI (market #124, `db-integration-shared` attempt 1: `[201, 409, 409, 422]`) and reproduced locally on `main` `c2a79f6d`: the 200-round four-way race failed in rounds 4, 6, 7 and 8 across four runs.

Both values now come from one statement (`reviewerStanding`: `bool_or(status = 'active')` and `min(revision_window_started_at)`), so they share one snapshot. Either the competitor is visible and the answer is 409, or it is not and the unique index `ux_customer_reviews_active_reviewer` rejects the second insert with 409. The integration test repeats the four-way race 200 times and requires `[201, 409, 409, 409]` every round; it passed in 3 of 3 local runs. No contract, schema or status code changes.

