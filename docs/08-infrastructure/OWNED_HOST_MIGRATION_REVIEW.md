# Market: LegacyHost → project-owned host, migration review (prepared, not approved)

| | |
|---|---|
| **Status** | **Prepared for owner review. Nothing in this document has been executed or approved.** |
| **Date / claim** | 2026-12-13 · CLM-0764 (market audit, directive §10 item 9) |
| **Governing decisions** | Directive §4.6: primary hosting is a local server the project owns; Market's LegacyHost is frozen; no change to LegacyHost, Market data or production settings without the owner's approval; Market's freeze does not stop the rest of the project. §4.7: multi-site backup and DR with RPO/RTO per critical service. |
| **Not touched** | LegacyHost workspace, `infra/legacy-host/deploy-target.json` (`mode: frozen`), Supabase production `ppixaauyqoykrogwdxtv`, any secret, any DNS record. |

## 1. What exists today (measured from the repository, 2026-12-13, `main` `1caeec0a`)

| Area | Finding | Evidence |
|---|---|---|
| Migration plan | **None exists.** No document or ADR plans a move from LegacyHost to an owned host. `<سجلٌّ محذوف>` is a LegacyHost ↔ Supabase DR drill, not a hosting move. | `rg` over `docs/` |
| Compute | LegacyHost, frozen: 24 `wasla-*` resources (21 web services, 3 static sites) as last measured on 2026-10-16 (CLM-0574; not re-measured, LegacyHost is frozen). `infra/terraform/render.tf` has 19 `render_*` resources; `infra/kubernetes/` and `infra/docker/` are empty. `PLATFORM.md`: compute is "deferred". | `deploy-target.json`, `render.tf`, `docs/08-infrastructure/PLATFORM.md` |
| Images | One multi-stage `Dockerfile` (pinned `node:26.15.0-alpine` digest, reproducible `SOURCE_DATE_EPOCH`), signed with SBOM attestation in CI (`CONTAINER_IMAGES.md`). This is the portable unit for the move. | `Dockerfile`, `docs/08-infrastructure/CONTAINER_IMAGES.md` |
| Database | Supabase managed PostgreSQL 17. RISK-0069 (open/high): 17 LegacyHost services share the production database through env group `wasla-prod-db`; `isolation_evidence = null`. | `RISK_REGISTER.md` RISK-0069 |
| Backups | **Corrected 2026-12-15:** `waslah-app/market` now has the Actions secrets `SUPABASE_DB_URL` and `BACKUP_PASSPHRASE` (names only, from `gh secret list`), and the scheduled `Database backup (RISK-0055 mitigation)` run 49621812579 (2026-12-15T19:00Z, `main` `0f332c4c`) concluded `success`. Earlier, every run failed closed for want of those secrets (latest 49027769105, 2026-12-12). One successful run is not a proven restore: `db-backup.yml` restores the `public` schema inside the same run with the same key; no independent restore outside the run has been measured, and retention and off-site copy are not evidenced. | runs 49621812579 and 49027769105; `docs/14-runbooks/DB_BACKUP_SECRETS.md` |
| Monitoring | `service-health.yml` probes the public LegacyHost `/health` endpoints (23 Singapore targets) and succeeds. | `infra/observability/targets/legacy-singapore.targets` |
| Precedent | Move Pro has CasaOS deployment definitions (`deploy/casaos/`, self-hosted object storage); its running state on the owned host is not verified here. | `wasla-move-pro` ADR-0294, `deploy/casaos/` |

## 2. Gaps that block a move (each is a prerequisite, not a step to run now)

1. **No proven restore from a current backup.** A move without a verified restore from a fresh backup is not acceptable (§4.7). *Corrected 2026-12-15:* the two backup secrets are now set in `waslah-app/market` and scheduled run 49621812579 succeeded; what remains is a restore drill of that artefact into an isolated database, with timings recorded.
2. **Production database isolation (RISK-0069).** Whatever is moved must point at a database that is named and approved for it. Decide first whether the data stays on Supabase (compute moves only) or moves to PostgreSQL on the owned host (compute + data).
3. **No owned-host runtime definition for Market.** Needs a compose (or equivalent) file per service group, health checks, restart policy, resource limits, and a reverse proxy with TLS. Can be prepared and tested locally now; not deployed.
4. **Secrets inventory.** `SECRET_INVENTORY.md` lists names; the owned host needs a secret store (not files in git, not env groups copied from LegacyHost). Values move only by the owner.
5. **Inbound and outbound integrations.** Telegram webhooks (bots) and any CORE base URL that names a LegacyHost hostname (to be inventoried from the repository's config, not from LegacyHost); each needs a planned `setWebhook`/config change at cut-over (owner step; values never in chat).
6. **INC-0007 / INC-0008.** Any use of the LegacyHost API during the move needs a credential the owner has rotated; INC-0007 is `Closed` by owner statement (2026-12-15, record kept); revocation of the old LegacyHost key was not measured by the executor, so any key used for the move must be one the owner issued after 2026-10-16 (`INCIDENTS.md`, CLM-0764).

## 3. Proposed sequence (for the owner to approve, change or reject)

LegacyHost is excluded from the plan (owner decision 2026-12-17, CLM-0787 in `infra/legacy-host/deploy-target.json` `$comment`; Core #158 §5.7). It appears below only as history. Each phase ends with measured evidence; failure of a gate stops the move at the previous owned-host state.

| Phase | Work | Gate (evidence) | Who |
|---|---|---|---|
| P0 | Decisions: data location (Supabase vs owned PostgreSQL), domain/TLS approach, which services move first, acceptable downtime window. | Written owner decision | Owner |
| P1 | Backups working (gap 1) and a restore drill into an isolated database. | Green `db-backup.yml` run + restore checksum/row counts | Owner (secrets) → engineering |
| P2 | Owned-host definition: compose for Market services from the signed image, local PostgreSQL 18 for a staging copy, reverse proxy, health checks. | Full stack up on the owned host against a **restored copy**, `/health` green, `pnpm test` + core-e2e green against it | Engineering (can prepare now) |
| P3 | Shadow run: owned host serves staging traffic; owned-host monitoring targets added. | 7 days of SLO data | Engineering + owner |
| P4 | Cut-over per service group during the approved window: freeze writes, final backup, restore/point at target DB, switch DNS/webhooks, verify. | Per-service `/health`, read/write probe, webhook delivery, CORE signals relayed | Owner approves each group |
| P5 | Rollback window: the previous release on the owned host is kept deployable for an agreed period. LegacyHost, already excluded (CLM-0787), is history and is not a rollback target. | No rollback triggered for the agreed period | Owner |

**Rollback at every phase:** to the previous release on the owned host, or by stopping writes; database untouched until P4. LegacyHost is not a rollback target (CLM-0787). This plan deletes no LegacyHost resource; LegacyHost's decommissioning is the owner's.

## 4. What engineering can prepare now without touching LegacyHost or production

- The compose definition and reverse-proxy config for the owned host, validated locally (P2), under a new claim.
- A restore-drill script that targets only an isolated, explicitly named database (reusing the `guard-replacement.py` refusal pattern).
- Monitoring targets for the owned host.

## 5. Owner decisions needed

1. Data location after the move (Supabase managed vs PostgreSQL on the owned host).
2. Backups beyond the secrets (present since 2026-12-14, §1): an independent restore test, a copy outside GitHub, and key separation / WORM (owner decision: provider, location, retention).
3. Approval of the sequence above (or a different one) and of the downtime window.
4. Evidence for INC-0007 closure before any LegacyHost API use.
