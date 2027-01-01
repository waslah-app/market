# WASLA HA, Capacity, and Disaster Recovery Architecture

**Last Updated:** 2026-09-28  
**Authority:** M6-18B (CLM-0381)  
**ADR:** [ADR-052](../15-decisions/ADR-052-ha-capacity-dr.md)  
**Related:** [SLO](SLO.md), LegacyHost Service Inventory (سجلٌّ محذوف، D-OWN-DEPLOY), [Platform](PLATFORM.md)

---

## 1. Overview

This document defines the High Availability (HA), capacity planning, and
Disaster Recovery (DR) architecture for all WASLA services. It is the
executable plan for achieving the RTO/RPO targets defined in the SLOs and
verified by the DR drill in [M6-18B_DRILL.md](../12-testing/M6-18B_DRILL.md).

### Current Infrastructure

| Component | Platform | Tier | HA Status |
|-----------|----------|------|-----------|
| 16 HTTP services | LegacyHost Free | — | Auto-restart, no HA |
| Database | Supabase managed PG | — | Managed, PITR available |
| Static apps | LegacyHost static sites | — | CDN-backed |
| CI/CD | GitHub Actions | — | Platform-managed |

---

## 2. RTO/RPO Targets

Recovery Time Objective (RTO) = how long until service is restored.  
Recovery Point Objective (RPO) = how much data loss is acceptable.

### Per-Tier Targets

| Tier | RTO | RPO | Rationale |
|------|-----|-----|-----------|
| T1 (orders, billing, dispatch) | 15 min | 5 min | Revenue-critical; outbox + PITR |
| T2 (marketplace, matching, delivery) | 30 min | 15 min | Core business; outbox replay |
| T3 (search, reputation, notifications) | 1 hour | 1 hour | Supporting; eventual consistency |

### Service-Level RTO/RPO

| Service | Tier | RTO | RPO | Recovery Method |
|---------|------|-----|-----|------------------|
| orders | T1 | 15 min | 5 min | LegacyHost restart + Supabase PITR |
| billing | T1 | 15 min | 5 min | LegacyHost restart + outbox replay + PITR |
| dispatch | T1 | 15 min | 5 min | LegacyHost restart + outbox replay + PITR |
| customers | T2 | 30 min | 15 min | LegacyHost restart + PITR |
| marketplace | T2 | 30 min | 15 min | LegacyHost restart + outbox replay + PITR |
| matching | T2 | 30 min | 15 min | LegacyHost restart + PITR |
| delivery | T2 | 30 min | 15 min | LegacyHost restart + outbox replay + PITR |
| identity | T1 | 15 min | 5 min | LegacyHost restart + PITR (auth-critical) |
| geography | T3 | 1 hour | 1 hour | LegacyHost restart (read-mostly) |
| search | T3 | 1 hour | 1 hour | LegacyHost restart (rebuildable from source) |
| reputation | T3 | 1 hour | 1 hour | LegacyHost restart + outbox replay |
| notifications | T3 | 1 hour | 1 hour | LegacyHost restart (best-effort delivery) |

---

## 3. Capacity Planning

### Current Capacity (Free Tier)

| Resource | Limit | Current Usage | Headroom |
|----------|-------|---------------|----------|
| LegacyHost services | 16/16 | 16 deployed | 0 (at capacity) |
| LegacyHost RAM per service | 512 MB | <100 MB typical | ~80% |
| LegacyHost CPU per service | Shared | Low | Adequate |
| Supabase DB connections | 60 (direct) / 200 (pooler) | <10 per service | ~85% |
| Supabase DB storage | 500 MB | <50 MB | ~90% |
| GitHub Actions minutes | 2,000/mo | ~500/mo | ~75% |

### Projected Capacity (6 months)

| Metric | Current | Projected | Action Required |
|--------|---------|-----------|-----------------|
| Services | 16 | 16 (stable) | None |
| Peak RPS | <10 | ~50 | Upgrade to Starter tier |
| DB connections | <10/svc | ~15/svc | Use pooler exclusively |
| DB storage | <50 MB | ~200 MB | Within Free tier |
| CI minutes | ~500/mo | ~800/mo | Within Free tier |

