import { describe, expect, it } from "vitest";

import {
  MIGRATION_DATABASE_URL_REQUIRED,
  MIGRATION_ROLE_NOT_SEPARATE,
  MigrationConnectionError,
  migrationConnectionString,
} from "../index.js";

// Synthetic placeholders only: no real host, user or password.
const MIGRATOR = "postgres://wasla_migrator:placeholder-a@db.invalid:5432/app";
const RUNTIME = "postgres://wasla_runtime:placeholder-b@db.invalid:5432/app";

function codeOf(run: () => unknown): string | undefined {
  try {
    run();
  } catch (error) {
    expect(error).toBeInstanceOf(MigrationConnectionError);
    const message = (error as Error).message;
    // A connection string (and so a password) never appears in the error.
    expect(message).not.toContain("placeholder-");
    expect(message).not.toContain("db.invalid");
    return (error as MigrationConnectionError).code;
  }
  return undefined;
}

describe("migrationConnectionString", () => {
  it("uses MIGRATION_DATABASE_URL when set, in production and outside it", () => {
    for (const NODE_ENV of ["production", "development", undefined]) {
      expect(
        migrationConnectionString({
          service: "orders",
          env: { NODE_ENV, MIGRATION_DATABASE_URL: MIGRATOR, DATABASE_URL: RUNTIME },
        }),
      ).toBe(MIGRATOR);
    }
  });

  it("production: refuses DATABASE_URL alone (the runtime role never runs DDL)", () => {
    expect(
      codeOf(() =>
        migrationConnectionString({
          service: "orders",
          env: { NODE_ENV: "production", DATABASE_URL: RUNTIME },
        }),
      ),
    ).toBe(MIGRATION_DATABASE_URL_REQUIRED);
  });

  it("production: refuses a migrator URL equal to the runtime URL", () => {
    expect(
      codeOf(() =>
        migrationConnectionString({
          service: "orders",
          env: { NODE_ENV: "production", DATABASE_URL: RUNTIME, MIGRATION_DATABASE_URL: RUNTIME },
        }),
      ),
    ).toBe(MIGRATION_ROLE_NOT_SEPARATE);
  });

  it("production: refuses a migrator URL that names the runtime user on another host", () => {
    expect(
      codeOf(() =>
        migrationConnectionString({
          service: "orders",
          env: {
            NODE_ENV: "production",
            DATABASE_URL: RUNTIME,
            MIGRATION_DATABASE_URL: "postgres://wasla_runtime:placeholder-c@other.invalid/app",
          },
        }),
      ),
    ).toBe(MIGRATION_ROLE_NOT_SEPARATE);
  });

  it("production: an empty or whitespace MIGRATION_DATABASE_URL counts as absent", () => {
    expect(
      codeOf(() =>
        migrationConnectionString({
          service: "orders",
          env: { NODE_ENV: "production", MIGRATION_DATABASE_URL: "  ", DATABASE_URL: RUNTIME },
        }),
      ),
    ).toBe(MIGRATION_DATABASE_URL_REQUIRED);
  });

  it("outside production: DATABASE_URL stays the fallback (local development, throwaway CI databases)", () => {
    expect(
      migrationConnectionString({ service: "orders", env: { NODE_ENV: "test", DATABASE_URL: RUNTIME } }),
    ).toBe(RUNTIME);
  });

  it("no URL at all fails with a message naming both variables", () => {
    let message = "";
    try {
      migrationConnectionString({ service: "orders", env: {} });
    } catch (error) {
      message = (error as Error).message;
    }
    expect(message).toContain("MIGRATION_DATABASE_URL");
    expect(message).toContain("DATABASE_URL");
    expect(message).toContain(MIGRATION_DATABASE_URL_REQUIRED);
  });
});
