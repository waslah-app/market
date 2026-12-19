// pg-probe.mjs — SQL helper for verify-image-migrations.sh, run INSIDE the CI-built image
// (`docker run --entrypoint node -v scripts/container:/wasla-probe:ro …`). (CLM-0779)
//
// It uses the image's own `pg` driver, so the check needs no psql on the runner and
// measures the same driver the services use. Every connection string and password
// arrives through the environment (never argv) and is never printed.
//
//   PGX_URL=…                     node pg-probe.mjs count-tables
//   PGX_URL=… PGX_ROLE_PASSWORD=… node pg-probe.mjs ensure-role <name>
//   PGX_URL=…                     node pg-probe.mjs sql-file <path>
//   PGX_URL=…                     node pg-probe.mjs probe-runtime
//
// `probe-runtime` connects as the runtime role and exits 0 only if every DDL / owner-only
// statement below is refused with SQLSTATE 42501 (insufficient_privilege) and the role still
// holds SELECT/INSERT/UPDATE/DELETE on every migrated table in `public`. Each attempt runs in
// its own transaction that is always rolled back, so a privilege leak cannot persist.
import { readFileSync } from "node:fs";

// The image's own driver. PGX_PG_MODULE overrides the path only for running this file outside
// the image (local measurement); CI never sets it.
const pg = (await import(process.env.PGX_PG_MODULE ?? "/app/node_modules/.pnpm/node_modules/pg/lib/index.js")).default;

const [mode, arg] = process.argv.slice(2);
const url = process.env.PGX_URL;
if (!url) {
  console.error("pg-probe: PGX_URL is required (environment, never argv)");
  process.exit(64);
}

const client = new pg.Client({ connectionString: url });
await client.connect();

async function main() {
  switch (mode) {
    case "count-tables": {
      const r = await client.query(
        "select count(*)::int n from pg_tables where schemaname not in ('pg_catalog','information_schema')",
      );
      console.log(r.rows[0].n);
      return 0;
    }
    case "ensure-role": {
      if (!/^[a-z_][a-z0-9_]*$/.test(arg ?? "")) throw new Error("ensure-role: invalid role name");
      const password = process.env.PGX_ROLE_PASSWORD;
      if (!password) throw new Error("ensure-role: PGX_ROLE_PASSWORD is required");
      // The password travels as a bind parameter into a session setting and is read back
      // inside the server, so it is never part of any statement text that could be logged.
      await client.query("select set_config('wasla.probe_secret', $1, false)", [password]);
      await client.query(`DO $probe$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '${arg}') THEN
    EXECUTE format('ALTER ROLE %I LOGIN PASSWORD %L', '${arg}', current_setting('wasla.probe_secret'));
  ELSE
    EXECUTE format('CREATE ROLE %I LOGIN PASSWORD %L', '${arg}', current_setting('wasla.probe_secret'));
  END IF;
END
$probe$`);
      await client.query("select set_config('wasla.probe_secret', '', false)");
      console.log(`role ${arg} ready`);
      return 0;
    }
    case "sql-file": {
      await client.query(readFileSync(arg, "utf8"));
      console.log(`applied ${arg.split("/").pop()}`);
      return 0;
    }
    case "probe-runtime":
      return probeRuntime();
    default:
      throw new Error(`pg-probe: unknown mode ${mode}`);
  }
}

