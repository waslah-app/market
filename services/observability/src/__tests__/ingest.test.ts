// R5-S2: bind and auth policy for the OTLP receiver, against a real HTTP server.
import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import http from 'node:http';
import type { AddressInfo } from 'node:net';
import { handleTraceIngest, resolveIngestConfig, isAuthorized, DEFAULT_MAX_BODY_BYTES } from '../ingest.js';

const TOKEN = 'a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6';

describe('resolveIngestConfig', () => {
  it('defaults to loopback, no token, 1 MiB cap', () => {
    expect(resolveIngestConfig({})).toEqual({ host: '127.0.0.1', token: null, maxBodyBytes: DEFAULT_MAX_BODY_BYTES });
  });
  it('refuses a network bind without a token', () => {
    expect(() => resolveIngestConfig({ OBS_BIND_HOST: '0.0.0.0' })).toThrow(/OTLP_INGEST_TOKEN/);
    expect(() => resolveIngestConfig({ OBS_BIND_HOST: '10.0.0.5', OTLP_INGEST_TOKEN: '  ' })).toThrow(/OTLP_INGEST_TOKEN/);
  });
  it('refuses a short or padded token, and the message never holds it', () => {
    let msg = '';
    try { resolveIngestConfig({ OTLP_INGEST_TOKEN: 'short-secret' }); } catch (e: any) { msg = e.message; }
    expect(msg).toMatch(/at least 24/);
    expect(msg).not.toContain('short-secret');
    expect(() => resolveIngestConfig({ OTLP_INGEST_TOKEN: ` ${TOKEN}` })).toThrow();
  });
  it('accepts a network bind with a strong token', () => {
    expect(resolveIngestConfig({ OBS_BIND_HOST: '0.0.0.0', OTLP_INGEST_TOKEN: TOKEN })).toMatchObject({ host: '0.0.0.0', token: TOKEN });
  });
  it('refuses a bad body cap', () => {
    expect(() => resolveIngestConfig({ OTLP_MAX_BODY_BYTES: '0' })).toThrow();
    expect(() => resolveIngestConfig({ OTLP_MAX_BODY_BYTES: 'abc' })).toThrow();
  });
  it('isAuthorized: exact bearer only', () => {
    expect(isAuthorized(undefined, null)).toBe(true);
    expect(isAuthorized(`Bearer ${TOKEN}`, TOKEN)).toBe(true);
    expect(isAuthorized(undefined, TOKEN)).toBe(false);
    expect(isAuthorized(`Bearer ${TOKEN}x`, TOKEN)).toBe(false);
    expect(isAuthorized(TOKEN, TOKEN)).toBe(false);
  });
});

describe('POST /v1/traces over HTTP', () => {
  let server: http.Server;
  let base = '';
  let received = 0;
  beforeAll(async () => {
    const cfg = resolveIngestConfig({ OTLP_INGEST_TOKEN: TOKEN, OTLP_MAX_BODY_BYTES: '1024' });
    server = http.createServer((req, res) =>
      handleTraceIngest(req, res, cfg, () => { received += 1; return { accepted: 1, total: received }; }));
    await new Promise<void>(r => server.listen(0, cfg.host, r));
    const a = server.address() as AddressInfo;
    expect(a.address).toBe('127.0.0.1');
    base = `http://127.0.0.1:${a.port}/v1/traces`;
  });
  afterAll(() => new Promise<void>(r => server.close(() => r())));

  const body = JSON.stringify({ resourceSpans: [] });
  it('401 without a token, and the receiver is not called', async () => {
    const r = await fetch(base, { method: 'POST', body });
    expect(r.status).toBe(401);
    expect(received).toBe(0);
  });
  it('401 with a wrong token', async () => {
    const r = await fetch(base, { method: 'POST', body, headers: { authorization: 'Bearer wrong' } });
    expect(r.status).toBe(401);
    expect(received).toBe(0);
  });
  it('413 over the cap, receiver not called', async () => {
    const big = JSON.stringify({ resourceSpans: [], pad: 'x'.repeat(4096) });
    const r = await fetch(base, { method: 'POST', body: big, headers: { authorization: `Bearer ${TOKEN}` } });
    expect(r.status).toBe(413);
    expect(received).toBe(0);
  });
  it('400 on invalid JSON', async () => {
    const r = await fetch(base, { method: 'POST', body: '{', headers: { authorization: `Bearer ${TOKEN}` } });
    expect(r.status).toBe(400);
  });
  it('200 with the token and a small body', async () => {
    const r = await fetch(base, { method: 'POST', body, headers: { authorization: `Bearer ${TOKEN}` } });
    expect(r.status).toBe(200);
    expect(received).toBe(1);
  });
});