### Scaling Strategy

1. **Vertical (LegacyHost Starter):** Upgrade individual services to Starter ($7/mo)
   for dedicated CPU/RAM when a service exceeds Free tier limits.
2. **Horizontal (LegacyHost instances):** LegacyHost supports scaling to N instances
   on paid plans. The circuit breaker + bulkhead patterns from M6-18A enable
   safe horizontal scaling without cascading failures.
3. **Database (Supabase Pro):** Upgrade to Pro ($25/mo) for PITR, more
   connections, and larger storage when the Free tier is exceeded.
4. **Kubernetes:** Deferred to Stage D per PLATFORM.md. Not needed at current
   scale.

---

## 3a. Owner decision 2026-12-31 — backup/DR moves to the production phase (CLM-0908)

> **D-OWN-BKP-SCOPE** («ليس هذا وقته ولماذا هناك نسخ احتياطي في ماركت فقط دون باقي الخدمات لابد ان يكون هذا الامر خاص بالانتاج»), with **D-OWN-F001** and **D-OWN-DB-DEL**.

- The Market-only backup/restore mechanism is **removed**: `db-backup.yml`, `db-backup-proof.yml`, `dr-restore-drill.yml`, `dr-replacement-restore.yml`, `dr-isolated-restore-proof.yml`, `risk-0067-dr-calibration.yml`, `risk-0056-apply.yml`, `risk-0056-apply-proof.yml`, `risk-0060-plaintext-probe.yml`, and the scripts only they used (`scripts/ops/{db-backup,dr-drill,risk-0056,risk-0067-dr-calibration}`, part of `scripts/ops/m6-18b-dr`).
- **Kept, not backup machinery:** DR scenario 2 (database unavailable; fault injection on a throwaway postgres in the runner, no secret, no restore) moved alone to `.github/workflows/dr-scenario2-fault-injection.yml`, so a change to `packages/resilience/**` still runs it on the PR (CLM-0458).
- The 43 stored backups were deleted (D-OWN-F001), and the database behind `SUPABASE_DB_URL` is ordered wiped (D-OWN-DB-DEL).
- **There is no backup and no restore point today.** That is accepted temporarily as RISK-0076, because no production data exists.
- **In the production phase**, backup/DR is designed once for the whole system (Market, Core, Move Pro, Trust, Tools), each product with its own database, and a provider-independent destination (D-OWN-DEPLOY).
- The sections below (§4 to §6) describe the **retired** mechanism and are kept as history only. They are not the plan of record.
- The self-hosted stack in `infra/compose/` keeps its own local backup profile; it is not affected by this decision.

## 4. Backup Strategy

### Database Backups (Supabase)

| Type | Frequency | Retention | Method |
|------|-----------|-----------|--------|
| Daily backup | Every 24h | 7 days | Supabase managed (Free tier) |
| PITR (Point-in-Time Recovery) | Continuous | 7 days | Supabase Pro required |
| Manual backup | On-demand | 30 days | `pg_dump` to external storage |

### Application State Backups

| Component | Backup Method | Frequency | Retention |
|-----------|--------------|-----------|-----------|
| Outbox tables | Supabase backup | Daily | 7 days |
| Consumed event ledgers | Supabase backup | Daily | 7 days |
| Service token replay stores | Supabase backup | Daily | 7 days |
| Relay checkpoints | Supabase backup | Daily | 7 days |

### Configuration Backups

| Component | Backup Method | Location |
|-----------|--------------|----------|
| Terraform state | Remote backend (LegacyHost) | `infra/terraform/` |
| Environment configs | Git (encrypted secrets) | `infra/environments/` |
| Service inventory | Git | `docs/08-infrastructure/` |

---

## 5. Failover Strategy

### Service-Level Failover

