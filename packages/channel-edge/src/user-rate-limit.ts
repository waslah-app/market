/**
 * `user-rate-limit.ts` — مُكيِّفُ حدِّ ما بعدَ التحقق (`EdgeRateLimiter`) فوقَ
 * حدٍّ مفتاحيٍّ مفتاحُهُ `telegram_user_id` وحدَهُ. العنوانُ لا يدخلُ المفتاحَ هنا
 * لأنَّ حدَّ ما قبلَ التحققِ مفتاحُهُ العنوانُ أصلًا.
 */

import type { EdgeRateLimiter } from "./create-channel-edge.js";
import {
  createInMemoryKeyedRateLimiter,
  EDGE_SESSION_RATE_LIMIT_POLICY,
  type KeyedRateLimiter,
} from "./rate-limit.js";

export function createUserRateLimiter(limiter: KeyedRateLimiter): EdgeRateLimiter {
  return {
    check(telegramUserId: number): boolean {
      return limiter.take(`tg:${telegramUserId}`).allowed;
    },
  };
}

/** حدّا مساراتِ الجلسةِ معًا — تركيبٌ واحدٌ للجذورِ والاختبارات. */
export function createEdgeSessionRateLimiters(
  now?: () => Date,
  policy: typeof EDGE_SESSION_RATE_LIMIT_POLICY = EDGE_SESSION_RATE_LIMIT_POLICY,
): { readonly rateLimiter: EdgeRateLimiter; readonly preVerifyRateLimiter: KeyedRateLimiter } {
  return {
    rateLimiter: createUserRateLimiter(
      createInMemoryKeyedRateLimiter({ ...policy.postVerifyPerUser, ...(now ? { now } : {}) }),
    ),
    preVerifyRateLimiter: createInMemoryKeyedRateLimiter({
      ...policy.preVerifyPerAddress,
      ...(now ? { now } : {}),
    }),
  };
}
