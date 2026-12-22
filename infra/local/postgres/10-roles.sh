#!/bin/sh
# 10-roles.sh — ثلاثةُ أدوارٍ منفصلةٍ ثمَّ infra/db/roles/least-privilege.sql (CLM-0791 · CLM-0779).
#
#   wasla_migrator  مالكُ المخطَّطِ والجداول؛ تستعملُه خدمةُ `migrate` وحدَها (MIGRATION_DATABASE_URL).
#   wasla_runtime   DML فقط: لا CREATE ولا TRUNCATE ولا ملكيّةَ ولا تعطيلَ triggers/RLS (DATABASE_URL).
#   wasla_backup    قراءةٌ فقط (pg_read_all_data) لـpg_dump؛ لا كتابةَ ولا DDL.
#
# يُنفَّذُ مرّةً عندَ تهيئةِ مجلّدِ بياناتٍ فارغٍ (docker-entrypoint-initdb.d) بالمشرف.
# كلماتُ المرورِ لا تمرُّ في وسيطِ أيِّ عمليّةٍ ولا في سجلّ: psql يقرؤها من ملفِّ السرِّ
# بـ`\set … \`cat "$FILE"\`` (الوسيطُ مسارُ الملفِّ لا قيمتُه)، والجلسةُ تُطفئُ تسجيلَ
# العباراتِ ورسائلَ الخطأِ الحاملةِ لنصِّ العبارة قبلَ أيِّ CREATE ROLE.
set -eu
for v in WASLA_MIGRATOR_PASSWORD_FILE WASLA_RUNTIME_PASSWORD_FILE WASLA_BACKUP_PASSWORD_FILE; do
  eval "f=\${$v:?$v مطلوب}"
  [ -s "$f" ] || { echo "10-roles: ملفُّ السرِّ $v فارغٌ أو غائب" >&2; exit 1; }
done
psql -v ON_ERROR_STOP=1 -q -v lp="${WASLA_LEAST_PRIVILEGE_SQL:-/wasla/least-privilege.sql}" --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<'SQL'
SET log_statement = 'none';
SET log_min_error_statement = 'panic';
SET log_min_duration_statement = -1;
\set migrator_pw `cat "$WASLA_MIGRATOR_PASSWORD_FILE"`
\set runtime_pw `cat "$WASLA_RUNTIME_PASSWORD_FILE"`
\set backup_pw `cat "$WASLA_BACKUP_PASSWORD_FILE"`
CREATE ROLE wasla_migrator LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 4 PASSWORD :'migrator_pw';
CREATE ROLE wasla_runtime LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT
  CONNECTION LIMIT 40 PASSWORD :'runtime_pw';
CREATE ROLE wasla_backup LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT
  CONNECTION LIMIT 2 PASSWORD :'backup_pw';
\unset migrator_pw
\unset runtime_pw
\unset backup_pw
RESET log_min_error_statement;
\i :lp
-- least-privilege.sql يسحبُ CONNECT من PUBLIC؛ دورُ النسخِ يدخلُ ويقرأُ فقط.
GRANT pg_read_all_data TO wasla_backup;
DO $$ BEGIN EXECUTE format('GRANT CONNECT ON DATABASE %I TO wasla_backup', current_database()); END $$;
SQL
