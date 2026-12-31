# ADR-079: الاستضافةُ المحلّيّةُ لـMarket — حزمةُ Compose للخدماتِ النشطةِ وحدَها، بحارسٍ وبرهانٍ آليّ

**Status:** Accepted (engineering). Deployment is **not** authorised by this ADR.
**Date:** 2026-12-17
**Decider:** مالكُ البرنامج — «WASLA MASTER ENGINEERING TAKEOVER DIRECTIVE» (2026-12-16) §11 وقرارُه في 2026-12-17: الاستضافةُ على خادمٍ محلّيٍّ مملوك، وRender خارجَ الخطّة.
**Related:** [ADR-073](./ADR-073-render-test-environment-only.md) · [ADR-076](./ADR-076-integration-through-wasla-core-ownership-freeze.md) · [ADR-077](./ADR-077-store-order-fulfillment-through-wasla-core.md) · [ADR-040](./ADR-040-backup-restore-policy.md) · [`LOCAL_HOSTING.md`](../08-infrastructure/LOCAL_HOSTING.md) · CLM-0791 · M6-18B

## Context

- No Compose file, edge, or owned-server backup existed in the repository; every deploy path targeted Render.
- Under ADR-076, 11 of the 16 service packages are frozen (owned by CORE / MOVE). Their image migrations exit 78 by design.

## Decision

- **D1 — Scope is the ownership register.** `infra/compose/compose.yaml` runs only packages whose status is `active` or `partially-frozen` *and* that can start in production: marketplace, search, delivery. `customers` sits behind the `core-identity` profile (it refuses production until CORE identity verification is wired, ADR-076). `partners` is migrated but not run (no start script).
- **D2 — One image, by digest.** The Market image comes only from `WASLA_MARKET_IMAGE` (no default). PostgreSQL and Caddy are pinned by `@sha256`.
- **D3 — Least privilege in the database (revised 2026-12-19 after review of #85).** Four roles, set up by `postgres/10-roles.sh` and then the same `infra/db/roles/least-privilege.sql` that CI exercises in #75 (CLM-0779): `wasla_admin` for init only; `wasla_migrator` owns the schema and every table and is used only by the `migrate` service (`MIGRATION_DATABASE_URL` from `migrate.env`, not visible to the services); `wasla_runtime` is DML only (no DDL, no TRUNCATE, no ownership, no trigger or RLS disabling; `DATABASE_URL` from `market.env`); `wasla_backup` has `pg_read_all_data` only. None is SUPERUSER / CREATEDB / CREATEROLE / REPLICATION / BYPASSRLS. Passwords reach PostgreSQL from secret files read inside psql, never through a process argument, and the init session disables statement logging first. Superseded: one `wasla_app` role for both migrations and services. The reviewer pointed out that it owned every table and could therefore DROP, TRUNCATE and disable triggers and RLS.
- **D4 — One published port.** Only the edge publishes 80/443. Everything else is on an `internal: true` network.
- **D5 — Backup is encrypted and proven by restore (revised 2026-12-19).** `backup.sh` runs as `wasla_backup` and pipes `pg_dump -Fc` into `gpg --encrypt --recipient-file`. Only the public key is on the host, and plaintext never touches disk. It writes `*.dump.gpg` plus a sha256 file. `restore-drill.sh` needs the private key, which is kept off the host. It checks the sha256 first, then decrypts and restores in one pipe inside a `--network none` container, and compares the content fingerprint. Without the key, or with a different key, the drill fails. The image is Debian `postgres:17` pinned by digest, because alpine has no encryption tool. This is not a complete backup/DR proof: off-site copy, WORM, retention, PITR and the custody of the private key are owner decisions.
- **D6 — Guard and proof.** `scripts/checks/validate-local-stack.sh` with `scripts/checks/validate-local-stack.py` (9 mutation cases) enforces D2–D4 and the edge ↔ `infra/render/app-rewrites.json` mapping on the resolved Compose config. `scripts/local/stack-smoke.sh` in `.github/workflows/deploy-smoke.yml` boots the stack and measures 22 claims.

## Not decided here (owner)

Server specification, DNS and real TLS certificate (the default `localhost` site uses Caddy's internal CA; nothing here proves a public certificate or its renewal), off-site backup provider/location/retention/WORM, private backup key custody and rotation, whether `deploy-compose-smoke` and `deploy-k8s-smoke` (formerly `local-stack`) become required checks, and production cutover.

## Consequences

- The label READY FOR LOCAL DEPLOYMENT stays unavailable until the stack runs on the owner's server.
- Open gaps G1–G6 are listed in `LOCAL_HOSTING.md` §5.
