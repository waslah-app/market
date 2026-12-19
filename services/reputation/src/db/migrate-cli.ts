/**
 * حدُّ التشغيلِ للترحيلِ — **الملفُّ الوحيدُ في هذه الحزمةِ الذي يقرأُ البيئةَ**.
 *
 * التشغيل: `DATABASE_URL=… pnpm --filter @wasla/reputation-service db:migrate`
 */

import { Pool } from "pg";
import { migrationConnectionString, pgSslFromEnv } from "@wasla/resilience";

import { applyReputationSchema } from "./migrate.js";

export async function main(): Promise<void> {
  // MIGRATION_DATABASE_URL (migrator role); DATABASE_URL only outside production.
  const connectionString = migrationConnectionString({ service: "reputation", env: process.env });

  const pool = new Pool({ connectionString, max: 1, ...pgSslFromEnv() });
  try {
    await applyReputationSchema(pool);
    process.stdout.write("reputation schema applied · contracts/schema.sql executed verbatim\n");
  } finally {
    await pool.end();
  }
}

await main();
