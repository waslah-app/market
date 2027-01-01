// provision-replay-table.mjs — يُنشئُ جدولَ آثارِ رموزِ الخدمةِ بدورِ المهاجِر (CLM-0911 · يُغلقُ G8).
//
// يُشغَّلُ داخلَ صورةِ Market بعدَ هجراتِ الحزم، من مجلّدِ خدمةٍ تعتمدُ على @wasla/service-auth وpg:
//   cd /app/services/marketplace && node --conditions=wasla-runtime --input-type=module - < /app/scripts/deploy/provision-replay-table.mjs
//
// لماذا: لا هجرةَ تُنشئُ wasla_service_token_replay، ودورُ التشغيلِ wasla_runtime (DML فقط) يُرفَضُ له
// CREATE ولو وُجدَ الجدول — فكلُّ نداءٍ مُصادَقٍ كان سيُجابُ 503 (docs/07-security/runtime-db-privileges/
// SERVICE-AUTH-replay-table.md · LOCAL_HOSTING G8). التعريفُ مصدرٌ واحد: SERVICE_TOKEN_REPLAY_DDL عبرَ
// ensureServiceTokenReplaySchema (مسبارُ قراءةٍ أوّلًا، فتكرارُه لا يفعلُ شيئًا). الجدولُ يملكُه wasla_migrator،
// وDML لدورِ التشغيلِ من ALTER DEFAULT PRIVILEGES في infra/db/roles/least-privilege.sql.
import pg from "pg";
import { ensureServiceTokenReplaySchema, SERVICE_TOKEN_REPLAY_TABLE } from "@wasla/service-auth";

const url = process.env.MIGRATION_DATABASE_URL;
if (!url) {
  console.error("provision-replay-table: MIGRATION_DATABASE_URL غائب");
  process.exit(1);
}
const pool = new pg.Pool({ connectionString: url, max: 1 });
try {
  await ensureServiceTokenReplaySchema({ query: (sql, params) => pool.query(sql, params) });
  const { rows } = await pool.query("SELECT to_regclass($1) IS NOT NULL AS present", [SERVICE_TOKEN_REPLAY_TABLE]);
  if (!rows[0]?.present) throw new Error("الجدولُ غائبٌ بعدَ التهيئة");
  console.log(`provision-replay-table: ${SERVICE_TOKEN_REPLAY_TABLE} جاهز`);
} catch (error) {
  // لا يُطبَعُ الخطأُ كاملًا: قد يحملُ نصُّه عنوانَ القاعدة.
  console.error(`provision-replay-table: فشل (${error?.code ?? error?.name ?? "error"})`);
  process.exitCode = 1;
} finally {
  await pool.end();
}
