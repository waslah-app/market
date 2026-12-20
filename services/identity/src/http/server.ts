/**
 * Identity service bootstrap (composition root).
 *
 * Wires concrete adapters and starts the Fastify server:
 *  - Postgres adapters when DATABASE_URL is set (production/staging);
 *  - in-memory adapters otherwise (local dev / smoke runs).
 *
 * Not exercised by the unit test suite (which uses createIdentityApp +
 * app.inject with in-memory deps). Run with: `node --import tsx ...` or after
 * `pnpm --filter @wasla/identity-service build`. Port via PORT (default 8080).
 */

import { keyRegistryFromEnv, type ServiceTokenReplayGuard } from "@wasla/service-auth";
import { createServiceTokenReplayGuardFromEnv } from "@wasla/service-auth/replay-store";
import { userAssertionSigningKeyFromEnv } from "@wasla/service-auth/user-assertion";

import { readPortEnv } from "@wasla/config";

import { createIdentityApp } from "./app.js";
import {
  SystemClock,
  CryptoIdGenerator,
  InMemoryIdentityRepository,
  InMemoryOutbox,
  InMemoryPublicIdSequence,
  InMemorySessionRepository,
  PostgresIdentityRepository,
  PostgresOutbox,
  PostgresPublicIdSequence,
  PostgresSessionRepository,
  createDb,
  assertPublicIdSequence,
} from "../index.js";
import type { SessionUseCaseDeps } from "../use-cases/session.js";
import type { UseCaseDeps } from "../use-cases/resolve-telegram-identity.js";
import { registerMetrics, instrumentApp, addMetricsEndpoint, startTracing } from "@wasla/observability";
import { attachDatabaseHealth, refuseMemoryPersistenceInProduction } from "@wasla/resilience";

async function buildDeps(): Promise<{
  deps: UseCaseDeps;
  sessionDeps: SessionUseCaseDeps;
}> {
  const clock = new SystemClock();
  const idGen = new CryptoIdGenerator();

  if (process.env.DATABASE_URL) {
    const { db } = createDb({
      connectionString: process.env.DATABASE_URL,
    });
    // Read-only and fail closed: the migration owns the DDL (no CREATE privilege at runtime).
    await assertPublicIdSequence(db);
    return {
      deps: {
        repo: new PostgresIdentityRepository(db),
        outbox: new PostgresOutbox(db),
        publicIdSeq: new PostgresPublicIdSequence(db),
        clock,
        idGen,
      },
      sessionDeps: {
        sessions: new PostgresSessionRepository(db),
        repo: new PostgresIdentityRepository(db),
        clock,
        idGen,
      },
    };
  }

  // Fail closed: memory stores are refused under NODE_ENV=production (they lose every write on restart).
  refuseMemoryPersistenceInProduction({ service: "identity-service", variable: "DATABASE_URL", env: process.env });
  // In-memory dev mode.
  const repo = new InMemoryIdentityRepository();
  return {
    deps: {
      repo,
      outbox: new InMemoryOutbox(),
      publicIdSeq: new InMemoryPublicIdSequence(),
      clock,
      idGen,
    },
    sessionDeps: {
      sessions: new InMemorySessionRepository(),
      repo,
      clock,
      idGen,
    },
  };
}

/**
 * ADR-069 · CLM-0519: حالاتُ استخدامِ الجلسةِ في الإقلاعِ تُبنى مع `deps` نفسِها —
 * فمصدرُ الحقيقةِ واحدٌ (القاعدةُ نفسُها أو الذاكرةُ نفسُها) والاختبارُ يُمرِّرُ
 * ساعتَهُ ومُولِّدَهُ بنفسِهِ. الفاعلُ يُشتقُّ من مسارِ الثقةِ عندَ المسارِ، لا من
 * جسمِ الطلبِ (I-03). (انظر `buildDeps` أعلاه: مصدرٌ واحدٌ للمستودعاتِ لا مصدران.)
 */

/**
 * مفاتيح هوية الخدمة ومخزن آثار الإعادة لحد الهويّة.
 *
 * لا قيمة افتراضية للمفاتيح: خدمة بلا مفاتيح لا تفرّق منادياً من مزوّر، فتشغيلها
 * «مؤقتاً بلا فرض» هو تشغيل الثغرة نفسها — وهذا الحدُّ يربط هويّات ويبدأ استعادة
 * حساب، فأثر الثغرة فيه استيلاء لا قراءة. والإخفاق عند الإقلاع برسالة تسمّي
 * المتغير أرخص من حدِّ هويّة مفتوح لا أحد يراه.
 *
 * ومخزنُ آثارِ الإعادةِ **مشترَكٌ بينَ النسخِ** (ADR-035 · إغلاقُ
 * `RISK-0015`): يُبنى من البيئةِ فوقَ Postgres في
 * `createServiceTokenReplayGuardFromEnv`، ولا هبوطَ إلى الذاكرةِ بالسكوتِ —
 * نمطُ الذاكرةِ يُطلَبُ صراحةً ويُرفَضُ في `NODE_ENV=production`.
 */
function serviceIdentityWiring(): {
  keys: ReturnType<typeof keyRegistryFromEnv>;
  replayGuard: ServiceTokenReplayGuard;
} {
  return {
    keys: keyRegistryFromEnv(process.env),
    replayGuard: createServiceTokenReplayGuardFromEnv(process.env),
  };
}

async function main(): Promise<void> {
  const { deps, sessionDeps } = await buildDeps();
    // M2-08b: Start observability tracing (no-op without OTEL_EXPORTER_OTLP_ENDPOINT)
  const stopTracing = startTracing("identity");

  const app = createIdentityApp({
    deps,
    logger: true,
    serviceIdentity: serviceIdentityWiring(),
    // ADR-060 · CLM-0440: المفتاحُ الخاصُّ يُقرأُ من سرِّ البيئةِ ولا يُطبَعُ. غيابُهُ ⇒ لا إصدارَ (503).
    userAssertion: { signingKey: userAssertionSigningKeyFromEnv(process.env) },
    // ADR-069 · CLM-0519: مساراتُ دورةِ حياةِ الجلسةِ — الإصدارُ والاستبدالُ والسحبُ.
    session: sessionDeps,
  });

  // M2-08b: Wire observability — metrics middleware + /metrics endpoint
  const metrics = registerMetrics("identity");
  instrumentApp(app, metrics);
  addMetricsEndpoint(app, metrics);
  const port = readPortEnv(process.env, "PORT", 8080);

  for (const signal of ["SIGTERM", "SIGINT"] as const) {
    process.once(signal, () => {
      stopTracing();
      void app.close().then(() => process.exit(0));
    });
  }

  try {
    // RISK-0058 · ADR-059: health answers 503 with the real database state when a pool is down.
    attachDatabaseHealth(app, { paths: ["/health"], service: "identity" });
    await app.listen({ port, host: "0.0.0.0" });
  } catch (err) {
    stopTracing();
    app.log.error(err);
    process.exit(1);
  }
}

await main();
