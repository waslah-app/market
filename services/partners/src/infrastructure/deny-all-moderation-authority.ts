/**
 * CLM-0896 — the production moderation authority for partners, until a real one exists.
 *
 * Owner decision (a): only an authorized WASLA admin holding
 * `marketplace:store:review:decide` suspends or reinstates a store. No production
 * port that resolves that claim is available to this service yet
 * (BLOCKED_BY_DEPENDENCY), so the root wires this port explicitly: every check
 * answers `false` and suspend/reinstate deny. Wiring it visibly (instead of leaving
 * the option unset) keeps the composition guard honest: the denial is a decision
 * in the root, not an omission.
 */
import type { ModerationAuthorityPort } from "../ports.js";

export const denyAllModerationAuthority: ModerationAuthorityPort = {
  async holdsClaim(): Promise<boolean> {
    return false;
  },
};
