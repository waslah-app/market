#!/usr/bin/env python3
# runtime_artifacts.py — the compiled-runtime contract behind gate 11 of check 19. (M2-02)
#
# ── The defect this guards (measured on main 0f332c4c) ──────────────────────
#   · Every runnable `start` was `node --import tsx src/…ts`, and `tsx` is a
#     devDependency. So the image shipped the whole dev graph (`pnpm install`
#     without `--prod`) and 26 esbuild CVE exceptions (RISK-0047/0050) existed
#     only because a TypeScript loader was a runtime requirement.
#   · Compiling alone did not work: workspace `exports` point at `src/*.ts`, so a
#     compiled entry fails with ERR_MODULE_NOT_FOUND on its first workspace import.
#
# ── The contract (one rule per drift this module refuses) ───────────────────
#   1) Every workspace export target `./<rootDir>/X.ts` carries a
#      `wasla-runtime` condition → `./<outDir>/X.js`, placed before
#      `import`/`default`. Tooling (tsc, vitest, tsx) ignores the unknown
#      condition and keeps reading source; only the image passes
#      `--conditions=wasla-runtime`.
#   2) Every package with such an export has a `build` script, otherwise the
#      condition points at a file nothing produces.
#   3) Every runnable `start` has a `start:runtime` that is exactly its derived
#      compiled form — same ownership gate, same entry, `src/X.ts` → `dist/X.js`,
#      and no `tsx`. Hand-written drift between the two is a failure, not a style.
#   4) Every package with `db:migrate` has `db:migrate:runtime`, exactly
#      migrate_runtime(): the compiled `dist/db/migrate-cli.js`, no `tsx`, under the
#      ownership gate exactly when the package depends on `@wasla/ownership` (as its
#      `start:runtime` does). Measured in the image: an active package that does not
#      depend on it fails with ERR_MODULE_NOT_FOUND if the gate is forced on it. A
#      package the register marks `frozen` MUST depend on it — a frozen component
#      cannot migrate from the image.
#      Measured on main 6546faa4: all 16 `db:migrate` used tsx, which the image no
#      longer ships, so migrations could not run from the published image at all
#      (review on #71).
#
# Limit, stated: this reads manifests and tsconfigs. It does not compile or start
# anything — CI `image-supply-chain` builds the image and starts every entry.
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CONDITION = "wasla-runtime"
WORKSPACE_GLOBS = (
    "packages/*/package.json",
    "packages/contracts/*/package.json",
    "services/*/package.json",
    "bots/*/package.json",
)
GATE = "--import @wasla/ownership/gate "
MIGRATE_ENTRY = "dist/db/migrate-cli.js"


def migrate_runtime(gated: bool) -> str:
    return f"node --conditions={CONDITION} {GATE if gated else ''}{MIGRATE_ENTRY}"
START_RE = re.compile(
    r"node (?P<gate>--import @wasla/ownership/gate )?--import tsx (?P<entry>[\w./-]+)\.ts"
)


def _tsconfig_dirs(pkg_dir: Path) -> tuple[str, str] | None:
    tsconfig = pkg_dir / "tsconfig.json"
    if not tsconfig.is_file():
        return None
    options = json.loads(tsconfig.read_text(encoding="utf-8")).get("compilerOptions", {})
    root_dir = (options.get("rootDir") or "").strip("./")
    out_dir = (options.get("outDir") or "dist").strip("./")
    return root_dir, out_dir


def _build_root(pkg_dir: Path, manifest: dict) -> tuple[str, str] | None:
    dirs = _tsconfig_dirs(pkg_dir)
    if dirs is None:
        return None
    root_dir, out_dir = dirs
    build = (manifest.get("scripts") or {}).get("build", "")
    options = json.loads((pkg_dir / "tsconfig.json").read_text(encoding="utf-8")).get(
        "compilerOptions", {}
    )
    if options.get("noEmit") and "--noEmit false" not in build:
        # Test-only workspaces (`*-e2e`, load-testing …) never emit and are never
        # imported by a runnable entry; they keep reading source by design.
        return None
    override = re.search(r"--rootDir\s+(\S+)", build)
    if override:
        root_dir = override.group(1).strip("./")
    elif not root_dir:
        # tsc infers the common source root; every package here keeps code in src/
        # unless rootDir says otherwise (observability: rootDir "." → dist/src/…).
        options_root = json.loads((pkg_dir / "tsconfig.json").read_text(encoding="utf-8"))
        explicit = (options_root.get("compilerOptions") or {}).get("rootDir")
        root_dir = "" if explicit is not None else "src"
    return root_dir, out_dir


def compiled_target(source: str, root_dir: str, out_dir: str) -> str | None:
    if not (source.startswith("./") and source.endswith(".ts") and not source.endswith(".d.ts")):
        return None
    path = source[2:]
    if root_dir:
        if not path.startswith(root_dir + "/"):
            return None
        path = path[len(root_dir) + 1 :]
    return f"./{out_dir}/{path[:-3]}.js"


def _export_entries(exports: object) -> list[tuple[str, object]]:
    if isinstance(exports, str):
        return [(".", exports)]
    if isinstance(exports, dict):
        if all(key.startswith(".") for key in exports):
            return list(exports.items())
        return [(".", exports)]
    return []


