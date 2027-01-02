/**
 * API credential domain — issuance and revocation.
 *
 * (ADR-055 §4): API credentials are scoped to a single store, hashed at rest
 * (SHA-256), and revocable independently of the user account.
 */

import { createHash, randomBytes, timingSafeEqual } from "node:crypto";

const KEY_BYTES = 32;
const PREFIX_LENGTH = 8;

export function generateApiKey(): { plaintext: string; keyPrefix: string; keyHash: string } {
  const raw = randomBytes(KEY_BYTES);
  const plaintext = `wsk_${raw.toString("hex")}`;
  const keyPrefix = plaintext.slice(0, PREFIX_LENGTH);
  const keyHash = hashKey(plaintext);
  return { plaintext, keyPrefix, keyHash };
}

/**
 * SHA-256 on purpose (ADR-055, Decision 4): the input is a 256-bit random key from randomBytes,
 * not a human password; the stored prefix reveals 4 hex chars, leaving 240 bits. A slow KDF adds
 * nothing against brute force here, and the indexed lookup `WHERE key_hash = $1` needs a
 * deterministic, unsalted digest. Do not replace with a password KDF (argon2/bcrypt).
 */
export function hashKey(plaintext: string): string {
  return createHash("sha256").update(plaintext).digest("hex");
}

/**
 * Constant-time comparison of SHA-256 hex digests (CLM-0876). A stored hash that is not
 * exactly 64 lowercase hex chars never matches; lengths are checked before timingSafeEqual,
 * which throws on unequal lengths.
 */
export function verifyKey(plaintext: string, storedHash: string): boolean {
  if (typeof storedHash !== "string" || !/^[0-9a-f]{64}$/.test(storedHash)) return false;
  const actual = Buffer.from(hashKey(plaintext), "hex");
  const expected = Buffer.from(storedHash, "hex");
  if (actual.length !== expected.length) return false;
  return timingSafeEqual(actual, expected);
}

export function keyMatchesPrefix(plaintext: string, prefix: string): boolean {
  return plaintext.startsWith(prefix);
}
