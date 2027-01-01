/**
 * Shared test harness for the bots layer.
 *
 * Builds a real bot app — real Telegram parser, real core use cases, real HTTP
 * routes — over in-memory stores and a mock channel. That combination is the
 * point: the assertions below exercise the production wiring, and the only thing
 * replaced is the transport, exactly as ADR-007's axiom promises.
 *
 * `app.inject` is used everywhere instead of a listening socket, so the suite
 * needs no port and no network.
 */

import { createBotIngressRateLimiters, type BotIngressRateLimiters } from "../http/ingress-rate-limit.js";
import type { UserAssertionIssuerPort } from "../user-assertion.js";
import {
  FakeIdentityBootstrap,
  FixedClock,
  InMemoryDeliveryStore,
  InMemoryOutbox,
  InMemoryProcessedUpdateStore,
  MockChannelAdapter,
  NO_JITTER,
  SequentialIdGenerator,
  StaticGroupRegistry,
  StaticMiniAppRegistry,
  exponentialBackoffPolicy,
  type BotPresence,
  type GroupPresence,
  type MockSendOutcome,
} from "@wasla/channel-core";
import { BOT_MINI_APP, WEBHOOK_SECRET_HEADER, type BotKind } from "@wasla/contracts-channel";
import {
  InMemoryServiceTokenReplayGuard,
  ServiceAuthKeyRegistry,
  serviceAuthHeaders,
} from "@wasla/service-auth";
import { TelegramUpdateParser } from "@wasla/telegram-adapter";
import type { FastifyInstance } from "fastify";

import type { ConversationHandler } from "../conversation.js";
import { createBotApp } from "../http/app.js";
import { CHANNEL_SCOPES, CHANNEL_SERVICE_AUDIENCE } from "../http/service-identity.js";
import type { ChannelServiceIdentityOptions } from "../http/service-identity.js";

/** A valid secret (≥ 16 characters, per MIN_WEBHOOK_SECRET_LENGTH). */
export const SECRET = "test-webhook-secret-value";

export const BASE_URL = "https://apps.wasla.test";

/** Test key registry for service-auth verification. */
export const TEST_SERVICE_SECRET = "channel-test-secret-0123456789abcdef";
export const TEST_ACTIVE_KID = "test-active";

export function createTestKeyRegistry(): ServiceAuthKeyRegistry {
  return new ServiceAuthKeyRegistry({
    keys: [{ kid: TEST_ACTIVE_KID, secret: TEST_SERVICE_SECRET, status: "active" }],
    activeKid: TEST_ACTIVE_KID,
  });
}

export function createTestServiceIdentity(): ChannelServiceIdentityOptions {
  return {
    keys: createTestKeyRegistry(),
    replayGuard: new InMemoryServiceTokenReplayGuard(),
    audience: CHANNEL_SERVICE_AUDIENCE,
  };
}

/** Sign a request for the channel boundary with the given scopes. */
export function signFor(
  method: string,
  url: string,
  options: { scopes?: readonly string[]; serviceName?: string } = {},
): Record<string, string> {
  return serviceAuthHeaders({
    serviceName: options.serviceName ?? "customer-bot",
    audience: CHANNEL_SERVICE_AUDIENCE,
    method: method.toUpperCase(),
    path: url,
    keys: createTestKeyRegistry(),
    scopes: options.scopes ?? Object.values(CHANNEL_SCOPES),
    now: new Date(),
  });
}

/** Presence of a bot, shaped exactly like the env-driven one. */
export function presenceOf(bot: BotKind): BotPresence {
  return {
    bot,
    miniApp: BOT_MINI_APP[bot],
    miniAppUrl: `${BASE_URL}/${bot}`,
    miniAppLabel: `تطبيق ${bot}`,
    deepLinkTemplate: `https://t.me/wasla_${bot}_bot?start={payload}`,
  };
}

export interface Harness {
  readonly app: FastifyInstance;
  readonly channel: MockChannelAdapter;
  readonly identity: FakeIdentityBootstrap;
  readonly outbox: InMemoryOutbox;
  readonly deliveries: InMemoryDeliveryStore;
  readonly presence: BotPresence;
  /** Unwrapped `app.inject` — bypasses the signed-header wrapper for ingress-proof tests. */
  readonly rawInject: FastifyInstance["inject"];
}

export interface HarnessOptions {
  /** Channel outcomes, consumed in order (the last one repeats). */
  readonly script?: MockSendOutcome[];
  readonly welcomeText?: string;
  /** Omit the configured secret, i.e. simulate a forgotten variable. */
  readonly withoutSecret?: boolean;
  /** Groups this deployment operates; absent means «private chats only». */
  readonly groups?: readonly GroupPresence[];
  /** Simulate a bot with no deep-link template configured. */
  readonly withoutGroupLink?: boolean;
  /** A domain flow, as a composition root would attach one. */
  readonly onConversation?: ConversationHandler;
  /** CLM-0903: ingress limiters with a small policy, for the N+1 ⇒ 429 tests. */
  readonly ingressRateLimiters?: BotIngressRateLimiters;
  /** Commands this bot answers; `start` only when omitted. */
  readonly supportedCommands?: readonly string[];
  /** ADR-060 · CLM-0440: a user-assertion issuer, as the runtime would wire one. */
  readonly userAssertions?: UserAssertionIssuerPort;
}

