import { describe, it, expect } from "vitest";
import { readFileSync } from "node:fs";
import { generateApiKey, hashKey, verifyKey, keyMatchesPrefix } from "../domain/credentials.js";

describe("API credential generation", () => {
  it("generates a key with wsk_ prefix", () => {
    const { plaintext } = generateApiKey();
    expect(plaintext).toMatch(/^wsk_[0-9a-f]{64}$/);
  });

  it("generates a key prefix of 8 chars", () => {
    const { keyPrefix } = generateApiKey();
    expect(keyPrefix).toHaveLength(8);
  });

  it("produces a SHA-256 hash (64 hex chars)", () => {
    const { keyHash } = generateApiKey();
    expect(keyHash).toMatch(/^[0-9a-f]{64}$/);
  });

  it("produces different keys on each call", () => {
    const a = generateApiKey();
    const b = generateApiKey();
    expect(a.plaintext).not.toBe(b.plaintext);
    expect(a.keyHash).not.toBe(b.keyHash);
  });

  it("verifyKey returns true for matching key", () => {
    const { plaintext, keyHash } = generateApiKey();
    expect(verifyKey(plaintext, keyHash)).toBe(true);
  });

  it("verifyKey returns false for wrong key", () => {
    const { keyHash } = generateApiKey();
    expect(verifyKey("wsk_wrongkey", keyHash)).toBe(false);
  });

  it("keyMatchesPrefix returns true for matching prefix", () => {
    const { plaintext, keyPrefix } = generateApiKey();
    expect(keyMatchesPrefix(plaintext, keyPrefix)).toBe(true);
  });

  it("keyMatchesPrefix returns false for non-matching prefix", () => {
    expect(keyMatchesPrefix("wsk_abc123", "wsk_xyz")).toBe(false);
  });

  it("hashKey is deterministic", () => {
    const plaintext = "wsk_test123";
    expect(hashKey(plaintext)).toBe(hashKey(plaintext));
  });
});

// CLM-0876 — verifyKey must compare digests in constant time and fail closed on a malformed hash.
describe("verifyKey hardening (CLM-0876)", () => {
  it("rejects a stored hash of the wrong length without throwing", () => {
    const { plaintext, keyHash } = generateApiKey();
    expect(verifyKey(plaintext, keyHash.slice(0, 63))).toBe(false);
    expect(verifyKey(plaintext, keyHash + "0")).toBe(false);
    expect(verifyKey(plaintext, "")).toBe(false);
  });

  it("rejects a stored hash that is not lowercase hex", () => {
    const { plaintext, keyHash } = generateApiKey();
    if (/[a-f]/.test(keyHash)) expect(verifyKey(plaintext, keyHash.toUpperCase())).toBe(false);
    expect(verifyKey(plaintext, "z".repeat(64))).toBe(false);
  });

  it("rejects a hash that differs only in its last nibble", () => {
    const { plaintext, keyHash } = generateApiKey();
    const last = keyHash.at(-1) === "0" ? "1" : "0";
    expect(verifyKey(plaintext, keyHash.slice(0, 63) + last)).toBe(false);
  });

  it("compares with crypto.timingSafeEqual, not ===", () => {
    const src = readFileSync(new URL("../domain/credentials.ts", import.meta.url), "utf8");
    const start = src.indexOf("export function verifyKey");
    const body = src.slice(start, src.indexOf("\n}\n", start) + 2);
    expect(body).toMatch(/timingSafeEqual\(/);
    expect(body).not.toMatch(/===\s*storedHash/);
  });
});