async function probeRuntime() {
  const failures = [];
  const role = (
    await client.query(
      `select current_user as name, rolsuper, rolbypassrls, rolcreaterole, rolcreatedb, rolreplication
         from pg_roles where rolname = current_user`,
    )
  ).rows[0];
  for (const attr of ["rolsuper", "rolbypassrls", "rolcreaterole", "rolcreatedb", "rolreplication"]) {
    if (role[attr]) failures.push(`runtime role has ${attr}`);
  }

  const tables = (
    await client.query(
      `select quote_ident(schemaname) || '.' || quote_ident(tablename) as t, tableowner
         from pg_tables where schemaname = 'public' order by 1`,
    )
  ).rows;
  if (tables.length === 0) failures.push("no migrated table in public — nothing was measured");

  for (const { t, tableowner } of tables) {
    if (tableowner === role.name) failures.push(`${t} is owned by the runtime role`);
    const p = (
      await client.query(
        `select has_table_privilege(current_user, $1, 'SELECT') s, has_table_privilege(current_user, $1, 'INSERT') i,
                has_table_privilege(current_user, $1, 'UPDATE') u, has_table_privilege(current_user, $1, 'DELETE') d,
                has_table_privilege(current_user, $1, 'TRUNCATE') tr, has_table_privilege(current_user, $1, 'TRIGGER') tg,
                has_table_privilege(current_user, $1, 'REFERENCES') rf`,
        [t],
      )
    ).rows[0];
    if (!(p.s && p.i && p.u && p.d)) failures.push(`${t}: runtime role lacks DML (s=${p.s} i=${p.i} u=${p.u} d=${p.d})`);
    if (p.tr || p.tg || p.rf) failures.push(`${t}: runtime role holds TRUNCATE/TRIGGER/REFERENCES (${p.tr}/${p.tg}/${p.rf})`);
  }

  const target = tables[0]?.t ?? "public.wasla_missing";
  const column =
    (
      await client.query(
        `select quote_ident(attname) c from pg_attribute where attrelid = to_regclass($1) and attnum > 0 and not attisdropped order by attnum limit 1`,
        [target],
      )
    ).rows[0]?.c ?? "x";

  // Positive control: plain DML works for the runtime role (rolled back).
  try {
    await client.query("BEGIN");
    await client.query(`SELECT count(*) FROM ${target}`);
    await client.query(`DELETE FROM ${target} WHERE false`);
    console.log(`✓ DML allowed on ${target} (SELECT, DELETE … WHERE false; rolled back)`);
  } catch (error) {
    failures.push(`DML on ${target} failed: ${error.code} ${error.message}`);
  } finally {
    await client.query("ROLLBACK");
  }

  const mustBeDenied = [
    ["CREATE TABLE", "CREATE TABLE public.wasla_probe_ddl (x int)"],
    ["CREATE TABLE IF NOT EXISTS (existing)", `CREATE TABLE IF NOT EXISTS ${target} (x int)`],
    ["CREATE INDEX", `CREATE INDEX wasla_probe_idx ON ${target} (${column})`],
    ["ALTER TABLE ADD COLUMN", `ALTER TABLE ${target} ADD COLUMN wasla_probe int`],
    ["DROP TABLE", `DROP TABLE ${target}`],
    ["TRUNCATE", `TRUNCATE ${target}`],
    ["ALTER TABLE DISABLE TRIGGER ALL", `ALTER TABLE ${target} DISABLE TRIGGER ALL`],
    ["ALTER TABLE DISABLE ROW LEVEL SECURITY", `ALTER TABLE ${target} DISABLE ROW LEVEL SECURITY`],
    ["CREATE SCHEMA", "CREATE SCHEMA wasla_probe"],
    ["CREATE FUNCTION", "CREATE FUNCTION public.wasla_probe() RETURNS int LANGUAGE sql AS 'select 1'"],
    ["CREATE TEMP TABLE", "CREATE TEMP TABLE wasla_probe_tmp (x int)"],
    ["SET session_replication_role", "SET LOCAL session_replication_role = replica"],
    ["CREATE ROLE", "CREATE ROLE wasla_probe_role"],
  ];
  for (const [name, sql] of mustBeDenied) {
    await client.query("BEGIN");
    try {
      await client.query(sql);
      failures.push(`${name}: ALLOWED for the runtime role`);
    } catch (error) {
      if (error.code === "42501") console.log(`✓ ${name}: denied (42501)`);
      else failures.push(`${name}: failed with ${error.code} (${error.message}), expected 42501`);
    } finally {
      await client.query("ROLLBACK");
    }
  }

  if (failures.length) {
    for (const f of failures) console.log(`✗ ${f}`);
    return 1;
  }
  console.log(`✓ runtime role ${role.name}: DML on ${tables.length} table(s); ${mustBeDenied.length} DDL/owner statements denied`);
  return 0;
}

let code = 1;
try {
  code = await main();
} catch (error) {
  console.error(`pg-probe ${mode}: ${error.code ?? ""} ${error.message}`);
  code = 1;
} finally {
  await client.end().catch(() => {});
}
process.exit(code);
