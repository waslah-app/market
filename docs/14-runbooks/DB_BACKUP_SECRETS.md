# Runbook — Database backup secrets (owner procedure)

> **تاريخيّ — لا يُتَّبَع (CLM-0915، 2026-12-31):** قرارُ المالك D-OWN-BKP-SCOPE أزالَ آليّةَ النسخِ والاستعادةِ الخاصّةَ بـMarket
> وسيرَ عملِها كلَّه، وقرارُ D-OWN-DB-DEL يحذفُ السرَّين، ومنصّةُ الاستضافةِ السابقةُ أُزيلت بقرارِ D-OWN-DEPLOY (CLM-0910). الخطواتُ أدناه (ومنها §4) تُشيرُ إلى سيرِ عملٍ لم يَعُد موجودًا، فلا تُنفَّذ.
> الحالةُ النافذةُ في `docs/08-infrastructure/HA_CAPACITY_DR.md` §3a، والنسخُ بندُ إنتاجٍ للمنظومةِ كلِّها. يُحفَظُ الملفُّ سجلًّا مؤرَّخًا فقط.

> **الخلاصة بالعربية (الحالةُ النافذة، 2026-12-14):** السرّانِ `SUPABASE_DB_URL` و`BACKUP_PASSPHRASE` موجودانِ في
> `waslah-app/market` (بالاسمِ والتاريخِ فقط، بلا قراءةِ القيمة)، وأوّلُ نسخةٍ إنتاجيّةٍ مشفّرةٍ من `ppixaauyqoykrogwdxtv`
> نجحت في التشغيل [49263770115](https://github.com/waslah-app/market/actions/runs/49263770115) مع استعادةِ مخطّطِ `public`
> وحدَه في PostgreSQL مؤقّتٍ معزولٍ ومطابقةِ 120/120 جدولًا (§0.2)، ونجحت أوّلُ نسخةٍ مجدولةٍ [49424768937](https://github.com/waslah-app/market/actions/runs/49424768937) (2026-12-15T00:00Z). **الحكم:**
> `BACKUP: FIRST IN-RUN RESTORE OF public VERIFIED — DISASTER RECOVERY INCOMPLETE` (استعادةُ `public` وحدَه داخلَ التشغيلِ نفسِه وبالمفتاحِ نفسِه، لا اختبارُ استعادةٍ مستقلّ) — RPO ≤ 6 س غيرُ متحقّقٍ (فجواتٌ 13.7 س و10.2 س+، §0.4)، ومخطّطاتُ Supabase
> (`auth`/`storage`/`vault`) غيرُ مستعادة، والمقارنةُ البنيويّةُ غيرُ منفّذة، ولا نسخةَ خارجَ GitHub، وRTO الإنتاجِ غيرُ مقيس.
> القسمانِ §0 و§0.1 قياساتٌ تاريخيّةٌ مؤرّخةٌ (قبلَ إضافةِ السرَّين) تُحفَظُ ولا تصفُ الحالةَ اليوم.
> لا يقرأُ أيُّ وكيلٍ هذه القيمَ ولا يضعُها؛ المالكُ وحدَه يضعُها من طرفيّةٍ محلّيّةٍ أو من واجهةِ GitHub.

- **Scope:** every GitHub Actions secret the backup / restore / DR workflows of this repository read, its exact format, the least privilege it needs, how the owner adds and rotates it, and how to verify the result without ever displaying a value.
- **Work item:** M6-18B · `CLM-0720` · RISK-0055 (no proven automatic backup) · **Last Updated:** 2026-12-14 · **Status:** Superseded (historical, CLM-0915 — D-OWN-BKP-SCOPE) · **Owner:** @uxxxug
- **Agents never read, set, create or print these values.** The procedure below is for the owner only.

---

## 0. Historical state (measured 2026-12-06 — superseded by §0.2; kept as dated evidence)

| Fact | Evidence |
|---|---|
| `gh secret list -R uxxxug/wasla-market` returns **nothing**; the repository has **no environments** (so `production-migration` does not exist either). | read-only `gh` metadata calls, 2026-12-06 |
| The previous repository (`skyosv10-art/wasla`) had `BACKUP_PASSPHRASE`, `SUPABASE_DB_URL`, `DR_REPLACEMENT_DB_URL`, `LEGACY_HOST_API_KEY`, … — they were not carried over by the move. | [CLM-0690 secret metadata](../12-testing/ci-evidence/2026-10-25T080000Z-clm-0690-risk-0069-review/raw/gh-secret-metadata.txt) |
| `db-backup.yml` failed its last 4 scheduled runs, each with `SUPABASE_DB_URL secret is missing — backup cannot proceed.`: 47583537243 · 47533377180 · 47483670659 · 47415473566. Issue #5 (auto-created by the alert job) is open. | Actions history |
| `dr-restore-drill.yml`, `db-backup-proof.yml`, `dr-replacement-restore.yml`, `risk-0067-dr-calibration.yml` have **no runs** in this repository. | Actions history |
| Therefore: **there is currently no backup of the production database produced by this repository**, and no restore of one has been proven here. Supabase's own platform backups (if any on the current plan) are outside this repository and are not evidenced here. | — |

### 0.1 Re-measured 2026-12-13 (CLM-0766, names and counts only — historical, superseded by §0.2)

| Fact | Evidence |
|---|---|
| Repository secrets **0**, repository variables **0**, environments **0** — so `SUPABASE_DB_URL` and `BACKUP_PASSPHRASE` are both **absent**. | `gh api repos/uxxxug/wasla-market/actions/secrets` / `…/actions/variables` / `…/environments` → `total_count` 0 · 0 · 0 |
| The last five scheduled `db-backup.yml` runs failed at the first step ("Require secrets (fail-closed)") with `SUPABASE_DB_URL secret is missing` **and** `BACKUP_PASSPHRASE secret is missing`: 49027769105 · 48933110433 · 48747990320 · 48543670449 · 48389845778. Issues #5 (`db-backup failed`) and #25 (`dr-restore-drill failed`) are open. | Actions history, failed-step log of 49027769105 |
| **Source of the values:** the production Supabase project `ppixaauyqoykrogwdxtv` (dedicated read-only role, §2) and the owner's password manager (passphrase). **Owner:** @uxxxug — the only person who may create or set them (§3). Agents only check presence by name. | this runbook §1–§3 |
| Retention / RPO / RTO as designed: artifacts 30 days (90 pre-migration); RPO ≈ 6 h **only if every scheduled run succeeds** (today: no backup at all, so RPO is unbounded); production RTO not measured in this repository. | `db-backup.yml` header, §6 |
| A failing workflow or an auto-created issue is **not** evidence of a backup (directive §7.5). | — |

### 0.2 Re-measured 2026-12-14 (CLM-0770) — first production backup in this repository

| Fact | Evidence |
|---|---|
| Both secrets exist as **repository** secrets (no environments): `SUPABASE_DB_URL` updated 2026-12-14T10:17:33Z, `BACKUP_PASSPHRASE` updated 2026-12-14T09:47:32Z. Values were not read. | `gh api repos/waslah-app/market/actions/secrets` (names and timestamps only) |
| **Do not use `voanuaaxpkkibhxpunjx`.** A secret pointing there was refused by the shape check (run 49251928208). By the owner's directive (2026-12-14) it is not the backup source. The Supabase connector reported it on 2026-12-14 as ACTIVE_HEALTHY, created 07:34Z, with no application tables, so "stopped" is the owner's statement, not a measurement. Nothing was changed or deleted in it. | owner directive 2026-12-14 §0.0 · run 49251928208 |
| The backup source is production `ppixaauyqoykrogwdxtv`. The shape check printed `host class supavisor · port 5432 · project ref ppixaauyqoykrogwdxtv` and passed for both secrets, so the passphrase check passed too. | run [49263770115](https://github.com/waslah-app/market/actions/runs/49263770115) on main `35168d05` |
| The run passed every stage: `snapshot-dump` (public tables=120, ssl=require) · `nonempty` · `list` (TOC lists 120/120) · `gpg` (AES256 round trip byte-identical) · `restore` (`--exit-on-error --single-transaction` into a scratch `postgres:17` on the runner at 127.0.0.1, **not production**) · `compare` (120/120 row counts and content checksums equal) · `artifact-decrypt` (uploaded ciphertext decrypts byte-for-byte). | same run, job log |
| Artifact `db-backup-20261214T102037Z` (ID 16739896330, 781775 bytes, expires 2027-01-13). Encrypted dump 779034 bytes, sha256 `a798271a…a84021`. Integrity file sha256 `f80a803f…9ac212`. After downloading, `sha256sum` matched the manifest. Plain dump 778931 bytes, sha256 `74cf416d…f9bd`. | `gh run download` + `sha256sum`, 2026-12-14 |
| **Not verified:** the non-public schemas (Supabase `auth`/`storage`/`vault`) are in the dump but were not restore-tested. Indexes, constraints and foreign keys were restored without error but were not compared one by one. There is a single storage location (GitHub Actions artifacts), so the backup is **not multi-region**. The decryption was done inside the run only, not independently by an agent, because the passphrase is never handed to agents. Production RTO was not measured. Total public rows = 42, so the database is nearly empty and restore time is not a guide for a full one. | manifest `not_verified` · this table |
| RPO ≈ 6 h holds only if every scheduled run succeeds. The next scheduled run proves the schedule; one manual run does not. | `db-backup.yml` cron `0 0/6 * * *` |

### 0.3 Schedule check 2026-12-14T18:17Z (B1 — not proven)

| Fact | Evidence |
|---|---|
| Workflow state `active`. After the manual success at 10:19:57Z, **no `schedule` run exists** for the 12:00Z and 18:00Z slots at 18:17Z. | `gh run list --workflow db-backup.yml` · `gh api …/actions/workflows/db-backup.yml` |
| Before the secrets existed, scheduled runs started irregularly — 12 runs between 2026-12-06T23:46Z and 2026-12-14T02:59Z (≈1.5/day for a 4/day cron), gaps up to ~13 h. | same listing (runs 47718185499 … 49202137011) |
| Therefore RPO ≈ 6 h was **not met** by GitHub `schedule` as observed up to 18:17Z. | — |

### 0.4 Schedule re-check 2026-12-15T10:13Z (B1 — first scheduled success, RPO still not met)

| Fact | Evidence |
|---|---|
| **First scheduled success** on `waslah-app/market` with the secrets: run [49424768937](https://github.com/waslah-app/market/actions/runs/49424768937), event `schedule`, created 2026-12-14T23:59:34Z, finished 00:02:54Z, main `0f332c4c`; job «Encrypted database backup (fail-closed)» success; artifact `db-backup-20261215T000022Z` (781896 bytes, expires 2027-01-14). | `gh run view 49424768937` · `…/runs/49424768937/artifacts` |
| Gaps between successful recovery points: 10:19:57Z → 23:59:34Z = **13.7 h**; 23:59:34Z → 10:13Z (no run for the 06:00Z slot) = **10.2 h and still open**. Both exceed the 6 h target. | same listing |
| Verdict: the scheduled path works end-to-end with the secrets; the **schedule's frequency** does not hold 6 h (fix proposed in the CLM-0772 PR: `23 */3 * * *`). | — |

### 0.5 CLM-0875 (2026-12-28, owner decision D-1) — backups verified, **not retained**

| Fact | Evidence |
|---|---|
| `db-backup.yml` no longer uploads its encrypted copy as a GitHub Actions artifact. Each run still dumps, encrypts, decrypts, restores and compares (fail-closed, `backup.sh`), then deletes the ciphertext from the runner. | `.github/workflows/db-backup.yml` step `No copy retained (CLM-0875 · D-1)` |
| A successful run after CLM-0875 is **not a recovery point**. `rpo-from-history.py` counts only runs that stored a `db-backup-*` artifact; others are listed under `runs_success_without_stored_copy`. The measured RPO therefore grows from the last stored copy, and the weekly drill fails once the 7-day window has none. | `scripts/ops/dr-drill/rpo-from-history.py` |
| Since CLM-0888 no install step (`actions/setup-node`, `npm install -g corepack`, `pnpm install`) in `db-backup.yml`, `db-backup-proof.yml`, `dr-replacement-restore.yml`, `risk-0056-apply.yml`, `risk-0056-apply-proof.yml` or `risk-0067-dr-calibration.yml` inherits `SUPABASE_DB_URL` or `BACKUP_PASSPHRASE`: each blanks them in its step `env:`. `scripts/checks/validate-install-steps-no-secrets.py` (ci.yml) rejects a regression. | SECURITY_RULES §15 |
| Since CLM-0890 the manifest written by `scripts/ops/db-backup/backup.sh` says `rpo_note: "No RPO …"` instead of the former 3 h / 6 h target text, so the evidence file no longer contradicts the workflow. `validate-db-backup-schedule.py` rejects any `N h target` in that note. | `scripts/checks/validate-db-backup-schedule.py` |
| `dr-restore-drill.yml` and `dr-replacement-restore.yml` restore the newest run that still holds one unexpired copy (copies stored before CLM-0875, until their 30/90-day retention ends). | pick step in both workflows |
| Both workflows pick that run with one script, `scripts/ops/dr-drill/pick-backup-run.sh` (CLM-0878, CLM-0880). Candidates come from the repository artifact list, all pages, newest first. A candidate (or a dispatched `backup_run_id`) is used only if its run is `.github/workflows/db-backup.yml`, `conclusion` success, branch `main`, event `schedule` or `workflow_dispatch`, from this repository (not a fork), with exactly one unexpired `db-backup-*` artifact. Otherwise it is skipped and the next one is tried. If none passes, the drill fails closed with the owner action. | `pick-backup-run.sh` · `pick-run-selftest.sh` (step in `verify`) |
| `risk-0056-apply.yml` refuses `mode: apply` in `guard` (no stored pre-migration recovery point); `preflight` is unchanged. | guard step `Refuse apply without a retained pre-migration backup` |
| Copies uploaded before CLM-0875 are **not deleted** by this change. Deletion, and any rotation of `BACKUP_PASSPHRASE`, wait for an off-GitHub destination proven restorable (D-1). | owner decision D-1 |
| **Open:** the retained destination (public-key encryption so the runner cannot decrypt, WORM/Object Lock, separate failure domain) is designed separately and needs owner approval for any account, cost or secret. | — |

## 1. Secret inventory (names are exact; values are never written anywhere)

### 1.1 Needed for the automatic backup — **add these two first**

| Name | Read by | Purpose | Exact format | Least privilege |
|---|---|---|---|---|
| `SUPABASE_DB_URL` | `db-backup.yml` (every 3 h at :23 since CLM-0772, and as `workflow_call` from `risk-0056-apply.yml`, `risk-0056-cutover.yml`, `dr-render-cutover.yml`); also `risk-0056-cutover.yml` guard and `risk-0060-plaintext-probe.yml` (host/ref parsing only) | Source of the logical dump (`pg_dump -Fc` inside one exported `REPEATABLE READ READ ONLY` snapshot, `snapshot-dump.mjs`) | `postgresql://<role>.ppixaauyqoykrogwdxtv:<password>@<region>.pooler.supabase.com:5432/postgres?sslmode=require` — **session pooler, port 5432** (the transaction pooler 6543 is refused by `guard-target.py`, and a snapshot needs one session). The user must keep the Supavisor form `<role>.<project_ref>`: `db-backup.yml` derives the project ref from it and refuses a mismatch when called with `expect_project_ref`. Production ref = `ppixaauyqoykrogwdxtv`; never the retired `snlpxywskyqrjattbpgn` nor the DR `pvyuhjadrygqqdoczmnd`. | A **dedicated read-only backup role** (§2), not `postgres`. Nothing in this repository writes through `SUPABASE_DB_URL`: the URL written to LegacyHost by `risk-0056-cutover.yml` is `PRODUCTION_MIGRATION_DB_URL`, not this one. |
| `BACKUP_PASSPHRASE` | `db-backup.yml` (encrypt), `dr-restore-drill.yml` (decrypt), `dr-replacement-restore.yml`, `dr-render-cutover.yml`, `risk-0056-apply*.yml`, `risk-0056-cutover.yml` | GPG symmetric key (`--symmetric --cipher-algo AES256`) for the dump `wasla-db-<TS>.dump.gpg` and the integrity file `wasla-db-<TS>.integrity.json.gpg` | One line, **≥ 32 random characters** (e.g. password-manager generator, or `openssl rand -base64 48` run locally and pasted straight into the password manager). No trailing newline matters: the scripts feed it with `printf '%s'`. | Only GitHub Actions holds it in the repo; a **second copy offline** (password manager + sealed paper/vault). **Losing it makes every stored backup permanently unrecoverable** — there is no recovery path. |

### 1.2 Needed later for DR exercises (not for the scheduled backup)

| Name | Read by | Purpose / format | Note |
|---|---|---|---|
| `DR_REPLACEMENT_DB_URL` | `dr-replacement-restore.yml`, `risk-0067-dr-calibration.yml`, `dr-render-cutover.yml` | Restore target: DR project `pvyuhjadrygqqdoczmnd` only (`scripts/ops/m6-18b-dr/guard-replacement.py` refuses any other ref), session pooler **5432**, `sslmode=require`. | Needs write (restore) on the **DR** project only; must never point at production. |
| `LEGACY_HOST_API_KEY` | `dr-render-cutover.yml`, `render-deploy.yml`, `risk-0056-cutover.yml`, `risk-0060-render-tls.yml` | LegacyHost API key for repointing services. | Out of scope for backup; listed so the inventory is complete. |
| `SUPABASE_TEST_DB_URL` | `db-backup-proof.yml`, `risk-0056-apply-proof.yml` | TEST database only. Both workflows trigger only on push to old claim branches; the isolated proof (§6) replaces the need for it. | Optional. |
| `PRODUCTION_MIGRATION_DB_URL` | `risk-0056-apply*.yml`, `risk-0056-cutover.yml` | Lives in **Environment `production-migration`** (required reviewer, self-review prevented, `main` only). The environment does not exist in this repository yet. | Not needed for backup; recreate the environment before any migration workflow is used. |

## 2. Create the read-only backup role (owner, Supabase SQL editor of `ppixaauyqoykrogwdxtv`)

This is the least privilege the backup needs, following [Supabase's backup-role guidance](https://supabase.com/kb/troubleshooting/pg_dump-fails-with-query-would-be-affected-by-row-level-security-policy-1d5783):

```sql
-- password: generate it in the password manager; paste it here only, never in chat/issues/commits
create role wasla_backup_reader login password '<from-password-manager>' bypassrls;
grant pg_read_all_data to wasla_backup_reader;          -- read every table/view/sequence, no write
alter role wasla_backup_reader set default_transaction_read_only = on;
alter role wasla_backup_reader connection limit 2;       -- one backup session (+1 headroom)
```

- `bypassrls` is required: without it `pg_dump` fails (or silently would dump fewer rows) on tables with row-level security.
- `pg_read_all_data` grants read only; `default_transaction_read_only` blocks accidental writes even if the URL leaks; the snapshot transaction is already `READ ONLY`.
- The URL then uses user `wasla_backup_reader.ppixaauyqoykrogwdxtv`.
- **Not yet proven against Supabase:** the dump is of the whole database; some Supabase-managed objects may still deny a non-`postgres` role. If the first run fails with `permission denied for …`, do **not** widen the role blindly: record the object name from the log, and either grant `USAGE`/`SELECT` on that object only, or (temporary, documented decision) use the `postgres` role until the gap is fixed. The restore proof covers schema `public` (what the services write); `auth`/`storage`/`vault` are dumped but not restore-verified (see `backup.sh` header).

## 3. Add the secrets (owner, local terminal — never in chat)

Option A — GitHub CLI from your own machine, reading the value from the password manager (example with 1Password CLI `op`; Bitwarden `bw get password …` works the same). The value never appears on screen, in shell history or in argv:

```bash
op read "op://Wasla/wasla-market SUPABASE_DB_URL/url"   | gh secret set SUPABASE_DB_URL   -R uxxxug/wasla-market
op read "op://Wasla/wasla-market BACKUP_PASSPHRASE/password" | gh secret set BACKUP_PASSPHRASE -R uxxxug/wasla-market
```

Without a password-manager CLI, run `gh secret set SUPABASE_DB_URL -R uxxxug/wasla-market` with no `--body`: it prompts and reads the value from the terminal without echo; paste from the password manager and press Enter. Never use `--body "<value>"` (it lands in shell history).

Option B — GitHub UI: repository **Settings → Secrets and variables → Actions → New repository secret**, name exactly as in §1, paste the value.

Environment or repository secret? `db-backup.yml` runs unattended on a schedule (every 3 h at :23 since CLM-0772), so a required reviewer would block every scheduled backup; it is therefore a **repository** secret (the read-only role in §2 limits the blast radius). Write-capable production credentials (`PRODUCTION_MIGRATION_DB_URL`) belong in Environment `production-migration` with a required reviewer and deployment branch `main` only.

## 3a. Check the shape before the first run (CLM-0737)

Since CLM-0737 the backup job runs `scripts/ops/db-backup/check-secret-shape.py` right after the presence check and before any connection. It reports **every** shape problem in one run (scheme, port 5432 vs 6543, Supavisor user `<role>.<ref>`, production ref only, retired/DR/TEST ref refused, `sslmode` not weakened, database name, password present, passphrase one line and ≥ 32 characters). It prints only rule names, the port, the host class and the public project ref; it never prints the URL, user, host, password or passphrase, and it masks the password in the Actions log.

The owner can run the same check locally before setting the secret, without the value touching shell history:

```bash
SUPABASE_DB_URL="$(op read 'op://Wasla/wasla-market SUPABASE_DB_URL/url')" \
BACKUP_PASSPHRASE="$(op read 'op://Wasla/wasla-market BACKUP_PASSPHRASE/password')" \
python3 scripts/ops/db-backup/check-secret-shape.py
```

A valid shape is not a proof that the credentials work; only a green backup (§4) is. Proof suite: `bash scripts/checks/test-backup-secret-shape.sh` (governance check 30).

## 4. Verify without revealing anything

1. `gh secret list -R uxxxug/wasla-market` → shows the names and update time only.
2. Dispatch one backup: `gh workflow run db-backup.yml -R uxxxug/wasla-market --ref main`, then `gh run watch -R uxxxug/wasla-market`. Pass = job green, artifact `db-backup-<UTC timestamp>` with `backup-manifest.json`, `*.dump.gpg`, `*.integrity.json.gpg`; the manifest has `restore_all_match: true`, `content_checksums_verified: true`.
3. Dispatch the restore drill against that stored backup: `gh workflow run dr-restore-drill.yml -R uxxxug/wasla-market --ref main`. Pass = stages manifest → cipher → decrypt → restore → compare → **content** → **rto** all PASS and `drill.json` `rto_s` < 1800.
4. Record both run ids in a new evidence folder and close issue #5 only after steps 2–3 pass. Only then may RISK-0055 be re-evaluated — and P-1.3-style "measured restore under 30 min" is satisfied for **Market production data restore into an isolated postgres** only, not for a full service failover.

## 5. Rotation and incidents

| Event | Action |
|---|---|
| Scheduled rotation of `BACKUP_PASSPHRASE` (suggested every 6–12 months, or when anyone with access leaves) | Generate the new value in the password manager; **keep the old value** (label it with the date range) for at least the artifact retention (30 days scheduled, 90 days pre-migration) — older artifacts can only be decrypted with the old value. `gh secret set BACKUP_PASSPHRASE …` (§3). Run §4 steps 2–3. `dr-restore-drill.yml` always restores the newest artifact, so a drill after rotation proves the new key. |
| Rotation of the backup role password | `alter role wasla_backup_reader password '<new>'`, update `SUPABASE_DB_URL` (§3), run §4 step 2. |
| Suspected leak of `SUPABASE_DB_URL` | Rotate the role password immediately (above); the role is read-only, so the exposure is read access to data — treat as a data-exposure incident. |
| Suspected leak of `BACKUP_PASSPHRASE` | Rotate as above; artifacts are downloadable by anyone signed in to GitHub with read access to this **public** repository ([GitHub Docs](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts)), so a leaked passphrase exposes every artifact still in retention — consider deleting artifacts encrypted with the leaked key only after a new verified backup exists. |
| Loss of `BACKUP_PASSPHRASE` with no offline copy | All stored backups are unrecoverable. Set a new one and take a backup immediately. |

**Storage note (owner decision):** today the only backup copy is the GitHub Actions artifact of a **public** repository (encrypted, 30-day retention). There is no off-site copy outside GitHub and no PITR (RISK-0055, ADR-058 temporary RPO exception has passed its 2026-11-02 expiry). Options: (a) keep artifacts only (cheapest, single provider); (b) add a second encrypted copy to object storage with a write-only key (one more secret, needs a design PR); (c) Supabase PITR (cost; meets the 5 min RPO of ADR-052).

## 5b. PGDG signing key (CLM-0883 · SC-PG-01)

Every workflow that installs `postgresql-client` calls `scripts/ops/db-backup/pgdg-apt.sh install`. The script:
- downloads `ACCC4CF8.asc` over https;
- requires exactly one primary key with fingerprint `B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8`, and otherwise fails the job;
- installs the key in `/usr/share/keyrings/`, used only by the PGDG source (`signed-by=`).

The job's secrets are set to `""` in that step's environment.

| Event | Action |
|---|---|
| Backup or drill fails with `PGDG signing key fingerprint check failed` | Do **not** bypass the check. Confirm the new fingerprint from three independent channels: postgresql.org, keyserver.ubuntu.com, and Debian `postgresql-common` (`pgdg/apt.postgresql.org.asc`). Then update `PGDG_FPR` and `fixtures/pgdg-ACCC4CF8.asc` in one reviewed PR. Until it merges there is no new backup, so watch the RPO. |

**Limitation:** emptying the variables keeps them out of the install step's processes. It does not isolate the runner: a package that runs as root could still affect later steps. The fingerprint check is what blocks a substituted key.

## 5a. Docker-free restore test for a throw-away local database (CLM-0766)

`dr-isolated-restore-proof.yml`, `backup.sh` (via `risk-0056/verify-backup.sh`) and `restore-drill.sh` all start a scratch `postgres:17` with `docker run`, pinned by digest (`postgres:17@sha256:97fb5337…`, the same digest as the CI service containers and `infra/compose/compose.yaml`; CLM-0835, guarded by `scripts/checks/validate-container-image-pins.py` in `verify`). Where Docker is not available (a developer machine, a sandbox, a CI test database), use:

```bash
RESTORE_TEST_ADMIN_URL=postgresql://postgres@127.0.0.1:<port>/postgres \
RESTORE_TEST_SERVICES="customers marketplace search delivery" \
SEED_BASE_ROWS=200 \
  bash scripts/ops/dr-drill/local-restore-test.sh /tmp/restore-test
```

- Refuses any host other than `127.0.0.1` / `localhost` / `::1`. Creates and drops its own two databases (`wasla_rt_src_*`, `wasla_rt_dst_*`), even on failure.
- Source = the real migrations of the listed services + the same synthetic seeder (`seed-synthetic.mjs`, no production data, no PII). Passphrase generated with `openssl rand`, held only in the process, never printed.
- Stages: `pg_dump -Fc` → GPG AES256 → decrypt must be byte-identical → `pg_restore --exit-on-error --single-transaction` into a fresh database → per-table rows **and** content checksums identical (same `table-checksums.sh` / `checksum-settings.txt`) → a wrong passphrase must fail → a tampered ciphertext must fail. Prints totals only; writes `restore-test-manifest.json`.
- Measured 2026-12-13 on a local PostgreSQL 18 (no Docker): `marketplace` 13 tables / 87,000 rows, restore 5.25 s; `customers marketplace search delivery` 42 tables / 162,003 rows, restore 1.24 s; a non-loopback host refused at `stage=guard`.
- **Not proven by it:** a production backup, the scheduled `db-backup.yml` (needs the two owner secrets), Supabase platform schemas, production RTO.

## 6. What is proven vs not (updated 2026-12-14)

> **Schedule timezone (D-05, 2026-12-19):** `db-backup.yml` runs `23 */3 * * *` in **UTC**: 00:23, 03:23 … 21:23 UTC, which is 03:23, 06:23 … 00:23 Asia/Riyadh. A successful scheduled run is not, by itself, a backup (see the rows below).

| Claim | Status |
|---|---|
| The backup **mechanism** (`backup.sh` → GPG → decrypt-back → `pg_restore --exit-on-error --single-transaction` → per-table row counts **and** content checksums) and the drill (`restore-drill.sh`) work end-to-end on the real Market schema with synthetic data | **Proven in a TEST environment only** — `dr-isolated-restore-proof.yml`; run 47604529991: 124 tables, 2,758,058 synthetic rows, data restore 21.4 s; see [DR_ISOLATED_RESTORE_PROOF.md](../12-testing/DR_ISOLATED_RESTORE_PROOF.md). |
| A wrong passphrase, a tampered dump, a tampered integrity file and a silently changed value are each detected | **Proven in the TEST environment** (four negative controls in the same workflow). |
| A backup of the **production** database exists | **Proven once (manual):** run [49263770115](https://github.com/waslah-app/market/actions/runs/49263770115), 2026-12-14, `public` restored and compared 120/120 in an isolated scratch database (§0.2). One **scheduled** success (run [49424768937](https://github.com/waslah-app/market/actions/runs/49424768937), 2026-12-15T00:00Z); RPO ≤ 6 h is not met (gaps 13.7 h and 10.2 h+, §0.4). (2026-12-06: false — secrets missing.) |
| A restore of a production backup in < 30 min | **Not proven in this repository.** Historical (old repository): data restore 7.3–7.9 s, CLM-0432 RTO 195.4 s, replacement restore 471.1 s — older data sizes, different repository. |
| `auth` / `storage` / `vault` schemas restorable | Not proven (dumped, not verified). |
| RPO 5 min (ADR-052) | Not met (scheduled logical dumps every 3 h against a 6 h target, no PITR). |
| Structural equality (columns, types, constraints, indexes, sequences, triggers, functions, policies, grants) | Not proven — row counts and content checksums are not structural comparison. |
| A copy outside GitHub | None (single location: Actions artifacts). Owner decision with cost, §5 storage note. |
| Key separation (فصل المفاتيح) | **Not met.** `BACKUP_PASSPHRASE` is an Actions secret in `waslah-app/market`, the same repository whose artifacts hold the encrypted dumps: whoever has Actions/admin rights on the repository holds both the backup and its key. Where the key lives is an owner decision. |
| Immutable storage (WORM) | **Not met.** The dumps are Actions artifacts, which any writer can delete through the UI or API; there is no retention lock. Provider, location, retention and WORM are owner decisions. |
| Separation of duties (writer vs restorer) | **Not met.** The same workflow and the same identity write the backup, decrypt it and restore it; no separate restorer role or credential exists. |