Each LegacyHost service has:
- **Health check:** `GET /health` endpoint (Fastify, returns 200 when healthy)
- **Auto-restart:** LegacyHost restarts crashed services automatically
- **Circuit breaker:** Prevents cascading failures to downstream services (M6-18A)
- **Bulkhead:** Limits concurrent in-flight operations (M6-18A)

### Database Failover

Supabase provides:
- **Managed HA:** Automatic failover for database instances (Pro tier)
- **Read replicas:** Available on Pro tier for read scaling
- **PITR:** Point-in-time recovery to any second within retention window (Pro)

For Free tier:
- **Manual recovery:** Restore from daily backup via Supabase dashboard
- **RPO:** Up to 24 hours (daily backup only)
- **Upgrade path:** Pro tier for PITR and managed HA

### Regional Failover

Current: Single-region (Supabase ap-northeast-2, LegacyHost same region).  
Future: Multi-region deployment when traffic justifies (Stage D/Kubernetes).

---

## 6. DR Drill Procedure

### Drill Scope

The DR drill verifies that:
1. A service can be restored from crash within RTO
2. Database state can be recovered from backup within RTO
3. Outbox replay recovers in-flight events after service restart
4. Circuit breaker prevents cascading failures during outage

### Drill Steps

1. **Simulate service crash:** Stop a T1 service (e.g., billing)
2. **Verify health check:** Confirm `/health` returns non-200
3. **Verify circuit breaker:** Confirm downstream services reject calls (M6-18A)
4. **Restart service:** `render restart <service-id>` or LegacyHost auto-restart
5. **Verify recovery:** Confirm `/health` returns 200
6. **Verify outbox replay:** Confirm pending outbox events are delivered
7. **Measure RTO:** Record time from crash to recovery
8. **Verify data integrity:** Confirm no data loss within RPO

### Drill Evidence

See [M6-18B_DRILL.md](../12-testing/M6-18B_DRILL.md) for the recorded drill results.

---

## 7. Dependency Failure Behavior

The resilience patterns from M6-18A provide the following failure behavior:

| Dependency | Failure Mode | System Behavior | Recovery |
|------------|-------------|-----------------|----------|
| Supabase DB | Connection timeout | Circuit breaker trips after 5 failures | Half-open probe after 30s cooldown |
| Supabase DB | Slow query | Timeout fires at configured deadline | Retry with backoff |
| Downstream service | Unavailable | Circuit breaker rejects calls | Half-open probe after cooldown |
| Downstream service | Slow response | Timeout fires | Retry with backoff |
| LegacyHost platform | Service crash | Auto-restart | Health check recovery |
| Network | Partition | Circuit breaker isolates | Probe-based recovery |
| Process restart | State loss | Circuit breaker can be reset | Outbox replay recovers events |

### Outbox Recovery

The outbox pattern (packages/outbox) ensures:
- Events are persisted to the database before being published
- A relay loop drains the outbox and publishes events
- If the relay crashes, it resumes from the last checkpoint
- Duplicate events are tolerated via consumed-event ledgers

### Duplicate Event Tolerance

Each consumer maintains a consumed-event ledger:
- Events are idempotent (same event processed twice = same result)
- The ledger records which events have been consumed
- On restart, the consumer skips already-consumed events

## Restore drill and measured RPO/RTO (CLM-0430, 2026-10-02)

- Periodic drill: `.github/workflows/dr-restore-drill.yml` (weekly + manual). It restores the **stored** scheduled backup artifact into an isolated postgres:17 and compares it, fail-closed, with a negative control.
- Measured RPO (db-backup history, 7 days): worst **10.21 h**, median 5.21 h. ADR-052 T1 RPO of 5 min is **not met**.
- Measured RTO parts: data restore 7.3–7.9 s · repoint and redeploy of 17 services 97 s · service outage recovery about 37 s. An end-to-end restore into a real replacement Supabase project is not measured.
- Owner gate: accept a longer RPO (ADR-052 amendment) or provide PITR; decide on fault-injection scenarios 2 and 5.
- Evidence: [2026-10-02T070000Z-clm-0430-m6-18b-restore-drill](../12-testing/ci-evidence/2026-10-02T070000Z-clm-0430-m6-18b-restore-drill/README.md).

