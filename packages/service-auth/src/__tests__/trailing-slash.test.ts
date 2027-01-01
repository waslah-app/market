import { describe, expect, it } from "vitest";

import { stripTrailingSlashes } from "../index.js";

// CLM-0922 · CodeQL js/polynomial-redos: the trailing-slash regex on `baseUrl` was quadratic
// on slashes followed by a character (80k ≈ 5 s). These tests pin the same semantics and a
// near-constant time for the linear helper every HTTP client now uses.
describe("stripTrailingSlashes (CLM-0922)", () => {
  it("keeps the old regex semantics", () => {
    const cases = [
      "http://svc:8080/",
      "http://svc:8080///",
      "http://svc:8080",
      "http://svc:8080/a//b/",
      "////",
      "",
      "x",
      "/a/" + "/".repeat(1000),
    ];
    for (const value of cases) {
      expect(stripTrailingSlashes(value)).toBe(value.replace(/\/+$/, ""));
    }
  });

  it("is linear — 80k slashes followed by a character in near-constant time", () => {
    const hostile = "http://svc" + "/".repeat(80_000) + "x";
    const started = performance.now();
    const out = stripTrailingSlashes(hostile);
    const elapsed = performance.now() - started;
    expect(out).toBe(hostile);
    expect(elapsed).toBeLessThan(100);
  });
});
