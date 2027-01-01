#!/usr/bin/env bash
# stack-smoke.sh — يُقلِعُ infra/compose/compose.yaml كاملاً ويقيسُ ما يُدَّعى عنه (CLM-0791).
#
#   WASLA_MARKET_IMAGE=<وسم> bash scripts/local/stack-smoke.sh
#
# يقيس: (1) الهجرةُ بدورِ wasla_migrator تنجحُ للخمسِ، وهوَ مالكُ كلِّ جدول (2) الخدماتُ الثلاثُ
# صحيحةٌ في NODE_ENV=production وmarketplace على postgres (3) الحافّةُ: البادئاتُ النشطةُ تصلُ
# خدمتَها (401 = هويّةُ الخدمةِ مفروضة)، المُجمَّدةُ 404، customers/partners 503، مساراتُ الصحّةِ/الجاهزيّةِ/المقاييسِ غيرُ
# مكشوفةٍ (4) PostgreSQL بلا منفذٍ منشور؛ الأدوارُ الثلاثةُ بلا SUPERUSER/BYPASSRLS؛ wasla_runtime
# يُرفَضُ لهُ CREATE TABLE وTRUNCATE وDISABLE TRIGGER وDROP وDISABLE RLS وsession_replication_role
# ولا يملكُ جدولاً، ويقرأُ ويكتبُ؛ wasla_backup يُرفَضُ لهُ INSERT (5) نسخةٌ مشفَّرةٌ (لا تبدأُ بـPGDMP)
# → استعادةٌ معزولةٌ بالمفتاحِ الخاصِّ ببصمةِ محتوى مطابقة، وتفشلُ بمفتاحٍ آخرَ وبلا مفتاح
# (6) نسخةٌ مُعبَثٌ بها تُرفَض (7) لا كلمةَ مرورٍ في سجلّاتِ الحاويات (8) البياناتُ تبقى بعدَ down/up
# (9) الرحلةُ الذهبيّةُ scripts/deploy/golden-journey.sh عبرَ الحافّة (CLM-0911).
# (10) SIGTERM: كلُّ خدمةٍ تخرجُ 0 عندَ stop قبلَ المهلة (CLM-0911).
# (11) انتظارُ جاهزيّةِ التمرينِ يفشلُ صراحةً عندَ غيابِها (R13-176-F1 · CLM-0921).
# ويُنظِّفُ كلَّ شيءٍ (down -v) عند الخروج.
#
# أسرارُه تُولَّدُ هنا وتموتُ مع التشغيل (ملفّاتٌ لا وسائط)؛ ولا اتّصالَ بأيِّ قاعدةٍ أو خدمةٍ خارجيّة:
# WASLA_CORE_URL يشيرُ إلى https://core.invalid عمداً (لا Core محلّيٌّ في هذا الاختبار).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
L="$ROOT/infra/compose"
read -ra DOCKER <<<"${DOCKER:-docker}"
: "${WASLA_MARKET_IMAGE:?WASLA_MARKET_IMAGE مطلوب}"
PORT_HTTP="${WASLA_EDGE_HTTP_PORT:-18080}"
COMPOSE=("${DOCKER[@]}" compose --project-directory "$L" -f "$L/compose.yaml")
[[ -n "${COMPOSE_OVERRIDE:-}" ]] && COMPOSE+=(-f "$COMPOSE_OVERRIDE")
WORK="$(mktemp -d)"; FAIL=0
ok() { printf '✓ %s\n' "$*"; }
bad() { printf '✗ %s\n' "$*"; FAIL=1; }
# المفاتيحُ في WORK وحدَه، ولا وكيلَ gpg يبقى بعدَ التشغيل.
cleanup() { "${COMPOSE[@]}" --profile backup down -v --remove-orphans >/dev/null 2>&1 || true
  for h in "$WORK/gnupg" "$WORK/other"; do [[ -d "$h" ]] && GNUPGHOME="$h" gpgconf --kill gpg-agent 2>/dev/null; done
  rm -rf "$WORK"; }
