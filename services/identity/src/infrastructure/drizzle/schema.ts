/**
 * Drizzle schema for the Identity service — mirrors the canonical data
 * contract (services/identity/contracts/schema.sql) so queries are type-safe.
 *
 * Source of truth = schema.sql (ADR-004). This Drizzle schema is the
 * type-safe projection used by the Postgres repository adapter. Column
 * types, CHECK constraints, UNIQUE constraints and FKs match schema.sql.
 *
 * The wasla_public_id sequence + the updated_at trigger are implementation
 * details; both are created by schema.sql (the sequence also by migration
 * 0004_public_id_sequence), not modeled here. Runtime only checks the
 * sequence (db.ts assertPublicIdSequence).
 */

import { sql } from "drizzle-orm";
import {
  pgTable,
  uuid,
  text,
  integer,
  bigserial,
  boolean,
  timestamp,
  jsonb,
  check,
  uniqueIndex,
  index,
  foreignKey,
  unique,
} from "drizzle-orm/pg-core";

import type { IdentityEvent } from "@wasla/contracts-identity";

/** identity_users — the core Wasla user (Wasla identity). */
export const identityUsers = pgTable(
  "identity_users",
  {
    internalUuid: uuid("internal_uuid")
      .primaryKey()
      .default(sql`gen_random_uuid()`),
    waslaPublicId: text("wasla_public_id").notNull().unique("identity_users_wasla_public_id_key"),
    status: text("status").notNull().default("active"),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .default(sql`now()`),
    updatedAt: timestamp("updated_at", { withTimezone: true })
      .notNull()
      .default(sql`now()`),
    version: integer("version").notNull().default(1),
  },
  (table) => [
    uniqueIndex("uq_identity_users_public_id").on(table.waslaPublicId),
    check(
      "identity_users_status_check",
      sql`${table.status} IN ('active','suspended','deleted','recovery_in_progress')`,
    ),
  ],
);

/** identity_links — external identity links (telegram/phone/email/...). */
export const identityLinks = pgTable(
  "identity_links",
  {
    id: bigserial("id", { mode: "number" }).primaryKey(),
    userInternalUuid: uuid("user_internal_uuid").notNull(),
    provider: text("provider").notNull(),
    externalId: text("external_id").notNull(),
    verified: boolean("verified").notNull().default(false),
    linkedAt: timestamp("linked_at", { withTimezone: true })
      .notNull()
      .default(sql`now()`),
  },
  (table) => [
    unique("identity_links_provider_external_id_key").on(
      table.provider,
      table.externalId,
    ),
    index("ix_identity_links_user").on(table.userInternalUuid, table.provider),
    foreignKey({
      name: "identity_links_user_internal_uuid_fkey",
      columns: [table.userInternalUuid],
      foreignColumns: [identityUsers.internalUuid],
    }).onDelete("restrict"),
    check(
      "identity_links_provider_check",
      sql`${table.provider} IN ('telegram','phone','email','web','mobile')`,
    ),
  ],
);

/** identity_history — username / link change log (no new user on username change). */
export const identityHistory = pgTable(
  "identity_history",
  {
    id: bigserial("id", { mode: "number" }).primaryKey(),
    userInternalUuid: uuid("user_internal_uuid").notNull(),
    field: text("field").notNull(),
    oldValue: text("old_value"),
    newValue: text("new_value").notNull(),
    effectiveAt: timestamp("effective_at", { withTimezone: true })
      .notNull()
      .default(sql`now()`),
    source: text("source").notNull(),
  },
  (table) => [
    index("ix_identity_history_user_field").on(
      table.userInternalUuid,
      table.field,
      sql`${table.effectiveAt} DESC`,
    ),
    foreignKey({
      name: "identity_history_user_internal_uuid_fkey",
      columns: [table.userInternalUuid],
      foreignColumns: [identityUsers.internalUuid],
    }).onDelete("restrict"),
    check(
      "identity_history_field_check",
      sql`${table.field} IN ('telegram_username','phone','link','status')`,
    ),
    check(
      "identity_history_source_check",
      sql`${table.source} IN ('customer_bot','driver_bot','partner_bot','recovery','admin','system')`,
    ),
  ],
);

/** identity_recovery_requests — account recovery requests. */
export const identityRecoveryRequests = pgTable(
  "identity_recovery_requests",
  {
    id: uuid("id").primaryKey().default(sql`gen_random_uuid()`),
    userInternalUuid: uuid("user_internal_uuid").notNull(),
    verificationMethod: text("verification_method").notNull(),
    status: text("status").notNull().default("verification_pending"),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .default(sql`now()`),
    resolvedAt: timestamp("resolved_at", { withTimezone: true }),
  },
  (table) => [
    foreignKey({
      name: "identity_recovery_requests_user_internal_uuid_fkey",
      columns: [table.userInternalUuid],
      foreignColumns: [identityUsers.internalUuid],
    }).onDelete("restrict"),
    check(
      "identity_recovery_requests_verification_method_check",
      sql`${table.verificationMethod} IN ('phone_otp','email_otp','admin_assisted')`,
    ),
    check(
      "identity_recovery_requests_status_check",
      sql`${table.status} IN ('verification_pending','completed','rejected')`,
    ),
  ],
);

