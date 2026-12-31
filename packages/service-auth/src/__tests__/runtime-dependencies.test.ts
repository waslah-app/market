/**
 * CLM-0911 · G10: كلُّ حزمةٍ خارجيّةٍ تُستورَدُ في زمنِ التشغيلِ مُعلَنةٌ في `dependencies`.
 *
 * Why: `pg` was a dev + optional peer dependency. The container image installs with
 * `pnpm install --prod`, so `packages/service-auth/node_modules/pg` did not exist and
 * `import("pg")` in `replay-store.ts` failed. Every authenticated call then answered
 * `503 SERVICE_AUTH_REPLAY_STORE_UNAVAILABLE`. Measured in `deploy-compose-smoke`
 * (ERR_MODULE_NOT_FOUND from /app/packages/service-auth/dist/replay-store.js).
 * Type-only imports are erased at build time and are exempt.
 */
import { readFileSync, readdirSync } from "node:fs";
import { builtinModules } from "node:module";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const pkgDir = fileURLToPath(new URL("../..", import.meta.url));
const srcDir = join(pkgDir, "src");
const pkg = JSON.parse(readFileSync(join(pkgDir, "package.json"), "utf8")) as {
  dependencies?: Record<string, string>;
};

function runtimeImports(source: string): string[] {
  const out: string[] = [];
  const stat = /^\s*import\s+(?!type\s)(?:[^"';]*?\s+from\s+)?["']([^"']+)["']/gm;
  const exportFrom = /^\s*export\s+(?!type\s)[^"';]*?\s+from\s+["']([^"']+)["']/gm;
  const dynamic = /import\(\s*["']([^"']+)["']\s*\)/g;
  for (const re of [stat, exportFrom, dynamic]) {
    for (const m of source.matchAll(re)) out.push(m[1]!);
  }
  return out;
}

function packageName(spec: string): string | null {
  if (spec.startsWith(".") || spec.startsWith("/") || spec.startsWith("node:")) return null;
  const name = spec.startsWith("@") ? spec.split("/").slice(0, 2).join("/") : spec.split("/")[0]!;
  return builtinModules.includes(name) ? null : name;
}

describe("service-auth runtime dependencies (G10)", () => {
  const files = readdirSync(srcDir).filter((f) => f.endsWith(".ts") && !f.endsWith(".test.ts"));

  it("scans the real source tree", () => {
    expect(files).toContain("replay-store.ts");
  });

  it("declares every runtime import in dependencies", () => {
    const missing: string[] = [];
    for (const f of files) {
      for (const spec of runtimeImports(readFileSync(join(srcDir, f), "utf8"))) {
        const name = packageName(spec);
        if (name && !(name in (pkg.dependencies ?? {}))) missing.push(`${f}: ${name}`);
      }
    }
    expect(missing).toEqual([]);
  });

  it("pg in particular is a runtime dependency, not only dev/peer", () => {
    expect(pkg.dependencies?.pg).toBeDefined();
  });

  it("type-only imports are not counted", () => {
    expect(runtimeImports('import type { A } from "fastify";\nimport { b } from "pg";\nawait import("x");')).toEqual([
      "pg",
      "x",
    ]);
  });
});
