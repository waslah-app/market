/**
 * Process entry point of the driver bot: the one file that binds a port.
 *
 * Kept separate from `server.ts` so importing the wiring — in a test, or in a
 * future in-process host — never starts a listener as a side effect.
 *
 * It passes `buildApp` and does **not** call `runBot(BOT)`: `runBot` builds the app
 * from the shared runtime directly, which would skip this bot's composition root and
 * therefore its domain flows. That was a real defect, fixed in Phase 05 · MR 5/6 —
 * see `runBotApp` in @wasla/bot-runtime for what it cost.
 */

import { runBotApp } from "@wasla/bot-runtime";

import { BOT } from "./server.js";
import { buildAppWithEdge } from "./edge.js";

// CLM-0901 (D6 كبوتِ العميل): المدخلُ يبني عبرَ `buildAppWithEdge`، وهي تبني فوقَ `buildApp`
// (جذرُ النطاق). بلا WASLA_EDGE_ENABLED تُعيدُ جذرَ النطاقِ نفسَهُ بلا مساراتِ حدّ؛ ومُمكَّنةً
// تُسجِّلُ مساراتِ الجلسةِ خلفَ المحدِّدَينِ الإلزاميَّين. الدليلُ edge-composition.test.ts.
void runBotApp(BOT, buildAppWithEdge);
