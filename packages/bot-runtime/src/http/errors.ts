/**
 * HTTP error mapping for the bots layer.
 *
 * Every failure that reaches the boundary is answered with the contract's
 * `Error` envelope `{ code, message, details? }` at the status the catalogue
 * assigns to the code (`statusForChannelError`) — the status is never chosen
 * here, so an error class can never mean 401 on one route and 403 on another.
 *
 * A body Fastify's JSON parser rejects (139-L2) is the caller's error: the two
 * parser codes answer the route's documented validation code (400) — errors.md
 * and api.openapi.yml already list 400 for each POST route. Matching is on the
 * exact Fastify codes and the route pattern, never on a message or statusCode.
 *
 * Anything else that is *not* a `ChannelError` (an unexpected throw)
 * becomes `CHANNEL_INTERNAL_ERROR` (503), the catalogue's catch-all. Its message
 * is fixed and carries no detail: an internal failure must not describe itself to
 * an unauthenticated caller (SECURITY_RULES).
 */

import type { FastifyReply, FastifyRequest } from "fastify";

import { ChannelError } from "@wasla/channel-core";
import type { ChannelErrorCode, ChannelErrorResponse } from "@wasla/contracts-channel";

/** Status of the catch-all, kept next to the body that uses it. */
const INTERNAL_STATUS = 503;

/** Fastify's JSON content-type parser failures (lib/content-type-parser.js). */
const JSON_PARSER_ERROR_CODES: ReadonlySet<string> = new Set([
  "FST_ERR_CTP_INVALID_JSON_BODY",
  "FST_ERR_CTP_EMPTY_JSON_BODY",
]);

/** The validation code each JSON route documents for a malformed body. */
const BODY_VALIDATION_CODE: Readonly<Record<string, ChannelErrorCode>> = Object.freeze({
  "/channel/:bot/webhook": "CHANNEL_INVALID_UPDATE",
  "/channel/messages": "CHANNEL_INVALID_MESSAGE",
  "/channel/:bot/deep-links": "CHANNEL_INVALID_DEEP_LINK",
});

/** Fastify's body-size refusal (lib/content-type-parser.js, lib/errors.js). */
const BODY_TOO_LARGE_CODES: ReadonlySet<string> = new Set(["FST_ERR_CTP_BODY_TOO_LARGE"]);

const PAYLOAD_TOO_LARGE_MESSAGE = "جسم الطلب يتجاوز الحدّ الأقصى";

export function isBodyTooLarge(error: unknown): boolean {
  if (typeof error !== "object" || error === null) return false;
  const code = (error as { code?: unknown }).code;
  return typeof code === "string" && BODY_TOO_LARGE_CODES.has(code);
}

/** Fixed, detail-free message: the parser's own text is never echoed. */
const INVALID_BODY_MESSAGE = "جسم الطلب ليس JSON صالحاً";

function bodyValidationCode(error: unknown, request: FastifyRequest | undefined): ChannelErrorCode | null {
  if (!request || typeof error !== "object" || error === null) return null;
  const code = (error as { code?: unknown }).code;
  if (typeof code !== "string" || !JSON_PARSER_ERROR_CODES.has(code)) return null;
  const route = request.routeOptions?.url;
  return route !== undefined && Object.hasOwn(BODY_VALIDATION_CODE, route) ? BODY_VALIDATION_CODE[route]! : null;
}

/** Map a thrown error onto the contract error envelope and send it. */
export function sendChannelError(reply: FastifyReply, error: unknown, request?: FastifyRequest): void {
  const validation = bodyValidationCode(error, request);
  if (validation !== null) {
    const mapped = new ChannelError(validation, { message: INVALID_BODY_MESSAGE });
    reply.status(mapped.status).send({ code: mapped.code, message: mapped.message } satisfies ChannelErrorResponse);
    return;
  }

  // CLM-0903: a body over `bodyLimit` is Fastify's FST_ERR_CTP_BODY_TOO_LARGE. It used to
  // fall through to the 503 catch-all, so an oversized webhook answered «degraded» — and a
  // 5xx makes Telegram retry. It is the caller's error: 413, any route, before parsing.
  if (isBodyTooLarge(error)) {
    const mapped = new ChannelError("CHANNEL_PAYLOAD_TOO_LARGE", { message: PAYLOAD_TOO_LARGE_MESSAGE });
    reply.status(mapped.status).send({ code: mapped.code, message: mapped.message } satisfies ChannelErrorResponse);
    return;
  }

  if (error instanceof ChannelError) {
    reply.status(error.status).send({
      code: error.code,
      message: error.message,
      ...(error.details ? { details: error.details } : {}),
    } satisfies ChannelErrorResponse);
    return;
  }

  reply.status(INTERNAL_STATUS).send({
    code: "CHANNEL_INTERNAL_ERROR",
    message: "خطأ داخلي غير متوقع",
  } satisfies ChannelErrorResponse);
}
