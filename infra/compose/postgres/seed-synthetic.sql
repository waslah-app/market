-- بياناتٌ اصطناعيّةٌ لاختبارِ النسخِ والاستعادةِ وحدَه (stack-smoke.sh) — لا تُشغَّلُ على قاعدةٍ حقيقيّة.
\set ON_ERROR_STOP on
insert into store_categories (category_id, slug, depth, label_ar)
values ('11111111-1111-4111-8111-111111111111', 'groceries', 1, 'بقالة') on conflict do nothing;
insert into stores (store_id, owner_public_id, slug, title_ar, category_id)
select gen_random_uuid(), 'WS-' || lpad(g::text, 10, '0'), 'store-' || g, 'متجر ' || g,
       '11111111-1111-4111-8111-111111111111'
from generate_series(1, 200) g;
insert into products (product_id, store_id, sku, title_ar, category_id, price_minor_units, created_by_public_id)
select gen_random_uuid(), s.store_id, 'sku-' || s.slug || '-' || g, 'منتج ' || g, s.category_id, 100 * g, s.owner_public_id
from stores s, generate_series(1, 25) g;