## Catastrophic DR test and temporary RPO acceptance (CLM-0432, 2026-10-02)

- Retired project `snlpxywskyqrjattbpgn` (least-risk choice; the TEST DB has no connection string): `DROP SCHEMA public CASCADE`, then a restore from a pre-verified encrypted backup. **RTO 195.4 s** (fault → integrity verified); detection 1.3 s; restore 182.5 s; **0 rows lost** in that window; data, schema, grants and `pg_trgm` identical.
- Not proven: production RTO with live service failover, a new replacement project, a restore of `auth`/`storage`/`vault`, PITR, RPO 5 min, DR scenario 2.
- Owner decision: the measured RPO (worst 10.21 h, median 5.21 h) is accepted **temporarily** until PITR/WAL is provided or a permanent decision formally amends the target. ADR-052 (5 min) is unchanged and its target is not met.
- Evidence: [2026-10-02T091300Z-clm-0432-m6-18b-dr-catastrophic-old-project](../12-testing/ci-evidence/2026-10-02T091300Z-clm-0432-m6-18b-dr-catastrophic-old-project/README.md).


## Temporary RPO exception recorded as an ADR (CLM-0434, 2026-10-02)

- [ADR-058](../15-decisions/ADR-058-temporary-rpo-exception.md) records the owner's temporary acceptance of the measured RPO: worst 10.21 h, median 5.21 h. It is an exception to ADR-052 §1, not an amendment, and the 5 min target stays unmet.
- PITR or an equivalent WAL solution is deferred for budget reasons only. RISK-0055 stays `mitigating`. Review 2026-10-13, hard expiry 2026-11-02. The exception ends early when PITR/WAL is provided, or when a permanent ADR formally amends the target.
- M6-18B stays `Blocked`: DR scenario 2 and a full replacement-project restore are still unexecuted.

---

### Correction by addition: measured dependency-failure behaviour (CLM-0436, 2026-10-02)

The table in §7 describes the **intended** behaviour of M6-18A. What DR scenario 2 measured on the unchanged billing service ([evidence](../12-testing/ci-evidence/2026-10-02T153600Z-clm-0436-m6-18b-dr-scenario2-replacement/README.md)) is different:
- **DB connection drop:** the process crashes (unhandled pool `'error'`). LegacyHost restarts it, so this is not degradation.
- **DB down:** `503` on every call, with no circuit breaker. `@wasla/resilience` is imported by no service.
- **Partition:** calls hang without a bound (no `connectionTimeoutMillis`).
- **Health:** `/health` reports `ok` during the outage.

RISK-0058 tracks the fix.

**Replacement-project restore** (`pvyuhjadrygqqdoczmnd`, $0):
- `public` 120/120 tables, 38/38 rows; data RTO 471.1 s; first DB-backed service answer after 2.6 s.
- auth, storage and vault: 0 rows at the source. They need separate setup: auth settings and keys, storage file bytes, and the vault root key.
- **Still not proven:** production failover RTO including the LegacyHost repoint; RPO 5 min (ADR-058 exception).

## Database failure containment (CLM-0438, 2026-10-02)

The §7 "DB down" row is now wired as follows, per [ADR-059](../15-decisions/ADR-059-db-failure-containment.md):

- **Pools:** every runtime pool is guarded, with connect 5 s, query 15 s, `error` listeners, and a breaker that opens after 5 failures with a 30 s cooldown and is reset by the probe.
- **Health:** every health path answers 503 `x-wasla-database: down` while the database is down.
- **Delivery:** keeps `500 DELIVERY_INTERNAL_ERROR` for a non-idempotent write. It is fast, and it does not say "retry".

DR scenario 2 re-run (local): PASS 19/19, with recovery about 1 s after the DB returns ([evidence](../12-testing/ci-evidence/2026-10-02T180000Z-clm-0438-risk-0058-db-failure-containment/README.md)).

