/**
 * CLM-0896 — characterization: the production root (`server.ts`) does not boot without
 * service-identity keys. Missing keys surface as an explicit boot error before any
 * Fastify app exists or any port is bound — not as a silently unauthenticated service,
 * and not as the RISK-0059 shape (an app registered with identity but no keys).
 */
import { afterEach, describe, expect, it, vi } from "vitest";

const listen = vi.fn();
const createPartnersApp = vi.fn(() => ({ listen, addHook: vi.fn(), log: { error: vi.fn() }, close: vi.fn() }));

vi.mock("../infrastructure/pg.js", () => ({ createPartnersPool: () => ({ end: vi.fn() }) }));
vi.mock("@wasla/observability", () => ({
  registerMetrics: vi.fn(),
  instrumentApp: vi.fn(),
  addMetricsEndpoint: vi.fn(),
  startTracing: () => () => undefined,
}));
vi.mock("../http/app.js", () => ({ createPartnersApp }));

describe("partners production root — boot without identity keys", () => {
  const saved = { ...process.env };
  afterEach(() => {
    process.env = { ...saved };
    vi.resetModules();
  });

  it("rejects at import and never creates the app or binds a port", async () => {
    for (const k of Object.keys(process.env)) if (k.startsWith("WASLA_SERVICE_AUTH")) delete process.env[k];
    const exit = vi.spyOn(process, "exit").mockImplementation((() => undefined) as never);
    await expect(import("../http/server.js")).rejects.toThrow(/WASLA_SERVICE_AUTH/);
    expect(createPartnersApp).not.toHaveBeenCalled();
    expect(listen).not.toHaveBeenCalled();
    exit.mockRestore();
  });
});
