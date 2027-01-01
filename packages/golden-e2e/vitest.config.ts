/**
 * M4-02 Golden Journeys — staging-targeted E2E tests.
 *
 * These tests drive a deployed staging stack over HTTP. They are NOT
 * in-process harness tests — they require `GOLDEN_STAGING_BASE` to be set
 * and WASLA_SERVICE_URL_TEMPLATE (no default host — D-OWN-DEPLOY).
 *
 * Without `GOLDEN_STAGING_BASE`, tests are skipped with a documented reason.
 *
 * `fileParallelism: false` because staging services share a database and
 * concurrent journeys could interfere.
 */
import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    include: ["src/__tests__/*.golden.test.ts"],
    fileParallelism: false,
    testTimeout: 30_000,
    hookTimeout: 15_000,
  },
});
