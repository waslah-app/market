// R5-S2: bind and auth policy for the OTLP receiver, against a real HTTP server.
import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import http from 'node:http';
import type { AddressInfo } from 'node:net';
import { handleTraceIngest, resolveIngestConfig, isAuthorized, readAllowed, guardRead, DEFAULT_MAX_BODY_BYTES } from '../ingest.js';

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

// 134-M1 (reviewer cycle 6): reads were open with CORS `*` even when a token was set.
describe('read routes (134-M1)', () => {
  it('readAllowed: no token → open (loopback boot, unchanged)', () => {
    expect(readAllowed('GET', '/api/v1/traces', undefined, null)).toBe(true);
  });
  it('readAllowed: token set → only /healthz and preflight without it', () => {
    expect(readAllowed('GET', '/healthz', undefined, TOKEN)).toBe(true);
    expect(readAllowed('OPTIONS', '/api/v1/traces', undefined, TOKEN)).toBe(true);
    for (const p of ['/', '/metrics', '/api/v1/traces', '/api/v1/targets', '/api/v1/alerts', '/unknown']) {
      expect(readAllowed('GET', p, undefined, TOKEN)).toBe(false);
      expect(readAllowed('GET', p, 'Bearer wrong', TOKEN)).toBe(false);
      expect(readAllowed('GET', p, `Bearer ${TOKEN}`, TOKEN)).toBe(true);
    }
    expect(readAllowed('POST', '/healthz', undefined, TOKEN)).toBe(false);
    // 136-L1: only POST /v1/traces is exempt (it has its own check).
    expect(readAllowed('POST', '/v1/traces', undefined, TOKEN)).toBe(true);
    expect(readAllowed('POST', '/other', undefined, TOKEN)).toBe(false);
    expect(readAllowed('POST', '/other', `Bearer ${TOKEN}`, TOKEN)).toBe(true);
  });

  describe('over HTTP with OBS_BIND_HOST=0.0.0.0 and a token', () => {
    let server: http.Server;
    let base = '';
    beforeAll(async () => {
      const cfg = resolveIngestConfig({ OBS_BIND_HOST: '0.0.0.0', OTLP_INGEST_TOKEN: TOKEN });
      expect(cfg.host).toBe('0.0.0.0');
      server = http.createServer((req, res) => {
        const path = new URL(req.url || '/', 'http://x').pathname;
        res.setHeader('Access-Control-Allow-Origin', '*');
        if (!guardRead(req, res, path, cfg)) return;
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ status: 'success', data: { traces: ['secret-attr'] } }));
      });
      // Test listens on loopback; cfg (and so the guard) is the 0.0.0.0 one.
      await new Promise<void>(r => server.listen(0, '127.0.0.1', r));
      base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
    });
    afterAll(() => new Promise<void>(r => server.close(() => r())));

    it('GET /api/v1/traces without Authorization → 401, no trace data', async () => {
      const r = await fetch(`${base}/api/v1/traces`);
      expect(r.status).toBe(401);
      expect(r.headers.get('www-authenticate')).toBe('Bearer');
      expect(await r.text()).not.toContain('secret-attr');
    });
    it('GET / , /metrics, /api/v1/targets, /api/v1/alerts without it → 401', async () => {
      for (const p of ['/', '/metrics', '/api/v1/targets', '/api/v1/alerts']) {
        expect((await fetch(`${base}${p}`)).status).toBe(401);
      }
    });
    it('wrong token → 401; right token → 200', async () => {
      expect((await fetch(`${base}/api/v1/traces`, { headers: { authorization: 'Bearer wrong' } })).status).toBe(401);
      expect((await fetch(`${base}/api/v1/traces`, { headers: { authorization: `Bearer ${TOKEN}` } })).status).toBe(200);
    });
    it('136-L1: POST /other without Authorization → 401', async () => {
      const r = await fetch(`${base}/other`, { method: 'POST', body: '{}' });
      expect(r.status).toBe(401);
      expect(await r.text()).not.toContain('secret-attr');
    });
    it('GET /healthz stays open', async () => {
      expect((await fetch(`${base}/healthz`)).status).toBe(200);
    });
  });
});
