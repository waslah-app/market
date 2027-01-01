-- بصمةُ المحتوى: عددُ الصفوفِ و md5 لكلِّ جدولٍ (مرتّبٌ بالنصِّ الكامل للصف)
-- الترتيبُ بـCOLLATE "C" (بايتيٌّ): المصدرُ postgres:17-alpine (musl) والاستعادةُ postgres:17 (glibc)،
-- وترتيبُ النصِّ بلغةِ القاعدةِ يختلفُ بينهما فتختلفُ البصمةُ والمحتوى واحد (قِيسَ في CI على bdf3ad09).
do $$ declare r record; n bigint; h text; begin
  create temp table fp(t text, n bigint, h text);
  for r in select tablename from pg_tables where schemaname='public' order by tablename collate "C" loop
    execute format('select count(*), coalesce(md5(string_agg(x::text, ''|'' order by x::text collate "C")),''-'') from %I x', r.tablename) into n, h;
    insert into fp values (r.tablename, n, h);
  end loop; end $$;
select md5(string_agg(t||':'||n||':'||h, ',' order by t collate "C")) as db_fp, sum(n) as rows, count(*) as tables from fp;
