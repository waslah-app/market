# 2026-12-29 — CLM-0884 — downloads in workflows must be verified (F007-G)

**Scope:**
- `scripts/checks/download-hash-check.py`, run in the `verify` job of `ci.yml` (`--self-test`, then the live tree).
- The same file is in wasla-move-pro.
- Review: skyosv10-art, round 9 direction (F007-G, LOW).

## Rule
Every `run:` block under `.github/` (`*.yml`, `*.yaml`) is scanned. Backslash and backtick continuations are joined first.

A download is any of:
- `curl` with `-o FILE`, `--output FILE`, `-O` (including combined flags such as `-fsSLo`);
- `wget` (any form);
- `Invoke-WebRequest` or `iwr` with `-OutFile FILE`.

It passes only if a later line in the same `run:` block names the same file (by basename) with `sha256sum -c`, `shasum -a 256 -c`, `Get-FileHash`, `gpg --verify`, `cosign verify-blob` or `minisign -V`.

A download piped into `sh`, `bash`, `gpg`, `tar`, `python`, `node` or `bun` can never be verified, so it always fails.

Exceptions:
- `-o /dev/null` (HTTP status probes) is not a download.
- `# download-hash-exempt: <reason>` at the end of the line, with a reason of at least 10 characters. The exemption is printed in the log. An exemption without a reason fails.

## Self-test (local, 2026-12-29): 29 PASS / 0 FAIL
- **Must fail:**
  - `curl -o` with no hash;
  - the hash checked before the download;
  - the hash of a different file;
  - the hash checked in a different step;
  - `-fsSLo`, `--output=` and `-O`;
  - `-o` only on a continuation line;
  - the old move-pro PGDG line (`ci.yml:1356`);
  - `wget`;
  - `Invoke-WebRequest`;
  - `curl | sudo gpg --dearmor` (the old market PGDG lines);
  - `curl | bash` and `curl | sudo -E sh`;
  - an exemption without a reason;
  - a bad tree (CLI exit 1).
- **Must pass:**
  - `sha256sum -c` of the same file;
  - `curl -O` followed by `sha256sum -c`;
  - a continuation line followed by `gpg --verify`;
  - the `$RUNNER_TEMP/shfmt` form;
  - `wget -O` followed by `sha256sum -c`;
  - `Invoke-WebRequest` followed by `Get-FileHash`;
  - `-o /dev/null`;
  - an API call to stdout;
  - an exemption with a reason;
  - a commented-out download;
  - a clean tree (CLI exit 0).

## Mutations (each must make the self-test fail)

| Mutation | Result |
|---|---|
| Accept a verification line placed before the download | 1 FAIL |
| Drop the same-file requirement | 1 FAIL |
| Drop the pipe rule | 2 FAIL |
| Accept an exemption with no reason | 1 FAIL |
| Drop the `/dev/null` exception | 1 FAIL |
| The CLI always exits 0 | 1 FAIL |
| Do not join continuation lines | 1 FAIL |
| Stop accepting `Get-FileHash` | 1 FAIL |

## Live tree (local, 2026-12-29)

| Tree | Result |
|---|---|
| market `main` `f78ac27c1e27aaaaa10119c6b925c0705a26a691` | exit 1: the five `curl … ACCC4CF8.asc \| sudo gpg --dearmor` lines in `db-backup.yml`, `db-backup-proof.yml`, `dr-isolated-restore-proof.yml`, `dr-replacement-restore.yml` and `dr-restore-drill.yml` |
| CLM-0883 branch (#153) | exit 0: 24 files, 1 verified download (shfmt in `ci.yml`), 0 exempt, 0 unverified |

The `verify` step in this PR therefore fails until #153 is merged. After that, `main` is merged into this branch, with no force-push, and the step must pass.

## Limits
- This is a text scan, not a full YAML parse.
  - It reads `run:` scalars by indentation.
  - A download inside a script file that a workflow calls is not scanned. `pgdg-apt.sh` checks its own key by fingerprint.
- The same-file match is by basename. A verification line that names the file but checks a different digest source is not detected.
