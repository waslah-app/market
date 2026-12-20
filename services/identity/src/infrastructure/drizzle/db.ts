/**
 * Postgres connection setup for the Identity service.
 *
 * Uses node-postgres (`pg`) + drizzle-orm/node-postgres. The canonical DDL
 * (schema.sql) creates the tables and the wasla_public_id sequence; this module
 * wires the connection and checks (read-only) that the sequence is usable.
 */

import pg, { type Pool } from "pg";
import { guardPgPool, withPgPoolDefaults } from "@wasla/resilience";
import { drizzle, type NodePgDatabase } from "drizzle-orm/node-postgres";
import { sql } from "drizzle-orm";

import * as schema from "./schema.js";

export type Db = NodePgDatabase<typeof schema>;

export interface DbConfig {
  /** Postgres connection string (e.g. postgres://user:pass@host:5432/db). */
  connectionString: string;
  /** Max pool clients — default bounded by `WASLA_PG_POOL_MAX` (RISK-0067), see `withPgPoolDefaults`. */
  max?: number;
}

/** Create the drizzle DB + underlying pg pool. */
export function createDb(config: DbConfig): { pool: Pool; db: Db } {
  // RISK-0058 · ADR-059: bounded connect/query time, error listeners and a circuit breaker.
  const pool = guardPgPool(
    new pg.Pool(
      withPgPoolDefaults({
        connectionString: config.connectionString,
        max: config.max,
      }),
    ),
    { name: "identity" },
  );
  const db = drizzle(pool, { schema });
  return { pool, db };
}

/** Raised at boot when `wasla_public_id_seq` is missing or not usable by the connecting role. */
export class PublicIdSequenceUnavailableError extends Error {
  override readonly name = "PublicIdSequenceUnavailableError";
}

/**
 * Read-only boot check for the `wasla_public_id_seq` sequence (fail closed).
 *
 * The sequence is created by the MIGRATION (`contracts/schema.sql` and
 * `drizzle/0004_public_id_sequence.sql`, applied by `db:migrate` as the migrator role).
 * It used to be created here at runtime with `CREATE SEQUENCE IF NOT EXISTS`, which needs
 * CREATE on the schema. The least-privilege runtime role does not and must not hold that
 * privilege, so runtime only checks:
 *   · the sequence exists (resolved through the session `search_path`, like `nextval`);
 *   · the connecting role can use it (`USAGE`, which `nextval` needs).
 * Either failing throws {@link PublicIdSequenceUnavailableError} and the service does not
 * boot. A service without its sequence would answer every new user with a 500.
 */
export async function assertPublicIdSequence(db: Db): Promise<void> {
  const result = await db.execute(sql`
    SELECT to_regclass('wasla_public_id_seq') IS NOT NULL AS present,
           CASE WHEN to_regclass('wasla_public_id_seq') IS NULL THEN false
                ELSE has_sequence_privilege(to_regclass('wasla_public_id_seq'), 'USAGE')
           END AS usable`);
  const row = (result.rows ?? [])[0] as { present?: boolean; usable?: boolean } | undefined;
  if (!row?.present) {
    throw new PublicIdSequenceUnavailableError(
      "identity: sequence wasla_public_id_seq does not exist. It is created by the migration, " +
        "not at runtime: run `pnpm --filter @wasla/identity-service db:migrate` as the migrator role.",
    );
  }
  if (!row.usable) {
    throw new PublicIdSequenceUnavailableError(
      "identity: the connecting role lacks USAGE on sequence wasla_public_id_seq; " +
        "grant it to the runtime role (GRANT USAGE, SELECT ON SEQUENCE wasla_public_id_seq).",
    );
  }
}
