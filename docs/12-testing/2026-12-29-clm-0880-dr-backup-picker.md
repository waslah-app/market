# 2026-12-29 — CLM-0880 — DR backup picker: origin checks and self-test

**Scope:** `scripts/ops/dr-drill/pick-backup-run.sh`, called by `dr-restore-drill.yml` and `dr-replacement-restore.yml`; regression `scripts/ops/dr-drill/pick-run-selftest.sh`, a step in the `verify` job of `ci.yml`. Review: skyosv10-art on #150 at af128356 (F150-01 MEDIUM, F150-02 LOW).

## What the test does
The self-test runs the real picker against a fake `gh` that serves JSON fixtures. It does not keep a copy of the filter. It first checks that both DR workflows call the picker and contain no inline artifact loop. Base fixture: 140 successful scheduled `db-backup.yml` runs on `main`, one every 3 h. The newest 100 hold no artifact (after CLM-0875) and the older 40 hold one each, split over two artifact pages and listed oldest first. The valid newest stored copy is run 1039.

| Case | Expected | Result (local, 2026-12-29) |
|---|---|---|
| Old source (newest 100 db-backup runs) | finds no copy, fails closed (F001-N1) | PASS |
| Base | picks 1039 across both pages | PASS |
| Newer run 2000, fork in artifact list and run | skipped → 1039 | PASS |
| Newer run 2000, fork in run only | skipped → 1039 | PASS |
| Newer run 2000, other workflow path | skipped → 1039 | PASS |
| Newer run 2000, conclusion failure | skipped → 1039 | PASS |
| Newer run 2000, event pull_request | skipped → 1039 | PASS |
| Newer run 2000, branch not main | skipped → 1039 | PASS |
| Newer run 2000, two artifacts | skipped → 1039 | PASS |
| Newer valid run 2000 (control) | picks 2000 | PASS |
| `INPUT_RUN` 1039 | accepted | PASS |
| `INPUT_RUN` 2000 with fork / path / failure / event | refused | PASS ×4 |
| `INPUT_RUN` 1100 (no stored copy), non-numeric | refused | PASS ×2 |
| No stored copy anywhere | fails closed with owner action | PASS |

Total: 20 PASS, 0 FAIL.

## Mutation check (does the test catch a removed guard?)
| Mutation of the picker | Self-test |
|---|---|
| repository-id check removed | FAIL (caught) |
| `break` on the first candidate without checks | FAIL (caught) |
| any event accepted | FAIL (caught) |
| `--paginate` removed | FAIL (caught) |
| only the list filter `head_repository_id == repository_id` removed | PASS: the per-run check rejects the same fork case (two layers) |

## Live read-only run
`GITHUB_REPOSITORY=waslah-app/market bash scripts/ops/dr-drill/pick-backup-run.sh` on 2026-12-29 printed `run=52289405508`, `artifact=db-backup-20261228T115418Z`. It read the API only; nothing was downloaded or restored.

## Not verified
The drill's behaviour on `main` after merge is not verified. This change does not alter the 42 stored public artifacts, the passphrase, or any ruleset.
