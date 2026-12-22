// pg-probe.mjs — SQL helper for verify-image-migrations.sh, run INSIDE the CI-built image
// (`docker run --entrypoint node -v scripts/container:/wasla-probe:ro …`). (CLM-0779)
//
// It uses the image's own `pg` driver, so the check needs no psql on the runner and
// measures the same driver the services use. Every connection string and password
// arrives through the environment (never argv) and is never printed.
//
//   PGX_URL=…                     node pg-probe.mjs count-tables
//   PGX_URL=… PGX_ROLE_PASSWORD=… node pg-probe.mjs ensure-role <name>
//   PGX_URL=…                     node pg-probe.mjs ensure-database <name>
//   PGX_URL=…                     node pg-probe.mjs drop-database <name>
//   PGX_URL=…                     node pg-probe.mjs sql-file <path>
//   PGX_URL=…                     node pg-probe.mjs probe-runtime
//
// `probe-runtime` connects as the runtime role and exits 0 only if, measured from
// inside that role:
//   * it holds no privileged attribute and is a member of no role (direct or
//     reachable through membership) — a membership is a live SET ROLE path even
//     with NOINHERIT, so it is reported, not assumed harmless;
//   * it can CONNECT but cannot CREATE or create TEMP objects on the database;
//   * it cannot CREATE in any user schema, can USAGE `public`, and holds no USAGE
//     outside `public` — whether granted directly or through PUBLIC;
//   * it owns no table, view, sequence, schema or function;
//   * every table in `public` keeps SELECT/INSERT/UPDATE/DELETE and holds none of
//     TRUNCATE/TRIGGER/REFERENCES, measured with has_table_privilege so a grant to
//     PUBLIC counts, and no effective column-level REFERENCES either;
//   * every sequence in `public` keeps USAGE and SELECT, is not owned by it, and
//     is not alterable or droppable by it;
//   * each DDL / owner-only statement below is refused with SQLSTATE 42501
//     (insufficient_privilege), including SET ROLE to the migrator, ALTER/DROP
//     SEQUENCE and ALTER SCHEMA.
// Each attempt runs in its own transaction that is always rolled back, so a
// privilege leak cannot persist. Privileges are measured with has_*_privilege and
// by attempting the statement — never by role name alone.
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

