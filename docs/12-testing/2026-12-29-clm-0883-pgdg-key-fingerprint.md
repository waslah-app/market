# 2026-12-29 — CLM-0883 — PGDG key fingerprint pin (SC-PG-01)

**Scope:**
- `scripts/ops/db-backup/pgdg-apt.sh`, called by `db-backup.yml`, `dr-restore-drill.yml`, `db-backup-proof.yml`, `dr-isolated-restore-proof.yml` and `dr-replacement-restore.yml`.
- Regression test: `scripts/ops/db-backup/pgdg-apt-selftest.sh`, a step in the `verify` job of `ci.yml`.
- Review: skyosv10-art, round 9 direction (SC-PG-01, MEDIUM).

## Fingerprint source
`B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8` was read with `gpg --show-keys --with-colons` from three channels on 2026-12-29:
- https://www.postgresql.org/media/keys/ACCC4CF8.asc
- https://keyserver.ubuntu.com, lookup by fingerprint
- Debian `postgresql-common` `pgdg/apt.postgresql.org.asc` on salsa.debian.org, which is byte-identical to the postgresql.org file (sha256 `01440685…8e76`)

All three give the same fingerprint. The fixture is the postgresql.org file.

## Cases (local, 2026-12-29; no network, no root)

| Case | Expected | Result |
|---|---|---|
| Real PGDG key | verifies | PASS |
| Fake key, other fingerprint | refused | PASS |
| PGDG fingerprint only in the user id | refused | PASS |
| Real key plus an extra key in one file | refused | PASS |
| Empty file | refused | PASS |
| HTML error page | refused | PASS |
| Missing file | refused | PASS |
| `install` with the real key | succeeds | PASS |
| `install` output | keyring written; source has `signed-by` and https | PASS |
| `install` with a fake key | exits non-zero | PASS |
| `install` with a fake key | writes nothing | PASS |
| `install` with a fake key | prints the refusal | PASS |
| Static: `.github/workflows/` | no `trusted.gpg.d`, no `apt-key add`, no `curl … .asc` | PASS |
| Static: fixture with the old pattern | rejected | PASS |

**Total:** 14 PASS / 0 FAIL.

## Mutations (each run against the self-test)

| Mutation | Result |
|---|---|
| Fingerprint comparison removed | 4 FAIL (detected) |
| More than one key accepted | 1 FAIL (detected) |
| Fingerprint taken from any line | 4 FAIL (detected) |
| A gpg failure yields a fake pass | 3 FAIL (detected) |
| No `signed-by` | 1 FAIL (detected) |
| `install` ignores the check result | 3 FAIL (detected) |
| `exit 1` → `true` after the failed check | not detected: equivalent mutant. `set -e` stops at the next `gpg --dearmor`, which reads a file already deleted, so nothing is written |

## Not proven here
- **NOT VERIFIED until it runs in Actions:** a real `apt-get install` through the new source on `ubuntu-24.04`. `dr-isolated-restore-proof` (synthetic data, no secrets) runs on this PR and is the evidence.
- The production backup is never dispatched from a PR. The first scheduled `db-backup` after merge must show `pgdg: key fingerprint verified`.
