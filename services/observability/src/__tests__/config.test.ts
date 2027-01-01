import { describe, it, expect, vi } from 'vitest';
import net from 'node:net';
import dns from 'node:dns';
import { readFileSync, readdirSync } from 'node:fs';
import { loadTargets, readTargets, parseTargets, TARGETS_DIR, SLI_THRESHOLDS, SCRAPE_INTERVAL_MS } from '../config.js';

// CLM-0499 · ADR-068: one targets file per environment, selected by WASLA_OBS_ENVIRONMENT.
const ENVS = readdirSync(TARGETS_DIR).filter(f => f.endsWith('.targets')).map(f => f.replace(/\.targets$/, ''));

describe('observability targets', () => {
  // CLM-0910 (D-OWN-DEPLOY): provider-neutral — `production` (hosts under the reserved `.invalid`
  // TLD until a server is chosen) and `retired` (keeps the fail-closed property under test).
  it('ships the production and retired environments', () => {
    expect(ENVS.sort()).toEqual(['production', 'retired']);
  });

  it.each(ENVS)('%s defines the same 14 services, https only, reserved .invalid hosts', (env) => {
    const t = readTargets({ WASLA_OBS_ENVIRONMENT: env });
    expect(t.environment).toBe(env);
    expect(t.services).toHaveLength(14);
    for (const s of t.services) expect(s.url).toMatch(/^https:\/\/[a-z0-9.-]+\.invalid$/);
    const prod = readTargets({ WASLA_OBS_ENVIRONMENT: 'production' });
    expect(t.services.map(s => s.name)).toEqual(prod.services.map(s => s.name));
  });

  it('production never points at a retired host; no environment owns paging before a server is chosen', () => {
    const retiredHosts = new Set(readTargets({ WASLA_OBS_ENVIRONMENT: 'retired' }).services.map(s => s.url));
    const prod = readTargets({ WASLA_OBS_ENVIRONMENT: 'production' });
    for (const s of prod.services) expect(retiredHosts.has(s.url)).toBe(false);
    expect(prod.alertmanager).toBeNull();
    expect(readTargets({ WASLA_OBS_ENVIRONMENT: 'retired' }).alertmanager).toBeNull();
  });

  it('at most one environment owns paging', () => {
    const owners = ENVS.filter(e => readTargets({ WASLA_OBS_ENVIRONMENT: e }).alertmanager !== null);
    expect(owners.length).toBeLessThanOrEqual(1);
  });

  // OBS-L1: a retired environment must not boot (its deleted hosts could be re-registered).
  it('retired is marked retired and fails closed at boot, with no fetch and no socket', () => {
    // 138-I2: not only fetch — no socket connect and no DNS lookup either.
    const spy = vi.spyOn(globalThis, 'fetch');
    const sock = vi.spyOn(net.Socket.prototype, 'connect');
    const look = vi.spyOn(dns, 'lookup');
    try {
      expect(readTargets({ WASLA_OBS_ENVIRONMENT: 'retired' }).retired).toBe(true);
      expect(() => loadTargets({ WASLA_OBS_ENVIRONMENT: 'retired' })).toThrow(/retired/);
      expect(spy).not.toHaveBeenCalled();
      expect(sock).not.toHaveBeenCalled();
      expect(look).not.toHaveBeenCalled();
    } finally { spy.mockRestore(); sock.mockRestore(); look.mockRestore(); }
  });

  it('production is not retired', () => {
    expect(loadTargets({ WASLA_OBS_ENVIRONMENT: 'production' }).retired).toBe(false);
  });

  it('status grammar: active, retired, nothing else, at most once', () => {
    const base = 'environment e\nalertmanager none\nservice a https://a.invalid\n';
    expect(parseTargets(base, 'e').retired).toBe(false);
    expect(parseTargets(base + 'status active\n', 'e').retired).toBe(false);
    expect(parseTargets(base + 'status retired\n', 'e').retired).toBe(true);
    expect(() => parseTargets(base + 'status gone\n', 'e')).toThrow(/status must be/);
    expect(() => parseTargets(base + 'status active\nstatus retired\n', 'e')).toThrow(/unrecognised/);
  });

  it('fails closed without an environment', () => {
    expect(() => loadTargets({})).toThrow(/WASLA_OBS_ENVIRONMENT is not set/);
  });

  it('fails closed on an unknown or malformed environment', () => {
    expect(() => loadTargets({ WASLA_OBS_ENVIRONMENT: 'staging' })).toThrow(/no targets file/);
    expect(() => loadTargets({ WASLA_OBS_ENVIRONMENT: '../x' })).toThrow(/must match/);
  });

  it('rejects a file whose declared environment differs', () => {
    const text = readFileSync(`${TARGETS_DIR}/production.targets`, 'utf8');
    expect(() => parseTargets(text, 'retired')).toThrow(/declares environment/);
  });

  it('rejects http, paths, duplicates, unknown lines and a missing alertmanager line', () => {
    const base = 'environment e\nalertmanager none\n';
    expect(() => parseTargets(base + 'service a http://a.example.invalid\n', 'e')).toThrow(/https/);
    expect(() => parseTargets(base + 'service a https://a.example.invalid/x\n', 'e')).toThrow(/https/);
    expect(() => parseTargets(base + 'service a https://a.x\nservice a https://b.x\n', 'e')).toThrow(/duplicate/);
    expect(() => parseTargets(base + 'target a\n', 'e')).toThrow(/unrecognised/);
    expect(() => parseTargets('environment e\nservice a https://a.x\n', 'e')).toThrow(/alertmanager/);
    expect(() => parseTargets(base, 'e')).toThrow(/no services/);
  });
});

describe('observability config', () => {
  it('defines SLI thresholds', () => {
    expect(SLI_THRESHOLDS.availability).toBeGreaterThan(0);
    expect(SLI_THRESHOLDS.latencyP95).toBeGreaterThan(0);
    expect(SLI_THRESHOLDS.errorRate).toBeGreaterThan(0);
  });

  it('uses a 30s scrape interval', () => {
    expect(SCRAPE_INTERVAL_MS).toBe(30000);
  });
});