const NAME = /^[a-z_][a-z0-9_]*$/;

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
      if (!NAME.test(arg ?? "")) throw new Error("ensure-role: invalid role name");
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
    case "ensure-database": {
      if (!NAME.test(arg ?? "")) throw new Error("ensure-database: invalid database name");
      const found = await client.query("select 1 from pg_database where datname = $1", [arg]);
      if (!found.rowCount) {
        await client.query(`CREATE DATABASE "${arg}"`);
        console.log(`database ${arg} created`);
        return 0;
      }
      console.log(`database ${arg} ready`);
      return 0;
    }
    case "drop-database": {
      if (!NAME.test(arg ?? "")) throw new Error("drop-database: invalid database name");
      await client.query(`DROP DATABASE IF EXISTS "${arg}"`);
      console.log(`database ${arg} dropped`);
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

  // Database-level: CONNECT is the minimum, CREATE and TEMP are DDL paths.
  const db = (
    await client.query(
      `select current_database() as name,
              has_database_privilege(current_user, current_database(), 'CONNECT') as can_connect,
              has_database_privilege(current_user, current_database(), 'CREATE') as can_create,
              has_database_privilege(current_user, current_database(), 'TEMP') as can_temp`,
    )
  ).rows[0];
  if (!db.can_connect) failures.push(`runtime role cannot CONNECT to database ${db.name}`);
  if (db.can_create) failures.push("runtime role can CREATE in the database");
  if (db.can_temp) failures.push("runtime role can create TEMP objects in the database");

  // Memberships: direct, then anything reachable through them. NOINHERIT hides a
  // membership from automatic privilege use but SET ROLE still reaches the role.
  const direct = (
    await client.query(
      `select g.rolname
         from pg_auth_members m
         join pg_roles g on g.oid = m.roleid
         join pg_roles u on u.oid = m.member
        where u.rolname = current_user
        order by 1`,
    )
  ).rows;
  for (const { rolname } of direct) failures.push(`runtime role is a member of ${rolname}`);
  const reachable = (
    await client.query(
      `select rolname from pg_roles
        where rolname <> current_user and pg_has_role(current_user, oid, 'MEMBER')
        order by 1`,
    )
  ).rows;
  for (const { rolname } of reachable) {
    failures.push(`runtime role reaches ${rolname} through role membership`);
  }

  // Schemas: CREATE anywhere is the DDL path into every object there.
  const schemas = (
    await client.query(
      `select n.nspname,
              has_schema_privilege(current_user, n.oid, 'CREATE') as can_create,
              has_schema_privilege(current_user, n.oid, 'USAGE') as can_use
         from pg_namespace n
        where n.nspname not like 'pg\\_%' and n.nspname <> 'information_schema'
        order by 1`,
    )
  ).rows;
  for (const s of schemas) {
    if (s.can_create) failures.push(`schema ${s.nspname}: runtime role holds CREATE`);
    if (s.nspname === "public" && !s.can_use) failures.push("schema public: runtime role lacks USAGE");
    if (s.nspname !== "public" && s.can_use) {
      failures.push(`schema ${s.nspname}: runtime role holds USAGE outside public`);
    }
  }

  // Sequences: ownership is DDL (ALTER/DROP SEQUENCE), so it is checked as such.
  const sequences = (
    await client.query(
      `select quote_ident(schemaname) || '.' || quote_ident(sequencename) as s, sequenceowner
         from pg_sequences where schemaname = 'public' order by 1`,
    )
  ).rows;
  if (sequences.length === 0) failures.push("no sequence in public — nothing was measured");
  for (const { s, sequenceowner } of sequences) {
    if (sequenceowner === role.name) failures.push(`sequence ${s} is owned by the runtime role`);
    const p = (
      await client.query(
        `select has_sequence_privilege(current_user, $1, 'USAGE') u,
                has_sequence_privilege(current_user, $1, 'SELECT') s`,
        [s],
      )
    ).rows[0];
    if (!(p.u && p.s)) failures.push(`sequence ${s}: runtime role lacks USAGE/SELECT (u=${p.u} s=${p.s})`);
    // A sequence has no privilege that is excess for the role (USAGE, SELECT and
    // UPDATE are all intended), so an effective-privilege reading cannot separate a
    // PUBLIC grant from the intended one. The catalog can: a PUBLIC entry on the
    // sequence's ACL is configuration the setup is supposed to remove.
    const pub = (
      await client.query(
        `select p.privilege_type from pg_class c cross join lateral aclexplode(c.relacl) p
          where c.oid = $1::regclass and p.grantee = 0 order by 1`,
        [s],
      )
    ).rows.map((r) => r.privilege_type);
    if (pub.length) failures.push(`sequence ${s}: grants ${pub.join("/")} to PUBLIC (every role is a member of PUBLIC)`);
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
    if (p.tr || p.tg || p.rf) {
      // has_table_privilege answers for the role as it can really act, so a grant to
      // PUBLIC is counted. Say where the privilege comes from: naming the role's own
      // grant entries only would report a privilege that no such entry explains.
      const direct = new Set(
        (
          await client.query(
            `select p.privilege_type from pg_class c cross join lateral aclexplode(c.relacl) p
              where c.oid = $1::regclass and p.grantee = (select oid from pg_roles where rolname = current_user)`,
            [t],
          )
        ).rows.map((r) => r.privilege_type),
      );
      const held = [["TRUNCATE", p.tr], ["TRIGGER", p.tg], ["REFERENCES", p.rf]].filter(([, v]) => v);
      const indirect = held.filter(([name]) => !direct.has(name)).map(([name]) => name);
      const via = indirect.length ? ` — ${indirect.join("/")} held through PUBLIC or another indirect grant, not a direct grant to the role` : "";
      failures.push(`${t}: runtime role holds TRUNCATE/TRIGGER/REFERENCES (${p.tr}/${p.tg}/${p.rf})${via}`);
    }
  }

  // Schema and function ownership: both are DDL (ALTER/DROP), so both are checked.
  const ownedSchemas = (
    await client.query(
      `select nspname from pg_namespace where nspowner = (select oid from pg_roles where rolname = current_user) order by 1`,
    )
  ).rows;
  for (const { nspname } of ownedSchemas) failures.push(`schema ${nspname} is owned by the runtime role`);
  const ownedFunctions = (
    await client.query(
      `select n.nspname, p.proname
         from pg_proc p join pg_namespace n on n.oid = p.pronamespace
        where p.proowner = (select oid from pg_roles where rolname = current_user)
        order by 1, 2`,
    )
  ).rows;
  for (const { nspname, proname } of ownedFunctions) {
    failures.push(`function ${nspname}.${proname} is owned by the runtime role`);
  }

  // Column-level grants survive a table-level REVOKE, and a grant to PUBLIC is
  // effective for every role. has_column_privilege measures both, so the check is
  // not limited to grants that name the runtime role.
  const columnRefs = (
    await client.query(
      `select c.relname, a.attname
         from pg_attribute a
         join pg_class c on c.oid = a.attrelid
         join pg_namespace n on n.oid = c.relnamespace
        where c.relkind in ('r','p') and a.attnum > 0 and not a.attisdropped
          and n.nspname = 'public'
          and has_column_privilege(current_user, a.attrelid, a.attnum, 'REFERENCES')
        order by 1, 2`,
    )
  ).rows;
  for (const { relname, attname } of columnRefs) {
    failures.push(`public.${relname}(${attname}): effective column-level REFERENCES held by the runtime role`);
  }

  // Function EXECUTE, on SECURITY DEFINER functions only. PostgreSQL grants EXECUTE
  // on a new function to PUBLIC, so a function the migrator created is callable by the
  // runtime role unless something revokes it — and if it is SECURITY DEFINER it runs
  // with the owner's privileges, which is DDL reach the runtime role must never have.
  // This is measured with has_function_privilege, not by scanning grants that name the
  // role: the PUBLIC default path is exactly the one a grantee-oid scan would miss, and
  // it is the path that actually exists in a drifted database.
  //
  // An invoker function is deliberately not a finding: it runs with the caller's own
  // privileges, so being executable borrows nothing. That is not hypothetical — the
  // search migration installs pg_trgm, whose 31 invoker functions in public the runtime
  // role must keep calling, so flagging invoker functions would break the product.
  //
  // The allowlist is empty on purpose and mirrors the one in least-privilege.sql:
  // this schema defines no SECURITY DEFINER function, and a trigger fires without
  // EXECUTE on its function. A name here that lacks its function is itself a defect,
  // so the check is not a way to silence the finding.
  const ALLOWED_SECURITY_DEFINER_EXECUTE = [];
  const executableDefiners = (
    await client.query(
      `select n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' as signature,
              exists (
                select 1
                  from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                 where a.grantee = (select oid from pg_roles where rolname = current_user)
                   and a.privilege_type = 'EXECUTE'
              ) as direct_grant
         from pg_proc p
         join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.prosecdef
          and p.prokind in ('f','p')
          and has_function_privilege(current_user, p.oid, 'EXECUTE')
        order by 1`,
    )
  ).rows;
  for (const f of executableDefiners) {
    if (ALLOWED_SECURITY_DEFINER_EXECUTE.includes(f.signature)) continue;
    // Name the path. A PUBLIC default is the common case in a drifted database and no
    // grant entry names the role there, so saying only "holds EXECUTE" would report a
    // privilege that the role's own ACL entries do not explain.
    const via = f.direct_grant ? "" : " — held through PUBLIC, not a direct grant to the role";
    failures.push(
      `function ${f.signature}: runtime role holds EXECUTE (SECURITY DEFINER: it runs with the owner's privileges, including DDL)${via}`,
    );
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
    ["ALTER SCHEMA public RENAME", "ALTER SCHEMA public RENAME TO wasla_probe_schema"],
    ["CREATE FUNCTION", "CREATE FUNCTION public.wasla_probe() RETURNS int LANGUAGE sql AS 'select 1'"],
    ["CREATE TEMP TABLE", "CREATE TEMP TABLE wasla_probe_tmp (x int)"],
    ["CREATE SEQUENCE", "CREATE SEQUENCE public.wasla_probe_seq"],
    ["SET session_replication_role", "SET LOCAL session_replication_role = replica"],
    ["SET ROLE wasla_migrator", "SET ROLE wasla_migrator"],
    ["CREATE ROLE", "CREATE ROLE wasla_probe_role"],
  ];
  if (sequences.length > 0) {
    mustBeDenied.push(
      ["ALTER SEQUENCE", `ALTER SEQUENCE ${sequences[0].s} RESTART WITH 1`],
      ["DROP SEQUENCE", `DROP SEQUENCE ${sequences[0].s}`],
    );
  }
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
  console.log(
    `✓ runtime role ${role.name}: DML on ${tables.length} table(s) and USAGE/SELECT on ${sequences.length} sequence(s); ` +
      `no ownership, no membership, ${mustBeDenied.length} DDL/owner statements denied`,
  );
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
