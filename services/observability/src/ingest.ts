// R5-S2 (reviewer cycle 5): the OTLP receiver accepted POST /v1/traces from anyone
// and the collector listened on every interface. This module decides where the
// collector binds and who may push traces, and reads the body with a hard cap.
//
// - OBS_BIND_HOST unset → 127.0.0.1 (loopback only).
// - OBS_BIND_HOST set to a non-loopback address → OTLP_INGEST_TOKEN is required
//   (>= 24 chars), otherwise boot fails closed.
// - OTLP_INGEST_TOKEN set → POST /v1/traces needs `Authorization: Bearer <token>`
//   (OpenTelemetry exporters send it via OTEL_EXPORTER_OTLP_HEADERS).
// - 134-M1 (reviewer cycle 6): the same token guards every read route
//   (`/`, `/metrics`, `/api/v1/*`) — traces may carry sensitive attributes.
//   Only `GET /healthz` (counters, no trace data) and CORS preflight stay open.
// - Body cap: OTLP_MAX_BODY_BYTES (default 1 MiB) → 413.

import type { IncomingMessage, ServerResponse } from 'node:http';
import { timingSafeEqual } from 'node:crypto';

export const MIN_INGEST_TOKEN_LENGTH = 24;
export const DEFAULT_MAX_BODY_BYTES = 1024 * 1024;

const LOOPBACK = new Set(['127.0.0.1', '::1', 'localhost']);

export interface IngestConfig {
  host: string;
  token: string | null;
  maxBodyBytes: number;
}

export function resolveIngestConfig(env: Record<string, string | undefined>): IngestConfig {
  const host = (env.OBS_BIND_HOST ?? '').trim() || '127.0.0.1';
  const raw = env.OTLP_INGEST_TOKEN;
  const token = raw === undefined || raw.trim() === '' ? null : raw;
  if (token !== null && (token !== token.trim() || token.length < MIN_INGEST_TOKEN_LENGTH)) {
    throw new Error(`OTLP_INGEST_TOKEN must be at least ${MIN_INGEST_TOKEN_LENGTH} characters with no surrounding whitespace`);
  }
  if (!LOOPBACK.has(host) && token === null) {
    throw new Error(`OBS_BIND_HOST=${host} is not loopback; set OTLP_INGEST_TOKEN to accept traces from the network`);
  }
  const capRaw = (env.OTLP_MAX_BODY_BYTES ?? '').trim();
  const maxBodyBytes = capRaw === '' ? DEFAULT_MAX_BODY_BYTES : Number(capRaw);
  if (!Number.isInteger(maxBodyBytes) || maxBodyBytes <= 0) {
    throw new Error('OTLP_MAX_BODY_BYTES must be a positive integer');
  }
  return { host, token, maxBodyBytes };
}

export function isAuthorized(header: string | undefined, token: string | null): boolean {
  if (token === null) return true;
  const expected = Buffer.from(`Bearer ${token}`);
  const given = Buffer.from(header ?? '');
  return given.length === expected.length && timingSafeEqual(given, expected);
}

/** Routes reachable without the token when one is set (liveness probes). */
/** The one POST route; it carries its own token check in handleTraceIngest. */
export const TRACE_INGEST_PATH = '/v1/traces';

export const PUBLIC_READ_PATHS: ReadonlySet<string> = new Set(['/healthz']);

/**
 * 134-M1: read access policy. No token (loopback-only boot) → open, as before.
 * Token set → every non-OPTIONS request outside PUBLIC_READ_PATHS needs the bearer,
 * except POST /v1/traces, which keeps its own check in handleTraceIngest (136-L1:
 * any other POST route is guarded here, so a new one cannot be left open).
 */
export function readAllowed(method: string | undefined, path: string, header: string | undefined, token: string | null): boolean {
  if (token === null || method === 'OPTIONS') return true;
  // 136-L1: only the OTLP receiver is exempt here — handleTraceIngest checks it.
  if (method === 'POST' && path === TRACE_INGEST_PATH) return true;
  if (method === 'GET' && PUBLIC_READ_PATHS.has(path)) return true;
  return isAuthorized(header, token);
}

function sendJson(res: ServerResponse, status: number, body: unknown): void {
  res.writeHead(status, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(body));
}

/**
 * 134-M1: request guard used by index.ts before routing. Returns true when the
 * request may proceed; otherwise it has already answered 401.
 */
export function guardRead(req: IncomingMessage, res: ServerResponse, path: string, cfg: IngestConfig): boolean {
  if (readAllowed(req.method, path, req.headers.authorization, cfg.token)) return true;
  res.setHeader('WWW-Authenticate', 'Bearer');
  sendJson(res, 401, { status: 'error', message: 'unauthorized' });
  return false;
}

/** POST /v1/traces: auth first, then a capped body, then the receiver. */
export function handleTraceIngest(
  req: IncomingMessage,
  res: ServerResponse,
  cfg: IngestConfig,
  receive: (json: unknown) => object,
): void {
  if (!isAuthorized(req.headers.authorization, cfg.token)) {
    sendJson(res, 401, { status: 'error', message: 'unauthorized' });
    req.resume();
    return;
  }
  const declared = Number(req.headers['content-length'] ?? NaN);
  if (Number.isFinite(declared) && declared > cfg.maxBodyBytes) {
    res.setHeader('Connection', 'close');
    sendJson(res, 413, { status: 'error', message: 'payload too large' });
    req.resume();
    return;
  }
  const chunks: Buffer[] = [];
  let size = 0;
  let aborted = false;
  req.on('data', (chunk: Buffer) => {
    if (aborted) return;
    size += chunk.length;
    if (size > cfg.maxBodyBytes) {
      aborted = true;
      chunks.length = 0;
      res.setHeader('Connection', 'close');
      sendJson(res, 413, { status: 'error', message: 'payload too large' });
      req.resume();
      return;
    }
    chunks.push(chunk);
  });
  req.on('end', () => {
    if (aborted) return;
    try {
      const json = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      sendJson(res, 200, { status: 'success', ...receive(json) });
    } catch (err: any) {
      sendJson(res, 400, { status: 'error', message: err.message });
    }
  });
}