/** Build a bot app serving exactly one bot. */
export function harnessFor(bot: BotKind, options: HarnessOptions = {}): Harness {
  const clock = new FixedClock();
  const ids = new SequentialIdGenerator();
  const presence = presenceOf(bot);
  const channel = new MockChannelAdapter(options.script ?? [{ ok: true }]);
  const identity = new FakeIdentityBootstrap();
  const outbox = new InMemoryOutbox();
  const deliveries = new InMemoryDeliveryStore();
  const groups = new StaticGroupRegistry(options.groups ?? []);

  const app = createBotApp({
    ingressRateLimiters: options.ingressRateLimiters ?? createBotIngressRateLimiters(),
    deps: {
      bot,
      inbound: {
        parser: new TelegramUpdateParser(),
        processedUpdates: new InMemoryProcessedUpdateStore(),
        outbox,
        identity,
        clock,
        ids,
        groups,
        ...(options.supportedCommands === undefined
          ? {}
          : { supportedCommands: options.supportedCommands }),
      },
      outbound: {
        channel,
        deliveries,
        outbox,
        retry: exponentialBackoffPolicy({ jitter: NO_JITTER }),
        clock,
        ids,
        groups,
      },
      launch: { registry: new StaticMiniAppRegistry({ [bot]: presence }) },
      ...(options.userAssertions === undefined ? {} : { userAssertions: options.userAssertions }),
    },
    serviceIdentity: createTestServiceIdentity(),
    webhookSecret: options.withoutSecret ? undefined : SECRET,
    ...(options.withoutGroupLink ? { groupLinkAvailable: false } : {}),
    ...(options.welcomeText === undefined ? {} : { welcomeText: options.welcomeText }),
    ...(options.onConversation === undefined
      ? {}
      : { onConversation: options.onConversation }),
  });

  // Wrap `app.inject` so internal routes get signed service-auth headers
  // automatically — the same pattern proven in the services' test harnesses.
  // Webhook calls pass their own `authHeaders` which include the webhook secret;
  // the service-auth middleware sees `serviceIdentity: "open"` on the webhook
  // route and skips, so the extra header is harmless.
  const rawInject = app.inject.bind(app) as typeof app.inject;
  app.inject = ((options: Record<string, unknown>) =>
    rawInject({
      ...(options as object),
      headers: {
        ...signFor(
          String((options as { method?: string }).method ?? "GET"),
          String((options as { url?: string }).url ?? "/"),
        ),
        ...((options as { headers?: Record<string, string> }).headers ?? {}),
      },
    })) as typeof app.inject;

  return { app, channel, identity, outbox, deliveries, presence, rawInject };
}

/** Headers of an authentic webhook call. */
export function authHeaders(secret: string = SECRET): Record<string, string> {
  return { [WEBHOOK_SECRET_HEADER]: secret, "content-type": "application/json" };
}

/** A Telegram `/start` update (optionally carrying a deep-link payload). */
export function startUpdate(
  updateId: number,
  options: { chatId?: number; userId?: number; argument?: string } = {},
): Record<string, unknown> {
  const chatId = options.chatId ?? 4001;
  const userId = options.userId ?? 900123;
  const text = options.argument ? `/start ${options.argument}` : "/start";
  return {
    update_id: updateId,
    message: {
      message_id: updateId,
      date: 1_770_000_000,
      chat: { id: chatId, type: "private" },
      from: { id: userId, first_name: "مستخدم", language_code: "ar" },
      text,
    },
  };
}

/** A plain text Telegram update (not a command). */
export function textUpdate(updateId: number, text = "مرحباً"): Record<string, unknown> {
  return {
    update_id: updateId,
    message: {
      message_id: updateId,
      date: 1_770_000_000,
      chat: { id: 4001, type: "private" },
      from: { id: 900123, first_name: "مستخدم" },
      text,
    },
  };
}

/** A Telegram `/start` update issued inside a group (with the `@bot` suffix). */
export function groupStartUpdate(
  updateId: number,
  options: { chatId?: number; userId?: number } = {},
): Record<string, unknown> {
  const chatId = options.chatId ?? -1001;
  return {
    update_id: updateId,
    message: {
      message_id: updateId,
      date: 1_770_000_000,
      chat: { id: chatId, type: "supergroup", title: "دعم المدينة" },
      from: { id: options.userId ?? 900123, first_name: "مستخدم", language_code: "ar" },
      text: "/start@wasla_customer_bot",
    },
  };
}

/** A Telegram update announcing that the bot was added to a group. */
export function botAddedUpdate(
  updateId: number,
  options: { chatId?: number } = {},
): Record<string, unknown> {
  return {
    update_id: updateId,
    my_chat_member: {
      chat: { id: options.chatId ?? -1001, type: "supergroup", title: "دعم المدينة" },
      from: { id: 900123, first_name: "مشرف" },
      date: 1_770_000_000,
      old_chat_member: { status: "left" },
      new_chat_member: { status: "member" },
    },
  };
}