def export_problems(manifest_path: Path) -> list[str]:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    rel = manifest_path.relative_to(ROOT)
    roots = _build_root(manifest_path.parent, manifest)
    if roots is None:
        return []
    root_dir, out_dir = roots
    problems: list[str] = []
    needs_build = False
    for subpath, target in _export_entries(manifest.get("exports")):
        if isinstance(target, str):
            if compiled_target(target, root_dir, out_dir):
                problems.append(f"{rel}: export «{subpath}» → {target} has no `{CONDITION}` condition")
            continue
        if not isinstance(target, dict):
            continue
        source = target.get("import") or target.get("default")
        if not isinstance(source, str):
            continue
        expected = compiled_target(source, root_dir, out_dir)
        if expected is None:
            continue
        needs_build = True
        actual = target.get(CONDITION)
        if actual != expected:
            problems.append(
                f"{rel}: export «{subpath}» `{CONDITION}` = {actual!r}, derived {expected!r}"
            )
            continue
        keys = list(target)
        first_runtime = min(keys.index(k) for k in ("import", "default") if k in keys)
        if keys.index(CONDITION) > first_runtime:
            problems.append(f"{rel}: export «{subpath}» `{CONDITION}` must precede import/default")
    if manifest.get("exports") is None and isinstance(manifest.get("main"), str):
        main = manifest["main"] if manifest["main"].startswith("./") else "./" + manifest["main"]
        if compiled_target(main, root_dir, out_dir):
            problems.append(f"{rel}: `main` → {main} without `exports`/`{CONDITION}`")
    if needs_build and not (manifest.get("scripts") or {}).get("build"):
        problems.append(f"{rel}: exports a `{CONDITION}` target but has no `build` script")
    return problems


def derived_runtime_start(manifest_path: Path, start: str) -> str | None:
    match = START_RE.fullmatch(start.strip())
    if not match:
        return None
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    roots = _build_root(manifest_path.parent, manifest)
    if roots is None:
        return None
    root_dir, out_dir = roots
    target = compiled_target(f"./{match.group('entry')}.ts", root_dir, out_dir)
    if target is None:
        return None
    gate = match.group("gate") or ""
    return f"node --conditions={CONDITION} {gate}{target[2:]}"


def start_problems(manifest_path: Path) -> list[str]:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    scripts = manifest.get("scripts") or {}
    start = scripts.get("start")
    if not start:
        return []
    rel = manifest_path.relative_to(ROOT)
    runtime = scripts.get("start:runtime")
    if runtime is None:
        return [f"{rel}: has `start` but no `start:runtime` — the image would need tsx"]
    if re.search(r"\btsx\b", runtime):
        return [f"{rel}: `start:runtime` still loads tsx — «{runtime}»"]
    expected = derived_runtime_start(manifest_path, start)
    if expected is None:
        return [f"{rel}: `start` «{start}» has no derivable compiled form"]
    if runtime != expected:
        return [f"{rel}: `start:runtime` «{runtime}» ≠ derived «{expected}»"]
    return []


def migrate_problems(manifest_path: Path) -> list[str]:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    scripts = manifest.get("scripts") or {}
    if "db:migrate" not in scripts:
        return []
    rel = manifest_path.relative_to(ROOT)
    runtime = scripts.get("db:migrate:runtime")
    if runtime is None:
        return [f"{rel}: has `db:migrate` but no `db:migrate:runtime` — migrations cannot run from the image"]
    if re.search(r"\btsx\b", runtime):
        return [f"{rel}: `db:migrate:runtime` still loads tsx — «{runtime}»"]
    gated = "@wasla/ownership" in (manifest.get("dependencies") or {})
    if not gated and frozen_packages().get(manifest.get("name")) == "frozen":
        return [f"{rel}: frozen in the ownership register but does not depend on @wasla/ownership — its migrations would run ungated"]
    expected = migrate_runtime(gated)
    if runtime != expected:
        return [f"{rel}: `db:migrate:runtime` «{runtime}» ≠ «{expected}»"]
    if not (manifest_path.parent / "src" / "db" / "migrate-cli.ts").is_file():
        return [f"{rel}: `db:migrate:runtime` points at dist/db/migrate-cli.js but src/db/migrate-cli.ts does not exist"]
    if "build" not in scripts:
        return [f"{rel}: `db:migrate:runtime` needs a `build` script to produce dist/db/migrate-cli.js"]
    return []


def frozen_packages() -> dict[str, str]:
    register = ROOT / "packages" / "ownership" / "component-ownership.json"
    if not register.is_file():
        return {}
    data = json.loads(register.read_text(encoding="utf-8"))
    return {c["package"]: c.get("status", "") for c in data.get("components", []) if c.get("package")}


def manifests(root: Path = ROOT) -> list[Path]:
    found: list[Path] = []
    for pattern in WORKSPACE_GLOBS:
        found.extend(sorted(root.glob(pattern)))
    return found


def all_problems(root: Path = ROOT) -> list[str]:
    problems: list[str] = []
    for manifest_path in manifests(root):
        problems.extend(export_problems(manifest_path))
        problems.extend(start_problems(manifest_path))
        problems.extend(migrate_problems(manifest_path))
    return problems


def main() -> int:
    problems = all_problems()
    for problem in problems:
        print(f"✗ {problem}")
    if not problems:
        print(f"✓ compiled-runtime contract: {len(manifests())} manifests consistent")
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
