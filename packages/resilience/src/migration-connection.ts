/**
 * Migrator connection, separate from the runtime connection (CLM-0779, review of #75).
 *
 * Architecture rule: the migrator/owner role runs DDL; the runtime role is
 * least privilege (DML only — no CREATE, no TRUNCATE, no trigger disabling, no
 * RLS bypass). Before this module every `migrate-cli.ts` read `DATABASE_URL`,
 * the same variable the running service reads, so nothing kept the two roles
 * apart: a deployment that gave the service the migrator's credentials (or ran
 * migrations with the service's) was indistinguishable from a correct one.
 *
 * The rule here:
 * - `MIGRATION_DATABASE_URL` is the migrator's connection. When it is set it is
 *   always used.
 * - Under `NODE_ENV=production` (the value the image sets in its runtime layer)
 *   it is REQUIRED: `DATABASE_URL` is never used for DDL there, and a migrator
 *   URL that names the same database user as `DATABASE_URL` is refused (same
 *   role = no separation).
 * - Outside production (local development, CI jobs that migrate a throwaway
 *   database as its owner) `DATABASE_URL` stays the fallback, so existing
 *   developer workflows keep working.
 *
 * The role design itself (who owns the schema, what the runtime role is
 * granted) is `infra/db/roles/least-privilege.sql`; CI proves it on real
 * PostgreSQL in `scripts/container/verify-image-migrations.sh`.
 *
 * Only `MIGRATION_DATABASE_URL`, `DATABASE_URL` and `NODE_ENV` are read, from the
 * environment object the caller passes in. Connection strings never appear in
 * error messages.
 */

export const MIGRATION_DATABASE_URL_REQUIRED = "MIGRATION_DATABASE_URL_REQUIRED" as const;
export const MIGRATION_ROLE_NOT_SEPARATE = "MIGRATION_ROLE_NOT_SEPARATE" as const;

export type MigrationConnectionErrorCode =
  | typeof MIGRATION_DATABASE_URL_REQUIRED
  | typeof MIGRATION_ROLE_NOT_SEPARATE;

export class MigrationConnectionError extends Error {
  readonly code: MigrationConnectionErrorCode;
  readonly service: string;

  constructor(code: MigrationConnectionErrorCode, service: string, message: string) {
    super(`${code}: ${message}`);
    this.name = "MigrationConnectionError";
    this.code = code;
    this.service = service;
  }
}

export interface MigrationConnectionRequest {
  /** Service name used in error messages, e.g. `orders`. */
  readonly service: string;
  /** The process environment. Only the three variables above are read. */
  readonly env: Readonly<Record<string, string | undefined>>;
}

function present(value: string | undefined): string | undefined {
  const trimmed = value?.trim();
  return trimmed ? trimmed : undefined;
}

/** Decoded user name of a postgres URL, or `undefined` if it does not parse. */
function databaseUser(url: string): string | undefined {
  try {
    const parsed = new URL(url);
    return parsed.username ? decodeURIComponent(parsed.username) : undefined;
  } catch {
    return undefined;
  }
}

/**
 * Return the connection string the migration must use, or throw
 * `MigrationConnectionError` (see the module comment for the rule).
 */
export function migrationConnectionString(request: MigrationConnectionRequest): string {
  const { service, env } = request;
  const production = env.NODE_ENV?.trim() === "production";
  const migration = present(env.MIGRATION_DATABASE_URL);
  const runtime = present(env.DATABASE_URL);

  if (migration) {
    if (production && runtime) {
      const migrator = databaseUser(migration);
      const runtimeUser = databaseUser(runtime);
      if (migration === runtime || (migrator !== undefined && migrator === runtimeUser)) {
        throw new MigrationConnectionError(
          MIGRATION_ROLE_NOT_SEPARATE,
          service,
          `${service} migration refuses to run: MIGRATION_DATABASE_URL and DATABASE_URL name the ` +
            "same database user under NODE_ENV=production — the migrator (DDL) role must be " +
            "separate from the least-privilege runtime role.",
        );
      }
    }
    return migration;
  }

  if (production) {
    throw new MigrationConnectionError(
      MIGRATION_DATABASE_URL_REQUIRED,
      service,
      `${service} migration refuses to run: MIGRATION_DATABASE_URL is required under ` +
        "NODE_ENV=production (DATABASE_URL is the runtime role's connection and is never used for DDL).",
    );
  }

  if (runtime) return runtime;

  throw new MigrationConnectionError(
    MIGRATION_DATABASE_URL_REQUIRED,
    service,
    `${service} migration needs MIGRATION_DATABASE_URL (or, outside production, DATABASE_URL).`,
  );
}
