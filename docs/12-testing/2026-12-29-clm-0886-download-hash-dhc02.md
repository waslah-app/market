# CLM-0886 — download-hash-check: DHC-02 (2026-12-29)

Review: skyosv10-art, round 9c (DHC-02, LOW). The guard on `77d0147e` (CLM-0885, merged in `7ee59b3e`) let ten patterns through. The same file is in wasla-move-pro (`scripts/download-hash-check.py`) and is byte-identical.

## Rules added

1. A download piped into an interpreter always fails, through any of these:
   - an absolute path (`| /bin/bash`, `| /usr/bin/env bash`);
   - `env [-i] [VAR=x]`;
   - `sudo [-u USER]`;
   - `xargs … sh|bash`.

   The interpreters are `perl`, `ruby`, `php`, `deno`, `pwsh`, `eval`, `"$SHELL"`, `source` and `.`, plus the earlier list.
2. A download inside backticks always fails.
3. A verification does not count if any of these is true:
   - it contains `||` (anything after it);
   - it ends with `; true` or `&`;
   - it is negated (`if ! …`, `! …`);
   - errexit is off at that point (`set +e` / `set +o errexit` earlier in the block, not turned back on).
4. Using the file before it is verified is a failure. A use is any of:
   - running it by path;
   - `bash|sh|source|. FILE`;
   - `chmod +x`, `tar`, `unzip`, `Expand-Archive` or `install`.

   This also covers the download line itself after `&&` or `;`, and the part of the verification line before the verification.

The items marked "extra" in the tables (`sudo -u`, `"$SHELL"`, `eval`, trailing `&`, `unzip`/`Expand-Archive`, `bash FILE`) were not in the review. I found them while testing these rules and closed them in the same families.

`if ! sha256sum -c …; then exit 1; fi` is a correct shell check, but it is rejected on purpose, as the review asks. Write the verification as a plain line instead; the default bash shell runs with `-e`. `|| exit 1` is rejected for the same reason.

## Self-test, before and after

The new cases were run against the `77d0147e` code (`check_text` swapped in), and then against this branch.

| Code | New cases | PASS | FAIL |
|---|---|---|---|
| `77d0147e` | 42 | 7 (controls) | 35 |
| this branch | 42 | 42 | 0 |

The whole self-test on this branch is 96 PASS / 0 FAIL (it was 54).

Cases that fail on `77d0147e` and pass now:
- (1) curl | /bin/bash
- (1) curl | /usr/bin/env bash
- (1) curl | env bash
- (1) curl | sudo env -i PATH=/usr/bin sh
- (1) curl | xargs -0 sh -c
- (1) curl | xargs -I{} bash -c '{}'
- (1) curl | perl
- (1) curl | ruby
- (1) curl | php
- (1) curl | source /dev/stdin
- (1) curl | . /dev/stdin
- (2) backtick `curl`
- (2) backtick `sudo wget -qO-`
- (3) sha256sum -c … || echo
- (3) sha256sum -c … || exit 1 (rejected by rule: any ||)
- (3) if ! sha256sum -c; then echo; fi
- (3) ! sha256sum -c
- (3) set +e before the verification
- (3) set +o errexit before the verification
- (3) set +ex before the verification
- (4) ./tool run before the verification
- (4) $RUNNER_TEMP/tool run before the verification
- (4) chmod +x before the verification
- (4) tar before the verification
- (4) install before the verification
- (4) use on the download line itself
- (4) use on the verification line, before it
- (1) curl | sudo -u root bash
- (1) curl | "$SHELL"
- (1) curl | eval "$(cat)"
- (3) sha256sum -c … & (background)
- (4) unzip before the verification
- (4) Expand-Archive before the verification
- (4) bash FILE before the verification
- (4) source FILE before the verification

These controls pass on both, so the new rules add no false positives for them:
- (1) curl | jq . is not a pipe into an interpreter
- (1) curl … || echo is not a pipe
- (3) set +e then set -e before the verification
- (3) set +e after the verification
- (4) chmod +x, tar and install after the verification
- (3) sha256sum -c … && echo ok is not background
- (4) another file used before the verification is not this file

## Mutations (local)

Each mutation is a one-line change to the script. A mutation that crashes the script is reported as ERROR, not as survived or killed.

| ID | Mutation | Self-test | Result |
|---|---|---|---|
| M20 | absolute-path interpreter dropped (1) | 1 FAIL | killed |
| M21 | env prefix dropped (1) | 3 FAIL | killed |
| M22 | xargs … sh dropped (1) | 2 FAIL | killed |
| M23 | perl|ruby|php dropped (1) | 3 FAIL | killed |
| M24 | source and dot dropped (1) | 2 FAIL | killed |
| M25 | backtick substitution dropped (2) | 2 FAIL | killed |
| M26 | any || back to || true/: only (3) | 2 FAIL | killed |
| M27 | negation check dropped (3) | 2 FAIL | killed |
| M28 | if ! form dropped, bare ! kept (3) | 1 FAIL | killed |
| M29 | set +e check dropped (3) | 3 FAIL | killed |
| M30 | set -e no longer turns errexit back on (3) | 1 FAIL | killed |
| M31 | set +o errexit form dropped (3) | 1 FAIL | killed |
| M32 | run-by-path use dropped (4) | 2 FAIL | killed |
| M33 | chmod +x use dropped (4) | 2 FAIL | killed |
| M34 | tar use dropped (4) | 2 FAIL | killed |
| M35 | install use dropped (4) | 1 FAIL | killed |
| M36 | download-line remainder not checked (4) | 1 FAIL | killed |
| M37 | verification-line prefix not checked (4) | 1 FAIL | killed |
| M38 | use-before-verification ignored entirely (4) | 11 FAIL | killed |
| M39 | sudo -u USER form dropped (1, extra) | 1 FAIL | killed |
| M40 | $SHELL dropped (1, extra) | 1 FAIL | killed |
| M41 | eval dropped (1, extra) | 1 FAIL | killed |
| M42 | background & dropped (3, extra) | 1 FAIL | killed |
| M43 | unzip/Expand-Archive use dropped (4, extra) | 2 FAIL | killed |
| M44 | bash/sh/source/. FILE use dropped (4, extra) | 2 FAIL | killed |

## Live tree

On `main` `7ee59b3e`, the guard reports: 24 files, 1 verified download, 0 exempt, 0 unverified.

## Known bypasses (not fixed; documented)

These still pass. Each was checked locally:
- the command name in a variable (`C=curl; $C -o f`);
- `curl -K config`;
- a verification inside a function that is never called;
- a copy to another path that is then run (`cp f /usr/local/bin/f; f`).

This guard is a text scan, not a shell parser.
