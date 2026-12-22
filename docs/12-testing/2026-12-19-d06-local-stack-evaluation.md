# D-06 — Technical evaluation of `local-stack` as a required check (2026-12-19)

**Owner decision D-06:** `local-stack` becomes a required check only if it meets five conditions:

1. It is deterministic and reproducible in CI.
2. It has no secrets and no unreliable external services.
3. It tests real integration.
4. It adds real coverage.
5. It fails reliably on real drift.

Otherwise it stays non-blocking. This document records the evidence. **Verdict: stays non-blocking.** It is not added to `MERGE_BLOCKING` or to the ruleset, and only the owner edits the ruleset.

## Evidence (CI, `waslah-app/market`, workflow `local-stack.yml`, PR #85)

| Run | Head | Result | Job time | Cause |
|---|---|---|---|---|
| [50465922325](https://github.com/waslah-app/market/actions/runs/50465922325) | ac27c917 | failure | 2 min 05 s | exit 141 (SIGPIPE from a `grep -q` pipe under `pipefail`): a script defect, fixed in bdf3ad09 |
| [50467519642](https://github.com/waslah-app/market/actions/runs/50467519642) | bdf3ad09 | failure | 3 min 04 s | restore fingerprint differed: the musl and glibc collations ordered rows differently. A real drift between images, fixed in 394a752c (`COLLATE "C"`) |
| [50468618861](https://github.com/waslah-app/market/actions/runs/50468618861) | 394a752c | success | 2 min 45 s | |
| [50469874548](https://github.com/waslah-app/market/actions/runs/50469874548) | f1ea9416 | success | 2 min 29 s | |
| [50493170403](https://github.com/waslah-app/market/actions/runs/50493170403) | 350e78c9 | success | 2 min 37 s | |
| [50502295841](https://github.com/waslah-app/market/actions/runs/50502295841) | 0698e13a | success | 3 min 08 s | |

## The five conditions

| # | Condition | Finding | Status |
|---|---|---|---|
| 1 | Deterministic and reproducible | There have been 4 consecutive successes since the last fix, all on one PR and within one day. Two early failures were real script and drift defects, not flakes. That is too few runs to claim reproducibility across PRs and runner images. | PARTIALLY VERIFIED |
| 2 | No secrets, no unreliable external services | It uses no repository secrets: passwords and keys are generated per run and removed. Core is `https://core.invalid` on purpose. It does depend on Docker Hub (pinned digests for `postgres` and `caddy`) and on the npm registry for the image build, which are the same dependencies as `image-supply-chain`. | VERIFIED (with a registry dependency) |
| 3 | Real integration | It boots the real image in `NODE_ENV=production`: migrations as `wasla_migrator`, then marketplace, search and delivery on PostgreSQL, behind the Caddy edge. **It does not include Core**, so the Core integration is not tested here (that is `core-e2e`). | PARTIALLY VERIFIED |
| 4 | Real coverage | It covers things no other check does: role separation (runtime refused DDL, TRUNCATE, trigger disable and `session_replication_role`), edge routing and hidden health/metrics paths, no published PostgreSQL port, an encrypted backup with an isolated restore and matching fingerprint, rejection of a wrong key, a missing key and a tampered file, no passwords in logs, and data that survives down/up. | VERIFIED |
| 5 | Fails reliably on real drift | It caught a real cross-image collation drift (run 50467519642). `validate-local-stack.py --self-test` rejects 18/18 configuration mutations. There is no recorded fault-injection run for each `stack-smoke` assertion. | PARTIALLY VERIFIED |

## Blocking technical issue for "required"

`local-stack.yml` triggers only on `pull_request` with a `paths:` filter. A required status check that never reports stays **pending** and blocks every PR that does not touch those paths. So making it required in its current form would block unrelated merges. It also has no `merge_group` trigger, so it could not be required under a future Merge Queue.

## What would make it eligible (for a later decision; not done here)

1. Run on every PR and on `merge_group`, using a cheap "not affected ⇒ success" job instead of a `paths:` filter.
2. Get at least 20 consecutive green runs on `main` and on different PRs after #85 merges, with job time and failures recorded.
3. Add a fault-injection proof: one run per key assertion with that assertion deliberately broken, each expected to fail.
4. Reduce or mirror the registry dependency, or accept it as `image-supply-chain` does.

Until then `local-stack` stays **non-blocking**. Evidence level: CI (one PR).
