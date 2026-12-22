/**
 * CLI entry point for running migrations.
 *
 * Usage: tsx src/db/migrate-cli.ts
 * Reads DATABASE_URL from the environment.
 */

import { applyAuditSchema } from "./migrate.js";
import { default as pg } from "pg";
import { migrationConnectionString, pgSslFromEnv } from "@wasla/resilience";

async function main(): Promise<void> {
  // MIGRATION_DATABASE_URL (migrator role); DATABASE_URL only outside production.
  const connectionString = migrationConnectionString({ service: "audit", env: process.env });
  const pool = new pg.Pool({ connectionString, ...pgSslFromEnv() });
  try {
    console.log("Applying audit schema...");
    await applyAuditSchema(pool);
    console.log("Schema applied successfully.");
  } catch (error) {
    console.error("Migration failed:", error);
    process.exit(1);
  } finally {
    await pool.end();
  }
}

await main();
