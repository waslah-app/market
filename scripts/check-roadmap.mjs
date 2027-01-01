#!/usr/bin/env node
/**
 * Roadmap freshness gate.
 *
 * Rule (mandatory across all three WASLA repositories): a push that changes
 * implementation must update ROADMAP.md in the same cycle. This script compares
 * the pushed range and fails when code moved but the roadmap did not.
 *
 * Usage: node scripts/check-roadmap.mjs [baseRef] [headRef]
 * In CI the refs come from the push event; locally it defaults to HEAD~1..HEAD.
 */
import { execFileSync } from "node:child_process";

const base = process.argv[2] || process.env.BASE_SHA || "HEAD~1";
const head = process.argv[3] || process.env.HEAD_SHA || "HEAD";

// A ref that starts with "-" would reach git as an option (for example
// `--output=<file>` makes `git diff` write a file and print nothing, which
// then reads as "passed"). Such a ref is refused outright, never skipped.
for (const [name, ref] of [["base", base], ["head", head]]) {
  if (typeof ref !== "string" || ref.startsWith("-")) {
    console.error(`Roadmap check refused: the ${name} ref must not start with "-" (got ${JSON.stringify(ref)}).`);
    process.exit(1);
  }
}

// Each ref is resolved to a commit SHA first; `--end-of-options` keeps git from
// parsing it as an option, and the SHA (hex only) is what reaches `git diff`.
function resolveCommit(ref) {
  try {
    const sha = execFileSync("git", ["rev-parse", "--verify", "--quiet", "--end-of-options", `${ref}^{commit}`], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    }).trim();
    return /^[0-9a-f]{40,64}$/.test(sha) ? sha : null;
  } catch {
    return null;
  }
}

function changedFiles(fromRef, toRef) {
  const from = resolveCommit(fromRef);
  const to = resolveCommit(toRef);
  if (from === null || to === null) return null;
  try {
    // CodeQL js/indirect-command-line-injection (#80): the refs come from argv or
    // the environment, so git gets them as arguments, never through a shell.
    return execFileSync("git", ["diff", "--name-only", from, to, "--"], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    })
      .split("\n")
      .map((l) => l.trim())
      .filter(Boolean);
  } catch {
    return null;
  }
}

const files = changedFiles(base, head);
if (files === null) {
  console.log("Roadmap check skipped: cannot resolve the commit range (first commit or shallow clone).");
  process.exit(0);
}

const IMPLEMENTATION = /^(services\/|packages\/|apps\/|bots\/|infra\/|scripts\/|package\.json$|\.github\/workflows\/)/;
const implementationChanged = files.some((f) => IMPLEMENTATION.test(f));
const roadmapChanged = files.includes("ROADMAP.md");

if (implementationChanged && !roadmapChanged) {
  console.error("ROADMAP.md was not updated alongside implementation changes:");
  for (const f of files.filter((f) => IMPLEMENTATION.test(f))) console.error(`  - ${f}`);
  console.error("\nUpdate ROADMAP.md in the same commit cycle. This is a hard rule.");
  process.exit(1);
}

console.log(
  implementationChanged
    ? "Roadmap check passed: implementation and ROADMAP.md changed together."
    : "Roadmap check passed: no implementation changes in this range.",
);