trap cleanup EXIT

export WASLA_SECRETS_DIR="$WORK/secrets" WASLA_BACKUP_DIR="$WORK/backups"
export WASLA_MARKET_ENV="$WORK/market.env" WASLA_MIGRATE_ENV="$WORK/migrate.env"
# النسخُ بمستخدمِ المُشغِّلِ (مالكُ الأسرارِ ومجلّدِ النسخ) ومجموعةِ postgres.
export WASLA_BACKUP_USER="$(id -u):70"
export WASLA_EDGE_HTTP_PORT="$PORT_HTTP" WASLA_EDGE_HTTPS_PORT="${WASLA_EDGE_HTTPS_PORT:-18443}" WASLA_SITE_ADDRESS=":80"
mkdir -p "$WASLA_SECRETS_DIR" "$WASLA_BACKUP_DIR"
( umask 027; for s in admin migrator runtime backup; do openssl rand -hex 24 > "$WASLA_SECRETS_DIR/pg_${s}_password"; done )
# زوجُ مفاتيحِ OpenPGP للتمرين: العامُّ في secrets/ (ما على المضيف)، والخاصُّ خارجَه في WORK/offhost.
export GNUPGHOME="$WORK/gnupg"; install -d -m 0700 "$GNUPGHOME" "$WORK/offhost" "$WORK/other"
gpg --batch --quiet --passphrase '' --quick-gen-key 'wasla-backup-smoke' ed25519 cert never
FPR="$(gpg --batch --list-keys --with-colons | awk -F: '/^fpr/{print $10; exit}')"
gpg --batch --quiet --passphrase '' --quick-add-key "$FPR" cv25519 encr never
gpg --batch --armor --export "$FPR" > "$WASLA_SECRETS_DIR/backup_pubkey.asc"
gpg --batch --armor --pinentry-mode loopback --passphrase '' --export-secret-keys "$FPR" > "$WORK/offhost/backup-secret.asc"
# مفتاحٌ آخرُ لا يملكُ النسخة: الاستعادةُ به يجبُ أن تفشل.
GNUPGHOME="$WORK/other" gpg --batch --quiet --passphrase '' --quick-gen-key 'not-the-backup-key' ed25519 cert never
OFPR="$(GNUPGHOME="$WORK/other" gpg --batch --list-keys --with-colons | awk -F: '/^fpr/{print $10; exit}')"
GNUPGHOME="$WORK/other" gpg --batch --quiet --passphrase '' --quick-add-key "$OFPR" cv25519 encr never
GNUPGHOME="$WORK/other" gpg --batch --armor --pinentry-mode loopback --passphrase '' --export-secret-keys "$OFPR" > "$WORK/other/wrong-secret.asc"
chmod 0600 "$WORK/offhost/backup-secret.asc" "$WORK/other/wrong-secret.asc"
unset GNUPGHOME
# uid/gid 70 = مستخدمُ postgres في صورةِ alpine: يقرأُ السرَّ بالمجموعةِ لا بالعالَم.
chgrp 70 "$WASLA_SECRETS_DIR"/* 2>/dev/null || sudo chgrp 70 "$WASLA_SECRETS_DIR"/*
chmod 0640 "$WASLA_SECRETS_DIR"/*
( umask 077
cat > "$WASLA_MARKET_ENV" <<ENV
NODE_ENV=production
DATABASE_URL=postgres://wasla_runtime:$(cat "$WASLA_SECRETS_DIR/pg_runtime_password")@postgres:5432/wasla_market
WASLA_SERVICE_AUTH_KEYS=smoke:active:$(openssl rand -hex 32)
WASLA_SERVICE_AUTH_ACTIVE_KID=smoke
WASLA_CORE_URL=https://core.invalid
WASLA_CORE_ORGANIZATION_ID=00000000-0000-4000-8000-000000000001
WASLA_CORE_SERVICE_TOKEN=$(openssl rand -hex 32)
ENV
cat > "$WASLA_MIGRATE_ENV" <<ENV
NODE_ENV=production
MIGRATION_DATABASE_URL=postgres://wasla_migrator:$(cat "$WASLA_SECRETS_DIR/pg_migrator_password")@postgres:5432/wasla_market
ENV
)

"${COMPOSE[@]}" config -q
if "${COMPOSE[@]}" up -d --wait --wait-timeout 300 edge; then ok "الحزمةُ أقلعَت: postgres → migrate → marketplace/search/delivery (healthy) → edge"
else bad "الإقلاع"; "${COMPOSE[@]}" ps -a; "${COMPOSE[@]}" logs --tail 40; exit 1; fi
code="$("${DOCKER[@]}" inspect "$("${COMPOSE[@]}" ps -aq migrate)" --format '{{.State.ExitCode}}')"
[[ "$code" == 0 ]] && ok "migrate خرجَ بـ0 (الحزمُ الخمسُ بدورِ wasla_migrator)" || bad "migrate خرجَ بـ$code"
# R12-176-02: أمرُ الصحّةِ في docs/14-runbooks/DEPLOY_HOME_SERVER.md يُستخرَجُ حرفيًّا ويُشغَّلُ من infra/compose، فلا ينحرفان.
HC="$(sed -n '/^grep -v .\^#. health-targets.txt/,/^done$/p' "$ROOT/docs/14-runbooks/DEPLOY_HOME_SERVER.md")"
hc="$(cd "$L" && bash -c "$HC" 2>&1 || true)"  # الوثيقةُ تكتبُ docker صريحًا، كما على المضيف
nh="$(grep -c '^healthy ' <<<"$hc" || true)"; nu="$(grep -c '^UNHEALTHY ' <<<"$hc" || true)"
[[ -n "$HC" && "$nh" -ge 3 && "$nu" == 0 ]] && ok "أمرُ الصحّةِ في DEPLOY_HOME_SERVER.md حرفيًّا: $nh مسارًا healthy" || bad "أمرُ الصحّةِ في DEPLOY_HOME_SERVER.md: healthy=$nh UNHEALTHY=$nu"

PSQL=("${COMPOSE[@]}" exec -T postgres psql -U wasla_admin -d wasla_market -tA -v ON_ERROR_STOP=1)
roles="$("${PSQL[@]}" -c "select count(*) || ':' || coalesce(sum(rolsuper::int+rolcreatedb::int+rolcreaterole::int+rolbypassrls::int+rolreplication::int),-1) from pg_roles where rolname in ('wasla_migrator','wasla_runtime','wasla_backup')")"
[[ "$roles" == 3:0 ]] && ok "wasla_migrator/wasla_runtime/wasla_backup بلا SUPERUSER/CREATEDB/CREATEROLE/BYPASSRLS/REPLICATION" || bad "صلاحيّاتُ الأدوار: $roles"
owners="$("${PSQL[@]}" -c "select string_agg(distinct tableowner, ',') from pg_tables where schemaname='public'")"
[[ "$owners" == wasla_migrator ]] && ok "كلُّ جداولِ public يملكُها wasla_migrator (لا دورُ التشغيلِ ولا المشرف)" || bad "ملّاكُ الجداول: $owners"
rt_owned="$("${PSQL[@]}" -c "select count(*) from pg_class c join pg_roles r on r.oid=c.relowner where r.rolname='wasla_runtime'")"
[[ "$rt_owned" == 0 ]] && ok "wasla_runtime لا يملكُ أيَّ علاقة" || bad "wasla_runtime يملكُ $rt_owned علاقة"
# الدخولُ بالمقبسِ المحلّيِّ داخلَ الحاوية (trust محلّيٌّ في الصورة): يقيسُ صلاحيّاتِ الدورِ لا مصادقتَه، وبلا كلمةِ مرور.
AS() { local role="$1"; shift; "${COMPOSE[@]}" exec -T postgres psql -U "$role" -d wasla_market -tA -v ON_ERROR_STOP=1 "$@"; }
T="$("${PSQL[@]}" -c "select tablename from pg_tables where schemaname='public' order by 1 limit 1")"
denied() { local role="$1" stmt="$2" out
  if out="$(AS "$role" -c "$stmt" 2>&1)"; then bad "$role قُبِلَ لهُ: $stmt"
  elif [[ "$out" == *"permission denied"* || "$out" == *"must be owner"* ]]; then ok "$role مرفوضٌ: $stmt"
  else bad "$role: $stmt فشلَ بغيرِ رفضِ صلاحيّة: ${out%%$'\n'*}"; fi; }
denied wasla_runtime "CREATE TABLE wasla_smoke_probe (x int)"
denied wasla_runtime "TRUNCATE $T"
denied wasla_runtime "ALTER TABLE $T DISABLE TRIGGER ALL"
denied wasla_runtime "DROP TABLE $T"
denied wasla_runtime "ALTER TABLE $T DISABLE ROW LEVEL SECURITY"
denied wasla_runtime "SET session_replication_role = replica"
denied wasla_backup "INSERT INTO $T DEFAULT VALUES"
denied wasla_backup "CREATE TABLE wasla_smoke_probe (x int)"
AS wasla_runtime -c "SELECT count(*) FROM $T" >/dev/null && ok "wasla_runtime يقرأُ $T" || bad "wasla_runtime لا يقرأُ $T"
AS wasla_backup -c "SELECT count(*) FROM $T" >/dev/null && ok "wasla_backup يقرأُ $T" || bad "wasla_backup لا يقرأُ $T"
pub="$("${DOCKER[@]}" inspect "$("${COMPOSE[@]}" ps -q postgres)" --format '{{json .NetworkSettings.Ports}}')"
[[ "$pub" != *HostPort* ]] && ok "PostgreSQL بلا منفذٍ منشورٍ على المضيف" || bad "PostgreSQL منشور: $pub"

h="$("${COMPOSE[@]}" exec -T marketplace node -e "fetch('http://127.0.0.1:8080/health').then(r=>r.text()).then(t=>console.log(t))")"
[[ "$h" == *'"mode":"postgres"'* ]] && ok "marketplace /health: $h" || bad "marketplace /health: $h"

EDGE="${EDGE_URL:-http://127.0.0.1:$PORT_HTTP}"
check() { local p="$1" want="$2" got; got="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$EDGE$p")"
  [[ "$got" == "$want" ]] && ok "الحافّة $p → $got" || bad "الحافّة $p → $got (المتوقَّع $want)"; }
for p in /stores /products /categories /search /delivery /store-orders; do check "$p" 401; done
for p in /customers /partners; do check "$p" 503; done
for p in /identity /orders /health /search/health /delivery/health /delivery/ready /partners/ready /metrics; do check "$p" 404; done

"${PSQL[@]}" -q < "$L/postgres/seed-synthetic.sql"
# الرحلةُ الذهبيّةُ نفسُها على كلِّ هدف (CLM-0911): مسارُ قراءةِ search على marketplace عبرَ الحافّة.
if GJ_BASE=http://edge:80 bash "$ROOT/scripts/deploy/golden-journey.sh" "${COMPOSE[@]}" exec -T marketplace
then ok "الرحلةُ الذهبيّةُ عبرَ الحافّة"
else bad "الرحلةُ الذهبيّة"
  # تشخيصٌ عندَ الإخفاقِ فقط: أعلامٌ وأسماءٌ، لا بيانات.
  "${PSQL[@]}" -c "select to_regclass('wasla_service_token_replay') is not null, has_table_privilege('wasla_runtime','wasla_service_token_replay','INSERT,UPDATE,DELETE,SELECT')" || true
  "${COMPOSE[@]}" logs --no-color migrate | grep -E 'migrate:|provision-replay' | cut -c1-300 || true
  "${COMPOSE[@]}" exec -T marketplace sh -c 'cd /app/services/marketplace && node --conditions=wasla-runtime --input-type=module -' <<'JS' || true
// تشخيصٌ: يفتحُ مخزنَ الآثارِ كما تفتحُه الخدمة، ويطبعُ سلسلةَ الخطأِ (اسمٌ ورمزٌ ورسالةٌ مقصوصة)، وإدراجٌ يُتراجَعُ عنه.
import pg from "pg";
const chain = (e) => { const out = []; for (let d = 0; e && d < 6; d++, e = e.cause) out.push(`${e.name ?? "?"}/${e.code ?? "-"}: ${String(e.message ?? "").slice(0, 160)}`); return out.join(" <- "); };
const p = new pg.Pool({ connectionString: process.env.DATABASE_URL, max: 1 });
const c = await p.connect();
try { await c.query("begin"); await c.query("insert into wasla_service_token_replay values ('diag','diag',now())"); console.log("diag insert ok (rolled back)"); }
catch (e) { console.log("diag insert", chain(e)); } finally { await c.query("rollback").catch(() => {}); c.release(); await p.end(); }
try { const m = await import("@wasla/service-auth/replay-store"); const s = await m.createServiceTokenReplayStore(process.env); console.log("diag store open:", s.mode); await s.close(); }
catch (e) { console.log("diag store", chain(e)); }
JS
  "${COMPOSE[@]}" logs --no-color --tail 40 marketplace | cut -c1-400 || true
fi
# البصمةُ بعدَ الرحلة لا قبلَها: الرحلةُ تكتبُ آثارَ الرموزِ المقبولة في wasla_service_token_replay (G10)،
# فبصمةٌ قبلَها تُقارِنُ النسخةَ وdown/up بحالةٍ لم تعُد قائمة.
SRC_FP="$("${PSQL[@]}" < "$L/postgres/fingerprint.sql" | tail -1)"
ok "بصمةُ المصدر: $SRC_FP"
"${COMPOSE[@]}" --profile backup run --rm backup
DUMP="$(ls "$WASLA_BACKUP_DIR"/*.dump.gpg | head -1)"
[[ "$(head -c 5 "$DUMP")" != PGDMP ]] && ok "النسخةُ على المضيفِ مشفَّرةٌ (لا تبدأُ بـPGDMP)" || bad "النسخةُ نصٌّ واضح"
stray="$(ls "$WASLA_BACKUP_DIR" | grep -v -e '\.dump\.gpg$' -e '\.dump\.gpg\.sha256$' || true)"
if [[ -n "$stray" ]]; then bad "ملفٌّ غيرُ مشفَّرٍ في مجلّدِ النسخ"; else ok "مجلّدُ النسخِ: مشفَّرٌ وبصمتُه فقط"; fi
WASLA_BACKUP_SECRET_KEY="$WORK/offhost/backup-secret.asc" EXPECT_FP="$SRC_FP" DOCKER="${DOCKER[*]}" \
  bash "$L/restore-drill.sh" "$DUMP" && ok "استعادةٌ معزولةٌ بالمفتاحِ الخاصِّ مطابقة" || bad "الاستعادةُ المعزولة"
if WASLA_BACKUP_SECRET_KEY="$WORK/other/wrong-secret.asc" DOCKER="${DOCKER[*]}" bash "$L/restore-drill.sh" "$DUMP" >/dev/null 2>&1
then bad "استعادةٌ بمفتاحٍ آخرَ نجحَت"; else ok "استعادةٌ بمفتاحٍ آخرَ فشلَت"; fi
if env -u WASLA_BACKUP_SECRET_KEY DOCKER="${DOCKER[*]}" bash "$L/restore-drill.sh" "$DUMP" >/dev/null 2>&1
then bad "استعادةٌ بلا مفتاحٍ نجحَت"; else ok "استعادةٌ بلا مفتاحٍ فشلَت"; fi

cp "$DUMP" "$WORK/tampered.dump.gpg"; sed "s#$(basename "$DUMP")#tampered.dump.gpg#" "$DUMP.sha256" > "$WORK/tampered.dump.gpg.sha256"
printf 'X' | dd of="$WORK/tampered.dump.gpg" bs=1 seek=4096 conv=notrunc 2>/dev/null
if WASLA_BACKUP_SECRET_KEY="$WORK/offhost/backup-secret.asc" DOCKER="${DOCKER[*]}" bash "$L/restore-drill.sh" "$WORK/tampered.dump.gpg" >/dev/null 2>&1
then bad "نسخةٌ مُعبَثٌ بها قُبِلَت"; else ok "نسخةٌ مُعبَثٌ بها رُفِضَت قبلَ الاستعادة"; fi

# R13-176-F1 (CLM-0921): انتظارُ الجاهزيّةِ يفشلُ صراحةً إن لم تحضُر، ولا يمضي إلى psql.
# غلافٌ لـdocker يُفشِلُ pg_isready وحدَه ويمرّرُ ما سواه كما هو.
NOREADY="$WORK/docker-noready"
{ printf '#!/usr/bin/env bash\n'
  printf 'if [[ "$1" == exec && " $* " == *" pg_isready "* ]]; then exit 2; fi\n'
  printf 'exec %s "$@"\n' "${DOCKER[*]}"; } > "$NOREADY"
chmod +x "$NOREADY"
nr_rc=0; nr_out="$(RESTORE_DRILL_READY_TRIES=3 WASLA_BACKUP_SECRET_KEY="$WORK/offhost/backup-secret.asc" DOCKER="$NOREADY" \
  bash "$L/restore-drill.sh" "$DUMP" 2>&1)" || nr_rc=$?
if ((nr_rc != 0)) && grep -qF 'لم يصبح جاهزاً عبر TCP' <<<"$nr_out" && ! grep -qF 'fingerprint=' <<<"$nr_out"
then ok "غيابُ الجاهزيّةِ يُفشِلُ التمرينَ صراحةً (rc=$nr_rc)"; else bad "غيابُ الجاهزيّةِ لم يُفشِل التمرينَ صراحةً (rc=$nr_rc)"; fi

# لا كلمةَ مرورٍ في سجلّاتِ أيِّ حاوية (التهيئة · migrate · الخدمات · backup).
LOGS="$WORK/compose.log"; "${COMPOSE[@]}" --profile backup logs --no-color > "$LOGS" 2>&1 || true
leak=0; for s in admin migrator runtime backup; do grep -qF -f "$WASLA_SECRETS_DIR/pg_${s}_password" "$LOGS" && leak=1; done
((leak == 0)) && ok "لا كلمةَ مرورِ PostgreSQL في سجلّاتِ الحاويات ($(wc -l < "$LOGS") سطراً)" || bad "كلمةُ مرورٍ في سجلّاتِ الحاويات"

# SIGTERM (CLM-0911 · ADR-083): كلُّ خدمةٍ تُغلِقُ نفسَها بنظامٍ قبلَ مهلةِ الإيقاف — رمزُ الخروجِ 0، لا 137 (SIGKILL).
for svc in marketplace search delivery; do
  cid="$("${COMPOSE[@]}" ps -q "$svc")"
  "${COMPOSE[@]}" stop -t 20 "$svc" >/dev/null
  code="$("${DOCKER[@]}" inspect -f '{{.State.ExitCode}}' "$cid")"
  [[ "$code" == 0 ]] && ok "$svc: SIGTERM ⇒ إيقافٌ نظيف (خروج 0)" || bad "$svc: SIGTERM ⇒ خروج $code"
done

"${COMPOSE[@]}" down >/dev/null
"${COMPOSE[@]}" up -d --wait --wait-timeout 300 edge >/dev/null
AFTER="$("${PSQL[@]}" < "$L/postgres/fingerprint.sql" | tail -1)"
[[ "$AFTER" == "$SRC_FP" ]] && ok "البياناتُ باقيةٌ بعدَ down/up" || bad "بعدَ down/up: $AFTER ≠ $SRC_FP"

exit "$FAIL"
