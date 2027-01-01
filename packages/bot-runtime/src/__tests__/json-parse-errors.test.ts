/**
 * 139-L2: a body Fastify's JSON parser rejects is the caller's error, not ours.
 * The two parser codes (FST_ERR_CTP_INVALID_JSON_BODY, FST_ERR_CTP_EMPTY_JSON_BODY)
 * answer 400 with the route's documented validation code (errors.md, api.openapi.yml);
 * every other non-ChannelError stays the fixed 503 catch-all — except body-too-large,
 * which answers 413 CHANNEL_PAYLOAD_TOO_LARGE since CLM-0903.
 */

import Fastify from "fastify";
import { describe, expect, it } from "vitest";

import { sendChannelError } from "../http/errors.js";
import { authHeaders, harnessFor } from "./harness.js";

const ROUTES = [
  { url: "/channel/customer/webhook", code: "CHANNEL_INVALID_UPDATE" },
  { url: "/channel/messages", code: "CHANNEL_INVALID_MESSAGE" },
  { url: "/channel/customer/deep-links", code: "CHANNEL_INVALID_DEEP_LINK" },
] as const;

describe("JSON parser errors answer 400 with the route's validation code", () => {
  for (const { url, code } of ROUTES) {
    it(`${url}: malformed JSON ⇒ 400 ${code}`, async () => {
      const { app } = harnessFor("customer");
      const response = await app.inject({ method: "POST", url, headers: authHeaders(), payload: "{not json" });
      expect(response.statusCode).toBe(400);
      expect(response.json()).toEqual({ code, message: expect.any(String) });
    });

    it(`${url}: empty JSON body ⇒ 400 ${code}`, async () => {
      const { app } = harnessFor("customer");
      const response = await app.inject({ method: "POST", url, headers: authHeaders(), payload: "" });
      expect(response.statusCode).toBe(400);
      expect(response.json().code).toBe(code);
    });
  }

  it("a __proto__ key (secure-json-parse) ⇒ 400 CHANNEL_INVALID_DEEP_LINK", async () => {
    const { app } = harnessFor("customer");
    const response = await app.inject({
      method: "POST",
      url: "/channel/customer/deep-links",
      headers: authHeaders(),
      payload: '{"action":"open_app","params":{"__proto__":"x"}}',
    });
    expect(response.statusCode).toBe(400);
    expect(response.json().code).toBe("CHANNEL_INVALID_DEEP_LINK");
  });

  it("the parser's own message never reaches the caller", async () => {
    const { app } = harnessFor("customer");
    const response = await app.inject({
      method: "POST",
      url: "/channel/customer/deep-links",
      headers: authHeaders(),
      payload: "{not json",
    });
    expect(JSON.stringify(response.json())).not.toMatch(/FST_|Unexpected|position|token|Body cannot/i);
  });
});

describe("every other non-ChannelError stays the 503 catch-all", () => {
  function appThrowing(error: unknown) {
    const app = Fastify();
    app.setErrorHandler((err, request, reply) => sendChannelError(reply, err, request));
    app.post("/channel/:bot/deep-links", async () => {
      throw error;
    });
    return app;
  }

  const others: Array<[string, unknown]> = [
    ["a plain Error", new Error("boom")],
    ["a SyntaxError thrown by handler code", new SyntaxError("Unexpected token")],
    ["an error carrying statusCode 400 but no parser code", Object.assign(new Error("x"), { statusCode: 400 })],
    // CLM-0903: body-too-large left this list — it now answers 413 (asserted below).
    ["another Fastify code (invalid parse type)", Object.assign(new Error("x"), { code: "FST_ERR_CTP_INVALID_PARSE_TYPE", statusCode: 500 })],
    ["a parser code on a route with no validation code", null],
  ];

  for (const [label, error] of others) {
    it(label, async () => {
      const app =
        error === null
          ? (() => {
              const a = Fastify();
              a.setErrorHandler((err, request, reply) => sendChannelError(reply, err, request));
              a.post("/somewhere", async () => {
                throw Object.assign(new Error("x"), { code: "FST_ERR_CTP_INVALID_JSON_BODY", statusCode: 400 });
              });
              return a;
            })()
          : appThrowing(error);
      const response = await app.inject({ method: "POST", url: error === null ? "/somewhere" : "/channel/customer/deep-links", payload: {} });
      expect(response.statusCode).toBe(503);
      expect(response.json()).toEqual({ code: "CHANNEL_INTERNAL_ERROR", message: "خطأ داخلي غير متوقع" });
    });
  }
});

describe("CLM-0903: a body over bodyLimit is the caller's error ⇒ 413", () => {
  it("FST_ERR_CTP_BODY_TOO_LARGE ⇒ 413 CHANNEL_PAYLOAD_TOO_LARGE, fixed message", async () => {
    const app = Fastify();
    app.setErrorHandler((err, request, reply) => sendChannelError(reply, err, request));
    app.post("/channel/:bot/deep-links", async () => {
      throw Object.assign(new Error("Request body is too large"), { code: "FST_ERR_CTP_BODY_TOO_LARGE", statusCode: 413 });
    });
    const response = await app.inject({ method: "POST", url: "/channel/customer/deep-links", payload: {} });
    expect(response.statusCode).toBe(413);
    expect(response.json()).toEqual({ code: "CHANNEL_PAYLOAD_TOO_LARGE", message: "جسم الطلب يتجاوز الحدّ الأقصى" });
  });
});