/** identity_outbox — Domain Events outbox (published to Kafka later). */
export const identityOutbox = pgTable(
  "identity_outbox",
  {
    id: bigserial("id", { mode: "number" }).primaryKey(),
    eventId: uuid("event_id").notNull().unique("identity_outbox_event_id_key"),
    eventType: text("event_type").notNull(),
    eventVersion: text("event_version").notNull(),
    aggregateId: uuid("aggregate_id").notNull(),
    payload: jsonb("payload").notNull().$type<IdentityEvent>(),
    occurredAt: timestamp("occurred_at", { withTimezone: true })
      .notNull()
      .default(sql`now()`),
    publishedAt: timestamp("published_at", { withTimezone: true }),
  attempts: integer("attempts").notNull().default(0),
    lastError: text("last_error"),
    traceId: text("trace_id"),
  },
  (table) => [
    // فهرسٌ جزئيٌّ غيرُ فريدٍ — يلتقطُ الأحداثَ غيرَ المنشورةِ فقط. الفريدُ على
    // occurred_at كان خطأً كامناً يمنعُ حدثَينِ بنفسِ الطابعِ الزمنيِّ — والعقدُ
    // (contracts/schema.sql) جزئيٌّ غيرُ فريدٍ، فصُحِّحَ الإسقاطُ ليتطابقَ.
    index("ix_identity_outbox_unpublished")
      .on(table.id)
      .where(sql`"identity_outbox"."published_at" IS NULL`),
  ],
);

/**
 * identity_sessions — جلساتُ البشر (**M1-02** · **ADR-019**).
 *
 * الفهرسُ الفريدُ الجزئيُّ على `init_data_hash` هو **ضمانةُ منعِ الإعادة**:
 * لا ذاكرةَ عمليّةٍ تُغني عنه لأنّ النسخَ لا تتشارك ذاكرةً. وجزئيٌّ لأنّ
 * القنواتَ التي لا init-data لها تُخزّن NULL، ولو كان الفهرسُ كاملاً لَمنعَ
 * وجودَ أكثرَ من جلسةٍ واحدةٍ بلا init-data في بعضِ الدلالات.
 */
export const identitySessions = pgTable(
  "identity_sessions",
  {
    id: uuid("id").primaryKey().default(sql`gen_random_uuid()`),
    userInternalUuid: uuid("user_internal_uuid").notNull(),
    actorType: text("actor_type").notNull().default("customer"),
    channel: text("channel").notNull(),
    tokenHash: text("token_hash").notNull(),
    initDataHash: text("init_data_hash"),
    issuedAt: timestamp("issued_at", { withTimezone: true })
      .notNull()
      .default(sql`now()`),
    expiresAt: timestamp("expires_at", { withTimezone: true }).notNull(),
    lastSeenAt: timestamp("last_seen_at", { withTimezone: true }),
    revokedAt: timestamp("revoked_at", { withTimezone: true }),
    revokedReason: text("revoked_reason"),
  },
  (table) => [
    foreignKey({
      name: "identity_sessions_user_internal_uuid_fkey",
      columns: [table.userInternalUuid],
      foreignColumns: [identityUsers.internalUuid],
    }).onDelete("restrict"),
    uniqueIndex("uq_identity_sessions_token").on(table.tokenHash),
    index("ix_identity_sessions_user").on(table.userInternalUuid, sql`${table.issuedAt} DESC`),
    check(
      "identity_sessions_actor_type_check",
      sql`${table.actorType} IN ('customer','driver','admin','support')`,
    ),
    check(
      "identity_sessions_channel_check",
      sql`${table.channel} IN ('telegram','web','mobile')`,
    ),
    check(
      "identity_sessions_token_hash_check",
      sql`${table.tokenHash} ~ '^[0-9a-f]{64}$'`,
    ),
    check(
      "identity_sessions_init_data_hash_check",
      sql`(${table.initDataHash} IS NULL OR ${table.initDataHash} ~ '^[0-9a-f]{64}$')`,
    ),
    check(
      "identity_sessions_check",
      sql`${table.expiresAt} > ${table.issuedAt}`,
    ),
    check(
      "identity_sessions_check1",
      sql`(${table.revokedAt} IS NULL) = (${table.revokedReason} IS NULL)`,
    ),
    uniqueIndex("uq_identity_sessions_init_data")
      .on(table.initDataHash)
      .where(sql`"identity_sessions"."init_data_hash" IS NOT NULL`),
  ],
);