DR environment: the replacement Supabase project `pvyuhjadrygqqdoczmnd` is kept for periodic DR drills only. It has no cutover, no LegacyHost link and no live use, and it is isolated from production `ppixaauyqoykrogwdxtv`.

تم اتخاذ القرار بموجب التفويض الكتابي بتاريخ 2026-09-30 — "MASTER REPAIR & MERGE".


## Backup secrets missing after the repository move; isolated mechanism proof (CLM-0720, 2026-12-06)

- **State:** `uxxxug/wasla-market` has no Actions secrets and no environments. `db-backup.yml` failed its last 4 scheduled runs fail-closed (`SUPABASE_DB_URL secret is missing`): 47583537243, 47533377180, 47483670659, 47415473566 (issue #5). **There is currently no backup of production produced by this repository.**
- **Owner procedure (historical — superseded by §3a, CLM-0915; do not follow):** [DB_BACKUP_SECRETS.md](../14-runbooks/DB_BACKUP_SECRETS.md) — exact secret names/formats, a read-only `pg_read_all_data` + `BYPASSRLS` backup role, `gh secret set NAME -R uxxxug/wasla-market` from a password manager, verification, rotation. The missing-secret error of `db-backup.yml` and `dr-restore-drill.yml` now points to it and lists every missing secret.
- **Integrity strengthened:** `backup.sh` now also stores an encrypted `*.integrity.json.gpg` with per-table row counts and content checksums from the dump snapshot; `restore-drill.sh` adds stage `content` (rows + checksums, required in both drills) and stage `rto` (fails above `DRILL_RTO_LIMIT_SECONDS`, 1800 s in both drills). `dr-restore-drill.yml` (weekly, Monday 04:30 UTC) opens/updates an issue when it fails.
- **Test-environment proof:** `dr-isolated-restore-proof.yml` runs the real `backup.sh` and `restore-drill.sh` on a disposable postgres:17 with the real Market schema and synthetic data, plus three-way checksum and schema cross-checks and four negative controls. Details and run ids: [DR_ISOLATED_RESTORE_PROOF.md](../12-testing/DR_ISOLATED_RESTORE_PROOF.md). **Not production evidence.**
- **Still not proven:** a production backup; a production restore under 30 min; auth/storage/vault restore; RPO 5 min (ADR-058 exception expired 2026-11-02); an off-site copy outside GitHub (artifacts of a public repository are the only copy).

## Scenario 2 harness schema preparation (CLM-0819, 2026-12-20)

- The throwaway postgres used by DR scenario 2 now applies both the billing and identity migrations before the fleet starts. Since CLM-0812, identity only checks the migration-owned `wasla_public_id_seq` at boot and fails closed when it is absent; preparing only the billing schema left `E4.started` at 16/17 (Market #102).
- The measured result on `6180148a` is `E4.started` 17/17 with no exclusions and `VERDICT: PASS` for E1–E4 ([run 50632753669](https://github.com/waslah-app/market/actions/runs/50632753669/job/156235111323)).
- This is harness preparation only. It does not run against production, does not close M6-18B, and is not a DR or production-readiness verdict.

## Scenario 2-only dispatch guard (CLM-0821, 2026-12-20)

- `dr-replacement-restore.yml` now keeps the external replacement restore fail-closed: `replacement` is skipped on `pull_request` and `push`, and on `workflow_dispatch` it requires both `run_replacement=true` and the owner-controlled repository variable `DR_REPLACEMENT_RESTORE_APPROVED=true`.
- A dispatch with the default `run_replacement=false` runs `scenario2` only. It uses no secret and does not connect to the replacement project, production, Supabase, or LegacyHost.
- The guard is a workflow gate, not an independent approval record. No replacement run is executed or authorized by this change; the replacement project `pvyuhjadrygqqdoczmnd` remains DR-only and isolated from production `ppixaauyqoykrogwdxtv`.
