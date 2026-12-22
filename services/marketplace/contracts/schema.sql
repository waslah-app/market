-- WASLA Marketplace Service — Data Contract (PostgreSQL DDL)
-- Phase 11 — Marketplace Foundation (أساسُ السوق: متجرٌ ومنتجٌ وطلبُ مراجعة)
--
-- المبدأ الجوهري (ADR-016):
--   - **القرارُ يُخزَّن والحالةُ تُشتقّ** (القرار 1 · وسابقتُه ADR-015 القرار 2): `store_reviews`
--     و`product_reviews` دفتران لا يُعدَّلان (append-only) لكلِّ قرارٍ اتُّخذ — طلبِ مراجعةٍ أو
--     اعتمادٍ أو رفضٍ أو إيقافٍ أو إعادةٍ — و`stores.state` و`products.moderation_state` صفّان
--     **مُتحقِّقان** يُعاد بناؤهما من الدفترَين وحدَهما. حذفُ عمودَي الحالةِ يجب أن يكون عملاً
--     **بلا خسارة**. النسخةُ الخاطئةُ الأرخص: `UPDATE stores SET state = 'approved'` بلا دفترٍ
--     تحته — فيصير سؤالُ «مَن اعتمد هذا المتجرَ ومتى وعلى أيِّ أساس؟» بلا جواب، وهو أوّلُ
--     سؤالٍ يُسأل يومَ يشتكي مشترٍ من متجرٍ ما كان يجب أن يُعتمَد.
--   - **الاعتمادُ قرارُ إنسانٍ لا اشتقاقُ زمن** (القرار 2): بخلاف الاشتراكِ الذي تُحرّكه نبضةٌ،
--     لا شيءَ هنا يعتمد متجراً بمرور الوقت. ولذلك **لا `tick`** ولا عمودَ «يُعتمَد تلقائياً
--     بعد كذا يوماً». النسخةُ الخاطئةُ الأرخص: اعتمادٌ تلقائيٌّ «لتسريعِ الإطلاق» — فيصير
--     غيابُ المُراجعِ إباحةً، وهي أسوأُ صيغةٍ للإباحة: لا أحدَ قرّرها ولا أحدَ يملكها.
--   - **الظهورُ مُشتَقٌّ لا مُخزَّن** (القرار 3): لا عمودَ `is_visible` ولا `is_public` في أيِّ
--     جدول. ظهورُ منتجٍ اقترانُ أربعةِ شروطٍ (المتجرُ `approved` · المنتجُ `published` ·
--     اعتدالُه `approved` · كميّتُه > 0) تُقرأ كلُّها من صفوفٍ قائمة. النسخةُ الخاطئةُ الأرخص:
--     راية ظهورٍ تُحدَّث في كلِّ مسار — فينسى مسارٌ واحدٌ تحديثَها فيبقى منتجُ متجرٍ مُوقَفٍ
--     ظاهراً للمشترين، وهو عيبٌ لا يُكتشَف إلّا بشكوى.
--   - **رقمٌ واحدٌ للسعرِ ولا مالَ يتحرّك** (القرار 4 · وحدُّ ADR-015 القرار 6 قائم):
--     `price_minor_units` عددٌ **صحيحٌ** بأصغرِ وحدةٍ (هللة) و`currency_code` مُقيَّدٌ بـ`SAR`
--     وحدَها. وهو **بيانُ كتالوجٍ لا معاملة**: لا ضريبةَ ولا خصمَ ولا عمولةَ ولا فاتورةَ ولا
--     إجماليَّ ولا تحصيلَ ولا تسويةَ في أيِّ عمودٍ هنا — **وحارسٌ سالبٌ يُثبت غيابَها**، والمالُ
--     المتحرّكُ ملكُ Phase 13 (طلباتُ المتاجر) و Phase 17 (الفوترةُ ورسومُ المتاجر). ولا نوعَ
--     فاصلةٍ عائمةٍ ولا `NUMERIC`: سعرٌ بفاصلةٍ ثنائيّةٍ يُنتج هللةً ضائعةً لا يُحاسَب عليها أحد.
--   - **المخزونُ دفترٌ أيضاً، والحجزُ ليس هنا** (القرار 5): `product_inventory.quantity_on_hand`
--     صفٌّ مُتحقِّقٌ من `inventory_adjustments` (دفترٌ لا يُعدَّل بفروقٍ مُسمّاةِ السبب)، و**لا
--     عمودَ محجوزٍ ولا مُتاحٍ**: الحجزُ عمليّةُ طلبٍ يملكها Phase 13، ولو أُعلن هنا عمودُ
--     `quantity_reserved` لأصبح لدينا نصفُ نظامِ حجزٍ بلا مَن يُنقصه، فيتسرّب مخزونٌ ولا
--     يُعرَف أين ذهب.
--   - **الملكيّةُ مرجعٌ عامٌّ لا مفتاحٌ أجنبيّ** (القرار 6 · ADR-001): المالكُ والموظّفُ
--     والمُراجعُ مراجعُ opaque بصيغة `WS-##########`. لا `REFERENCES identity_*` ولا
--     `REFERENCES drivers` ولا `REFERENCES customers` — السوقُ يُنشَأ **من هويّةٍ قائمة** ولا
--     ينسخها ولا يستعلمها بمفتاحٍ عابرٍ للحدّ.
--   - **العنوانُ اللطيف (slug) مفتاحُ الرابطِ العميق، ولا يُخزَّن رابطٌ** (القرار 7):
--     `stores.slug` فريدٌ **بلا حساسيّةٍ للحالة** وثابتٌ بعد أوّلِ اعتماد، والروابطُ
--     (الويبُ و`startapp`) **تُبنى** من القالب في حزمةِ العقد. النسخةُ الخاطئةُ الأرخص: عمودُ
--     `deep_link` مُخزَّنٌ — فيصير تغييرُ نطاقٍ واحدٍ مُهاجرةً على كلِّ صفٍّ، وتبقى صفوفٌ قديمةٌ
--     تحمل رابطاً ميّتاً لا يعرف أحدٌ أنّه ميّت.
--   - **الأدوارُ قائمةٌ مغلقةٌ ومالكٌ واحدٌ لا يُزال** (القرار 8): `owner · manager · staff`،
--     و`ux_store_staff_single_owner` يمنع مالكاً ثانياً، ولا يُحذف صفٌّ أبداً — الإزالةُ
--     `removed_at`. فسؤالُ «مَن كان يملك صلاحيّةَ النشرِ في رمضان؟» يبقى مُجاباً.
--   - **لا حذفَ صلبٌ ولا بحثٌ هنا** (القرار 9): لا `DELETE` في أيِّ مسار — النهايةُ
--     `archived`. ولا فهرسَ بحثٍ ولا `tsvector` ولا وسومَ حرّة: البحثُ طورٌ لاحقٌ يملكه
--     Phase 12، وفهرسٌ نصفُ مبنيٍّ هنا كان سيصير مصدرَ حقيقةٍ ثانياً لا يُصان.
--
-- المصدر: PostgreSQL (source of truth). Domain Events عبر Outbox من البداية.
-- الترقيم: أي ترحيل (migration) يجب أن يكون عكوساً (reversible) وموثّقاً في TASK_LOG.

BEGIN;

-- ─────────────────────────────────────────────────────────────────────
-- 1) store_categories — تصنيفٌ مبذورٌ بعمقِ مستويَين، لا شجرةٌ يبنيها المستخدم
--    ولمَ لا تصنيفٌ حرٌّ يكتبه صاحبُ المتجر؟ لأنّ الطورَ 12 يبحث بالتصنيف، والبحثُ في
--    حقلٍ حرٍّ بحثٌ في أخطاءِ الإملاء: «الكترونيات» و«إلكترونيات» و«electronics» ثلاثةُ
--    تصنيفاتٍ لمعنى واحد. والعمقُ مستويان بقصد: شجرةٌ بلا حدٍّ تحتاج استعلاماً تكراريّاً
--    في كلِّ صفحةٍ، ثمّ تُنتج فرعاً بعمقِ سبعةٍ لا يجده أحد.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS store_categories (
    category_id             UUID        PRIMARY KEY,
    slug                    TEXT        NOT NULL CHECK (slug ~ '^[a-z][a-z0-9-]{1,47}$'),

    -- المستوى مُعلَنٌ عموداً لا مُستنتَجاً بالتسلسل: استعلامُ «كلُّ الجذور» يجب أن يكون
    -- شرطاً واحداً لا استعلاماً تكراريّاً، والقيدُ أدناه يربطه بوجودِ الأب أو غيابه.
    depth                   SMALLINT    NOT NULL CHECK (depth IN (1, 2)),
    parent_category_id      UUID,

    -- ثلاثةُ عناوينَ لا حقلٌ واحدٌ يُترجَم لاحقاً (ADR-006): العربيّةُ إلزاميّةٌ لأنّ السوقَ
    -- سعوديٌّ أوّلاً، والإنجليزيّةُ والأرديّةُ اختياريّتان لأنّ غيابَ ترجمةٍ حقيقةٌ تُقرأ
    -- لا فراغٌ يُملأ بالعربيّةِ صمتاً فيظنّ المستهلكُ أنّه تُرجم.
    label_ar                TEXT        NOT NULL CHECK (char_length(label_ar) BETWEEN 2 AND 64),
    label_en                TEXT        CHECK (label_en IS NULL OR char_length(label_en) BETWEEN 2 AND 64),
    label_ur                TEXT        CHECK (label_ur IS NULL OR char_length(label_ur) BETWEEN 2 AND 64),

    -- الترتيبُ بيانٌ لا رأيُ واجهة: لو رتّبت كلُّ واجهةٍ بنفسها لاختلف ترتيبُ التصنيفات
    -- بين البوتِ والويبِ، فيشكو صاحبُ متجرٍ أنّ تصنيفَه «اختفى» وهو في مكانه.
    sort_order              SMALLINT    NOT NULL DEFAULT 0 CHECK (sort_order BETWEEN 0 AND 999),

    -- التعطيلُ لا الحذف: تصنيفٌ عُطِّل تبقى منتجاتُه مقروءةً ولا تُقبل منتجاتٌ جديدةٌ فيه
    -- (`STORE_CATEGORY_INACTIVE`). حذفُه كان سيترك منتجاتٍ بلا تصنيفٍ لا تظهر ولا تُشرَح.
    is_active               BOOLEAN     NOT NULL DEFAULT TRUE,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT ux_store_categories_slug UNIQUE (slug),
    CONSTRAINT fk_store_categories_parent
        FOREIGN KEY (parent_category_id) REFERENCES store_categories (category_id),

    -- جذرٌ بلا أبٍ وفرعٌ بأبٍ: قيدٌ واحدٌ يمنع «جذراً له أب» و«فرعاً بلا أب» معاً، فلا
    -- يحتاج الكودُ أن يتذكّر أيَّهما يفحص. والعمقُ 2 يعني أنّ أبَ الفرعِ جذرٌ بالضرورة.
    CONSTRAINT ck_store_categories_depth_parent
        CHECK ((depth = 1 AND parent_category_id IS NULL) OR (depth = 2 AND parent_category_id IS NOT NULL))
);

-- ─────────────────────────────────────────────────────────────────────
-- 2) stores — المتجرُ، وحالتُه صفٌّ مُتحقِّقٌ من دفترِ المراجعات
--    `state_sequence` يقيم هنا لا في الدفتر وحده لأنّ المستهلكَ يقرأ المتجرَ لا الدفتر،
--    ومستهلكٌ يرى حالةً بلا تسلسلٍ لا يعرف إن كانت أحدثَ ممّا عنده (التسليمُ at-least-once).
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS stores (
    store_id                UUID        PRIMARY KEY,

    -- مرجعُ المالك العلنيُّ (ADR-001). لا مفتاحَ أجنبيّاً إلى الهويّة: هذه الخدمةُ تصدّق
    -- المرجعَ ولا تملكه، ومَن أراد ملفَّ المالكِ سأل خدمةَ الهويّة.
    owner_public_id         TEXT        NOT NULL CHECK (owner_public_id ~ '^WS-[0-9]{10}$'),

    -- هويّةُ المالك في CORE (D-STORE-IDENTITY، 2026-12-09): المتجرُ كيانٌ تجاريٌّ يملكه
    -- Market، لكنّ **الهويّةَ ملكُ CORE** ولا هويّةَ موازيةً للمتجر. العمودُ مرجعٌ لا نسخة:
    -- لا اسمَ ولا بريدَ ولا رمزَ هنا، والقيمةُ تُتحقَّق من CORE عند الربط (وجوداً وحالةً)
    -- قبل أن تُكتب. `NULL` تعني «متجرٌ لم يُربط بعد» — وهي حالةٌ مشروعةٌ أثناء الترحيل لا
    -- خطأ؛ ويُمنع الإطلاقُ العلنيُّ لمتجرٍ بلا مالكٍ في CORE بقرار المالك لا بقيدِ جدول.
    core_owner_identity_id  UUID,

    -- العنوانُ اللطيف: مفتاحُ الرابطِ العميقِ ومُعرِّفُ المتجرِ في كلِّ مسارٍ علنيّ.
    -- محفوظٌ **بحرفِه** ومُقيَّدٌ بحروفٍ صغيرةٍ كي لا يوجد `Wasla-Store` و`wasla-store` معاً:
    -- رابطان يُقرآن سواءً في رسالةٍ صوتيّةٍ ويؤدّيان إلى متجرَين مختلفَين هو بابُ انتحال.
    slug                    TEXT        NOT NULL CHECK (slug ~ '^[a-z][a-z0-9-]{2,47}$'),

    title_ar                TEXT        NOT NULL CHECK (char_length(title_ar) BETWEEN 2 AND 80),
    title_en                TEXT        CHECK (title_en IS NULL OR char_length(title_en) BETWEEN 2 AND 80),
    title_ur                TEXT        CHECK (title_ur IS NULL OR char_length(title_ur) BETWEEN 2 AND 80),

    -- نصُّ الوصفِ يقيم في المورد **ولا يسافر في أيِّ حدث** (القرار 10): مستهلكُ الأحداثِ
    -- يبني ترتيباً أو فهرساً أو إشعاراً، ولا واحدَ منها يحتاج نصّاً حرّاً؛ ونصٌّ حرٌّ في
    -- حمولةٍ يُنسخ في سبعةِ مخازنَ ثمّ يُطلب حذفُه من مكانٍ واحد.
    description_ar          TEXT        CHECK (description_ar IS NULL OR char_length(description_ar) <= 2000),

    category_id             UUID        NOT NULL,

    -- الحالةُ صفٌّ مُتحقِّقٌ (القرار 1). القائمةُ مغلقةٌ ومطابقةٌ حرفيّاً لثابتِ الحزمة،
    -- و`archived` نهايةٌ لا رجوعَ منها: متجرٌ يعود من الأرشيفِ يعود بتاريخٍ لا أحدَ راجعه.
    state                   TEXT        NOT NULL DEFAULT 'draft'
        CHECK (state IN ('draft', 'pending_review', 'approved', 'rejected', 'suspended', 'archived')),
    state_sequence          INTEGER     NOT NULL DEFAULT 1 CHECK (state_sequence >= 1),

    -- زمنُ أوّلِ اعتمادٍ: بعده يُقفَل `slug` (القرار 7). ولمَ أوّلُ اعتمادٍ لا آخرُه؟ لأنّ
    -- الرابطَ يُنشَر بعد الاعتمادِ الأوّل، وما نُشِر لا يُسحب بإيقافٍ ثمّ إعادة.
    first_approved_at       TIMESTAMPTZ,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT now(),

    -- `LOWER(slug)` لا `slug` وحدَه: القيدُ على النصِّ يسمح بفرقِ حالةٍ يُقرأ سواءً.
    CONSTRAINT fk_stores_category FOREIGN KEY (category_id) REFERENCES store_categories (category_id),

    -- متجرٌ نشطٌ واحدٌ لكلِّ مالكٍ في نطاقِ الإطلاق (`STORE_OWNER_LIMIT_REACHED`)، والأرشيفُ
    -- لا يُحجز الاسم. ولمَ حدٌّ أصلاً؟ لأنّ مالكاً بعشرةِ متاجرَ في أوّلِ أسبوعٍ إشارةُ
    -- إغراقٍ لا نموّ، ورفعُ الحدِّ قرارٌ يُتخذ برقمٍ مقروءٍ لا بغيابِ قيد.
    CONSTRAINT ck_stores_first_approved_state
        CHECK (first_approved_at IS NULL OR state <> 'draft')
);

CREATE UNIQUE INDEX IF NOT EXISTS ux_stores_slug_lower ON stores (LOWER(slug));
CREATE UNIQUE INDEX IF NOT EXISTS ux_stores_owner_active
    ON stores (owner_public_id) WHERE state <> 'archived';
CREATE INDEX IF NOT EXISTS ix_stores_state_category ON stores (state, category_id);
-- D-STORE-IDENTITY: قراءةُ المتاجرِ بمالكِها في CORE (سؤالُ «ما متاجرُ هذا المالك؟»).
-- CLM-0765 · D6: إنشاءُ جدولِ المتاجرِ الشرطيُّ أعلاه يتخطّى قاعدةً أقدمَ من CLM-0731
-- فلا يُضافُ العمود، ثمّ يسقطُ الفهرسُ بـ«column does not exist». الإضافةُ صريحةٌ
-- وغيرُ مُدمِّرة (عمودٌ قابلٌ للفراغ بلا افتراض) — مطابقةٌ لـdrizzle/0004.
ALTER TABLE stores ADD COLUMN IF NOT EXISTS core_owner_identity_id UUID;
CREATE INDEX IF NOT EXISTS ix_stores_core_owner ON stores (core_owner_identity_id);

-- ─────────────────────────────────────────────────────────────────────
-- 3) store_reviews — دفترُ قراراتِ المتجر، لا يُعدَّل ولا يُحذف
--    كلُّ صفٍّ يحمل **مَن قرّر ولماذا وفي أيِّ تسلسل**. والسببُ رمزٌ من قائمةٍ مغلقةٍ لا
--    نصٌّ حرّ: «غيرُ مطابق» بالعربيّةِ ثلاثُ صيغٍ لا تُعَدّ ولا تُترجَم ولا تُشتكى منها.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS store_reviews (
    review_id               UUID        PRIMARY KEY,
    store_id                UUID        NOT NULL,

    -- القرارُ لا الحالة: `review_requested` قرارُ صاحبِ المتجر، والبقيّةُ قراراتُ مُراجع.
    -- والفرقُ بين القرارِ والحالةِ مقصودٌ: الحالةُ تُشتقّ من آخرِ قرارٍ، فلو سمّينا العمودَ
    -- `state` لصار الدفترُ نسخةً ثانيةً من عمودِ الحالةِ لا سبباً له.
    decision                TEXT        NOT NULL
        CHECK (decision IN ('review_requested', 'approved', 'rejected', 'suspended', 'reinstated', 'archived')),

    -- سببُ الرفضِ أو الإيقافِ: إلزاميٌّ لهما، ممنوعٌ لغيرهما (القيدُ أدناه). رفضٌ بلا سببٍ
    -- يُعيد صاحبَ المتجرِ إلى التخمين، ثمّ يُعيد الطلبَ كما هو فيُرفض ثانيةً.
    reason_code             TEXT
        CHECK (reason_code IS NULL OR reason_code IN (
            'incomplete_profile', 'prohibited_category', 'duplicate_store',
            'misleading_title', 'unverified_owner', 'policy_violation', 'owner_request'
        )),

    actor_type              TEXT        NOT NULL CHECK (actor_type IN ('owner', 'moderator', 'system')),

    -- مرجعُ الفاعلِ العلنيّ. `NULL` **فقط** لفاعلِ النظام، والقيدُ يمنع قراراً بشريّاً
    -- بلا فاعلٍ مُسمّى: قرارُ اعتمادٍ بلا صاحبٍ قرارٌ لا يُسأل عنه أحد.
    actor_public_id         TEXT        CHECK (actor_public_id IS NULL OR actor_public_id ~ '^WS-[0-9]{10}$'),

    from_state              TEXT        CHECK (from_state IS NULL OR from_state IN ('draft', 'pending_review', 'approved', 'rejected', 'suspended', 'archived')),
    to_state                TEXT        NOT NULL CHECK (to_state IN ('draft', 'pending_review', 'approved', 'rejected', 'suspended', 'archived')),
    state_sequence          INTEGER     NOT NULL CHECK (state_sequence >= 1),
    decided_at              TIMESTAMPTZ NOT NULL,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT fk_store_reviews_store FOREIGN KEY (store_id) REFERENCES stores (store_id),
    CONSTRAINT ux_store_reviews_sequence UNIQUE (store_id, state_sequence),
    CONSTRAINT ck_store_reviews_reason_required
        CHECK ((decision IN ('rejected', 'suspended') AND reason_code IS NOT NULL)
            OR (decision NOT IN ('rejected', 'suspended') AND (decision = 'archived' OR reason_code IS NULL))),
    CONSTRAINT ck_store_reviews_actor
        CHECK ((actor_type = 'system' AND actor_public_id IS NULL) OR (actor_type <> 'system' AND actor_public_id IS NOT NULL))
);

CREATE INDEX IF NOT EXISTS ix_store_reviews_store_seq ON store_reviews (store_id, state_sequence DESC);

-- ─────────────────────────────────────────────────────────────────────
-- 4) store_staff — الأدوارُ، ولا صفَّ يُحذف
--    الإزالةُ `removed_at` لا `DELETE`: لو حُذف الصفُّ لصار «مَن نشر هذا المنتجَ؟» سؤالاً
--    بلا جوابٍ بعد أن يترك الموظّفُ المتجر — وهو أوّلُ سؤالٍ في أيِّ نزاعِ اعتدال.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS store_staff (
    staff_id                UUID        PRIMARY KEY,
    store_id                UUID        NOT NULL,
    member_public_id        TEXT        NOT NULL CHECK (member_public_id ~ '^WS-[0-9]{10}$'),

    -- ثلاثةُ أدوارٍ ومصفوفةُ صلاحيّاتِها مُعلَنةٌ في حزمةِ العقد لا مُستنتَجةً من `if`:
    -- المالكُ يملك كلَّ شيءٍ في متجره، والمديرُ ينشر ويعدّل المخزونَ ولا يطلب مراجعةً،
    -- والموظّفُ يعدّل المخزونَ وحدَه. ولا دورَ يعتمد متجراً: الاعتدالُ سلطةٌ من خارجِ المتجر.
    role                    TEXT        NOT NULL CHECK (role IN ('owner', 'manager', 'staff')),
    added_by_public_id      TEXT        NOT NULL CHECK (added_by_public_id ~ '^WS-[0-9]{10}$'),
    added_at                TIMESTAMPTZ NOT NULL,
    removed_at              TIMESTAMPTZ,
    removed_by_public_id    TEXT        CHECK (removed_by_public_id ~ '^WS-[0-9]{10}$'),

    CONSTRAINT fk_store_staff_store FOREIGN KEY (store_id) REFERENCES stores (store_id),
    CONSTRAINT ck_store_staff_removed_pair
        CHECK ((removed_at IS NULL AND removed_by_public_id IS NULL) OR (removed_at IS NOT NULL AND removed_by_public_id IS NOT NULL)),
    CONSTRAINT ck_store_staff_removed_after_added CHECK (removed_at IS NULL OR removed_at >= added_at)
);

-- عضويّةٌ نشطةٌ واحدةٌ لكلِّ شخصٍ في متجر، ومالكٌ نشطٌ واحدٌ لكلِّ متجر. القيدان جزئيّان
-- (`WHERE removed_at IS NULL`) كي يبقى التاريخُ كاملاً ولا يمنع صفٌّ مُزالٌ عودةَ الشخص.
CREATE UNIQUE INDEX IF NOT EXISTS ux_store_staff_active_member
    ON store_staff (store_id, member_public_id) WHERE removed_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_store_staff_single_owner
    ON store_staff (store_id) WHERE role = 'owner' AND removed_at IS NULL;

-- ─────────────────────────────────────────────────────────────────────
-- 5) products — المنتجُ: حالةُ نشرٍ يملكها المتجر، وحالةُ اعتدالٍ يملكها المُراجع
--    عمودان لا عمودٌ واحدٌ بقصد: «مسودّةٌ» قرارُ صاحبِ المتجر و«مرفوضٌ» قرارُ المُراجع،
--    وخلطُهما في عمودٍ واحدٍ يجعل ردَّ منتجٍ مرفوضٍ إلى المسودّةِ محواً لقرارِ الاعتدال.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS products (
    product_id              UUID        PRIMARY KEY,
    store_id                UUID        NOT NULL,

    -- رمزُ الصنفِ كما يكتبه المتجرُ: فريدٌ **داخلَ المتجر** لا في السوقِ كلِّه. توحيدُه
    -- عالميّاً كان سيمنع متجرَين من استعمالِ `A-1`، وهو منعٌ لا يخدم أحداً.
    sku                     TEXT        NOT NULL CHECK (sku ~ '^[A-Za-z0-9][A-Za-z0-9._-]{1,39}$'),
    title_ar                TEXT        NOT NULL CHECK (char_length(title_ar) BETWEEN 2 AND 120),
    title_en                TEXT        CHECK (title_en IS NULL OR char_length(title_en) BETWEEN 2 AND 120),
    title_ur                TEXT        CHECK (title_ur IS NULL OR char_length(title_ur) BETWEEN 2 AND 120),
    description_ar          TEXT        CHECK (description_ar IS NULL OR char_length(description_ar) <= 4000),

    -- التصنيفُ **ورقةٌ** (`depth = 2`) لا جذرٌ (`PRODUCT_CATEGORY_NOT_LEAF`): منتجٌ في الجذرِ
    -- يجعل «إلكترونيّات» سلّةَ كلِّ ما لم يُصنَّف، ثمّ لا يفيد البحثُ في الطور 12 بشيء.
    category_id             UUID        NOT NULL,

    -- السعرُ: عددٌ صحيحٌ بالهللةِ (القرار 4). صفرٌ ممنوعٌ لأنّ «مجّاناً» في كتالوجٍ يُقرأ
    -- خطأً في السعرِ لا عرضاً، والعرضُ المجّانيُّ قرارُ تسويقٍ يملكه طورٌ لاحق.
    price_minor_units       INTEGER     NOT NULL CHECK (price_minor_units BETWEEN 1 AND 100000000),

    -- عملةٌ واحدةٌ مُقيَّدةٌ لا حقلٌ حرٌّ بثلاثةِ أحرف: سوقُ الإطلاقِ سعوديٌّ، وعملةٌ ثانيةٌ
    -- تحتاج سعرَ صرفٍ ومصدرَه ولحظتَه — وذاك قرارٌ لا يُتخذ بعمودٍ يقبل أيَّ ثلاثةِ أحرف.
    currency_code           TEXT        NOT NULL DEFAULT 'SAR' CHECK (currency_code = 'SAR'),

    state                   TEXT        NOT NULL DEFAULT 'draft' CHECK (state IN ('draft', 'published', 'archived')),
    moderation_state        TEXT        NOT NULL DEFAULT 'pending' CHECK (moderation_state IN ('pending', 'approved', 'rejected')),
    moderation_sequence     INTEGER     NOT NULL DEFAULT 1 CHECK (moderation_sequence >= 1),

    created_by_public_id    TEXT        NOT NULL CHECK (created_by_public_id ~ '^WS-[0-9]{10}$'),
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT fk_products_store FOREIGN KEY (store_id) REFERENCES stores (store_id),
    CONSTRAINT fk_products_category FOREIGN KEY (category_id) REFERENCES store_categories (category_id),
    CONSTRAINT ux_products_store_sku UNIQUE (store_id, sku),

    -- منتجٌ منشورٌ لا يكون اعتدالُه مُعلَّقاً أو مرفوضاً: القيدُ يجعل هذا **مستحيلاً في
    -- القاعدة** لا مرجوّاً في الكود، فمسارٌ ينسى الفحصَ يفشل عند الكتابةِ لا عند الشكوى.
    CONSTRAINT ck_products_published_moderated
        CHECK (state <> 'published' OR moderation_state = 'approved')
);

CREATE INDEX IF NOT EXISTS ix_products_store_state ON products (store_id, state);
CREATE INDEX IF NOT EXISTS ix_products_category_state ON products (category_id, state, moderation_state);

-- ─────────────────────────────────────────────────────────────────────
-- 6) product_reviews — دفترُ قراراتِ اعتدالِ المنتج
--    نفسُ شكلِ `store_reviews` بقصد: مُراجعٌ واحدٌ يقرأ الاثنين، وشكلان مختلفان لمعنى
--    واحدٍ يجعلان كلَّ لوحةٍ وكلَّ تقريرِ اعتدالٍ يُكتب مرّتَين.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS product_reviews (
    review_id               UUID        PRIMARY KEY,
    product_id              UUID        NOT NULL,
    decision                TEXT        NOT NULL CHECK (decision IN ('approved', 'rejected')),
    reason_code             TEXT
        CHECK (reason_code IS NULL OR reason_code IN (
            'prohibited_item', 'misleading_title', 'wrong_category', 'price_implausible', 'duplicate_listing', 'policy_violation'
        )),
    actor_type              TEXT        NOT NULL CHECK (actor_type IN ('moderator', 'system')),
    actor_public_id         TEXT        CHECK (actor_public_id IS NULL OR actor_public_id ~ '^WS-[0-9]{10}$'),
    from_state              TEXT        CHECK (from_state IS NULL OR from_state IN ('pending', 'approved', 'rejected')),
    to_state                TEXT        NOT NULL CHECK (to_state IN ('pending', 'approved', 'rejected')),
    moderation_sequence     INTEGER     NOT NULL CHECK (moderation_sequence >= 1),
    decided_at              TIMESTAMPTZ NOT NULL,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT fk_product_reviews_product FOREIGN KEY (product_id) REFERENCES products (product_id),
    CONSTRAINT ux_product_reviews_sequence UNIQUE (product_id, moderation_sequence),
    CONSTRAINT ck_product_reviews_reason_required
        CHECK ((decision = 'rejected' AND reason_code IS NOT NULL) OR (decision <> 'rejected' AND reason_code IS NULL)),
    CONSTRAINT ck_product_reviews_actor
        CHECK ((actor_type = 'system' AND actor_public_id IS NULL) OR (actor_type <> 'system' AND actor_public_id IS NOT NULL))
);

-- ─────────────────────────────────────────────────────────────────────
-- 7) inventory_adjustments — دفترُ المخزون: فروقٌ مُسمّاةُ السبب، لا كميّةٌ تُكتب
--    ولمَ فرقٌ لا كميّةٌ نهائيّة؟ لأنّ «صارت 7» لا تُخبر إن كانت 12 نقصت خمساً أو 3 زادت
--    أربعاً، وكتابتان متوازيتان تُنتجان آخرَ كاتبٍ يفوز — وهو أسوأُ ما يمكن أن يحدث لمخزون.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS inventory_adjustments (
    adjustment_id           UUID        PRIMARY KEY,
    product_id              UUID        NOT NULL,

    -- الفرقُ موجبٌ أو سالبٌ ولا يكون صفراً: صفٌّ بفرقِ صفرٍ يقول إنّ شيئاً حدث ولم يحدث.
    quantity_delta          INTEGER     NOT NULL CHECK (quantity_delta <> 0 AND quantity_delta BETWEEN -1000000 AND 1000000),

    -- الكميّةُ بعد الفرقِ محفوظةٌ في الصفِّ لا محسوبةً عند القراءة: دفترٌ بلا رصيدٍ لاحقٍ
    -- يحتاج جمعَ كلِّ التاريخِ لتفسيرِ صفٍّ واحد، وحارسُ الانحرافِ يقارن الرصيدَين فيمسك
    -- أيَّ كتابةٍ خارجَ الدفتر.
    quantity_after          INTEGER     NOT NULL CHECK (quantity_after >= 0),
    reason_code             TEXT        NOT NULL
        CHECK (reason_code IN ('initial_stock', 'restock', 'correction', 'shrinkage', 'archive_zeroed', 'reservation', 'reservation_release')),
    actor_public_id         TEXT        NOT NULL CHECK (actor_public_id ~ '^WS-[0-9]{10}$' OR actor_public_id ~ '^system:[a-z_]+$'),
    adjustment_sequence     INTEGER     NOT NULL CHECK (adjustment_sequence >= 1),
    occurred_at             TIMESTAMPTZ NOT NULL,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT fk_inventory_adjustments_product FOREIGN KEY (product_id) REFERENCES products (product_id),
    CONSTRAINT ux_inventory_adjustments_sequence UNIQUE (product_id, adjustment_sequence)
);

-- ─────────────────────────────────────────────────────────────────────
-- 8) product_inventory — الرصيدُ: صفٌّ مُتحقِّقٌ واحدٌ لكلِّ منتج
--    ولا عمودَ `quantity_reserved` ولا `quantity_available` (القرار 5): الحجزُ Phase 13.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS product_inventory (
    product_id              UUID        PRIMARY KEY,
    quantity_on_hand        INTEGER     NOT NULL DEFAULT 0 CHECK (quantity_on_hand >= 0),

    -- تسلسلُ آخرِ فرقٍ طُبِّق: مفتاحُ كشفِ الانحرافِ بين الرصيدِ والدفتر، ومفتاحُ التحديثِ
    -- المتنافسِ أيضاً (`WHERE last_adjustment_sequence = ?`) بلا قُفلٍ في التطبيق.
    last_adjustment_sequence INTEGER    NOT NULL DEFAULT 0 CHECK (last_adjustment_sequence >= 0),
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT fk_product_inventory_product FOREIGN KEY (product_id) REFERENCES products (product_id)
);

-- ─────────────────────────────────────────────────────────────────────
-- 9) marketplace_idempotency — منعُ التكرارِ من أوّلِ يومٍ لا كدَينٍ يُسدَّد
--    درسٌ مُعلَنٌ من الطور 10: هناك جاء المخزنُ في المراجعةِ 3/6 وبقي غيرَ موصولٍ بمسارِ
--    HTTP حتّى 6/6، فكان مُتَّصلٌ يُعيد إرسالَ طلبٍ فيستلم «موجودٌ سابقاً». هنا يُعلَن في
--    العقدِ نفسِه: كلُّ كتابةٍ تُنشئ أو تقرّر تلزمها `Idempotency-Key`، والجوابُ **يُحفَظ**.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS marketplace_idempotency (
    idempotency_key         TEXT        NOT NULL CHECK (char_length(idempotency_key) BETWEEN 8 AND 128),

    -- مفتاحُ المسارِ لا مسارُ HTTP بحرفِه: `store.register` لا `POST /stores`. فتغييرُ شكلِ
    -- المسارِ لا يُبطل مفاتيحَ محفوظةً، ومفتاحٌ واحدٌ لا يُعاد استعمالُه في مسارَين بالخطأ.
    route_key               TEXT        NOT NULL CHECK (route_key ~ '^[a-z][a-z0-9_.]{2,63}$'),

    -- بصمةُ الطلب: نفسُ المفتاحِ لجسمٍ مختلفٍ تعارضٌ مُسمّىً (`MARKETPLACE_IDEMPOTENCY_KEY_REUSED`)
    -- لا كتابةٌ صامتة. ستّونَ وأربعُ خانةٍ ستّ‌عشريّةٍ = SHA-256 بحرفِه.
    request_hash            TEXT        NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
    response_status         INTEGER     NOT NULL CHECK (response_status BETWEEN 200 AND 299),
    response_body           JSONB       NOT NULL,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),

    PRIMARY KEY (route_key, idempotency_key)
);

-- ─────────────────────────────────────────────────────────────────────
-- 10) marketplace_outbox — الحدثُ يُكتب في معاملةِ التغييرِ نفسِها
--     نفسُ شكلِ صناديقِ الصادرِ في الأطوارِ 06 و07 و09 و10 بقصد: ناقلٌ واحدٌ سيُبنى مرّةً
--     (دَينُ المرحلة 09 المُعلَن) ويقرأ الصناديقَ كلَّها بشكلٍ واحد.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS marketplace_outbox (
    outbox_id               UUID        PRIMARY KEY,
    event_type              TEXT        NOT NULL CHECK (event_type ~ '^marketplace\.[a-z_]+$'),
    event_version           TEXT        NOT NULL CHECK (event_version ~ '^v[0-9]+$'),
    aggregate_type          TEXT        NOT NULL CHECK (aggregate_type IN ('store', 'product', 'inventory')),
    aggregate_id            TEXT        NOT NULL,
    payload                 JSONB       NOT NULL,
    occurred_at             TIMESTAMPTZ NOT NULL,
    published_at            TIMESTAMPTZ,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
    trace_id                TEXT,                        -- G4: مُعرِّفُ التتبّعِ للربطِ بينَ الخدمات
    sequence_number         BIGINT      NOT NULL GENERATED ALWAYS AS IDENTITY,
    -- RISK-0012 (ADR-057): ترتيبُ الالتزامِ؛ DEFAULT و NOT NULL والمُشغِّلُ المؤجَّلُ في كتلةِ RISK-0012 أدناه.
    commit_sequence         BIGINT      NOT NULL
);

-- ADR-037: sequence_number added to existing tables for monotonic ordering
ALTER TABLE marketplace_outbox ADD COLUMN IF NOT EXISTS sequence_number BIGINT GENERATED ALWAYS AS IDENTITY;

DROP INDEX IF EXISTS ix_marketplace_outbox_unpublished;
CREATE INDEX IF NOT EXISTS ix_marketplace_outbox_unpublished
    ON marketplace_outbox (sequence_number) WHERE published_at IS NULL;

-- >>> RISK-0012 commit_sequence (marketplace_outbox) — ADR-057 · CLM-0416
-- الترتيبُ الذي يقرؤه المستهلكونَ هو ترتيبُ الالتزامِ (COMMIT) لا ترتيبُ الإدراجِ:
-- `sequence_number` يُخصَّصُ عندَ الإدراجِ، فمعاملةٌ بدأتْ أوّلاً والتزمتْ أخيراً تُظهِرُ
-- رقماً أصغرَ من رقمٍ قرأه المستهلكُ وتجاوزَه — فيضيعُ حدثُها. المُشغِّلُ المؤجَّلُ
-- (DEFERRABLE INITIALLY DEFERRED) يعملُ لحظةَ COMMIT تحتَ قفلٍ استشاريٍّ واحدٍ لكلِّ
-- جدولٍ، فيُعيدُ تخصيصَ `commit_sequence` بترتيبِ الالتزامِ، وبترتيبِ الإدراجِ داخلَ
-- المعاملةِ الواحدةِ. ولا يُمسَكُ القفلُ إلا في مرحلةِ ما قبلَ الالتزامِ، بعدَ كلِّ أقفالِ
-- الصفوفِ، فلا يدخلُ في دورةِ جمودٍ (deadlock).
CREATE SEQUENCE IF NOT EXISTS marketplace_outbox_commit_seq AS BIGINT;
ALTER TABLE marketplace_outbox ADD COLUMN IF NOT EXISTS commit_sequence BIGINT;

DO $risk0012$
DECLARE m BIGINT;
BEGIN
    PERFORM pg_advisory_xact_lock(10012, hashtext('marketplace_outbox'));
    IF EXISTS (SELECT 1 FROM marketplace_outbox WHERE commit_sequence IS NULL) THEN
        SELECT COALESCE(max(commit_sequence), 0) INTO m FROM marketplace_outbox;
        UPDATE marketplace_outbox t
           SET commit_sequence = s.n
          FROM (SELECT outbox_id, m + row_number() OVER (ORDER BY sequence_number) AS n
                  FROM marketplace_outbox WHERE commit_sequence IS NULL) s
         WHERE t.outbox_id = s.outbox_id;
    END IF;
    SELECT COALESCE(max(commit_sequence), 0) INTO m FROM marketplace_outbox;
    IF m > 0 THEN
        PERFORM setval('marketplace_outbox_commit_seq', GREATEST(m, (SELECT last_value FROM marketplace_outbox_commit_seq)));
    END IF;
END
$risk0012$;

ALTER TABLE marketplace_outbox ALTER COLUMN commit_sequence SET DEFAULT nextval('marketplace_outbox_commit_seq');
ALTER TABLE marketplace_outbox ALTER COLUMN commit_sequence SET NOT NULL;
ALTER SEQUENCE marketplace_outbox_commit_seq OWNED BY marketplace_outbox.commit_sequence;
CREATE UNIQUE INDEX IF NOT EXISTS ux_marketplace_outbox_commit_sequence ON marketplace_outbox (commit_sequence);

CREATE OR REPLACE FUNCTION marketplace_outbox_assign_commit_sequence() RETURNS TRIGGER AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(10012, hashtext('marketplace_outbox'));
    UPDATE marketplace_outbox SET commit_sequence = nextval('marketplace_outbox_commit_seq') WHERE outbox_id = NEW.outbox_id;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_marketplace_outbox_commit_sequence ON marketplace_outbox;
CREATE CONSTRAINT TRIGGER trg_marketplace_outbox_commit_sequence
    AFTER INSERT ON marketplace_outbox
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION marketplace_outbox_assign_commit_sequence();
-- <<< RISK-0012 commit_sequence (marketplace_outbox)

-- ─────────────────────────────────────────────────────────────────────
-- 11) customer_reviews — تقييمُ العميلِ للمتجر (ADR-078 · CLM-0760)
--     المحتوى ملكُ Market (ADR-076): النجومُ والنصُّ هنا، وCORE يتلقّى إشارةَ التقييمِ
--     وحدَها (`market.review.rated` v1) ويملكُ السمعةَ المشتقّة. لا صفَّ يُحذف: السحبُ
--     حالةٌ (`retracted`) لا `DELETE`، والتعديلُ يرفعُ `revision` ويُكتبُ سجلُّه في (12).
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS customer_reviews (
    review_id                   UUID        PRIMARY KEY,
    store_id                    UUID        NOT NULL,
    -- `NULL` only after erasure (customer_review_erase_reviewer, CLM-0765 F1).
    reviewer_public_id          TEXT        CHECK (reviewer_public_id ~ '^WS-[0-9]{10}$'),
    rating                      SMALLINT    NOT NULL CHECK (rating BETWEEN 1 AND 5),
    body                        TEXT        CHECK (body IS NULL OR char_length(body) BETWEEN 1 AND 2000),
    status                      TEXT        NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'retracted')),
    revision                    INTEGER     NOT NULL DEFAULT 1 CHECK (revision >= 1),
    -- هويّةُ مالكِ المتجرِ في CORE لحظةَ التقييم: موضوعُ الإشارةِ عندَ CORE. `NULL` = متجرٌ
    -- غيرُ مربوطٍ فلا إشارةَ تُرسَل (التقييمُ يبقى محلّيّاً)؛ ولا يُعادُ إسنادُه لاحقاً بصمت.
    core_subject_identity_id    UUID,
    submitted_at                TIMESTAMPTZ NOT NULL,
    revised_at                  TIMESTAMPTZ,
    retracted_at                TIMESTAMPTZ,
    created_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- مرجعُ طلبِ المتجرِ (خدمةُ التسليم) الذي بُني عليه التقييم — مرجعٌ لا نسخةٌ من حالِه، ولا
    -- يُعرض. `NULL` لصفوفِ ما قبل CLM-0765 وحدَها؛ والخدمةُ تشترطه في كلِّ تقييمٍ جديد.
    order_public_id             TEXT        CHECK (order_public_id IS NULL OR order_public_id ~ '^WS-[0-9]{10}$'),
    -- بدايةُ مدّةِ التعديلِ الذاتيّ: `submitted_at` لأوّلِ تقييمٍ للعميلِ في المتجر، ويرثها
    -- التقييمُ بعد السحب فلا يفتح السحبُ المدّةَ من جديد (CLM-0765).
    revision_window_started_at  TIMESTAMPTZ NOT NULL,
    -- بصمةُ المنشأ (CLM-0765): SHA-256 لهويّةِ التقييمِ ومحتواه الأوّل، يحسبُها مُطلِقٌ لا المُنادي.
    genesis_hash                TEXT        NOT NULL CHECK (genesis_hash ~ '^[0-9a-f]{64}$'),
    -- التزاماتٌ مملّحة (CLM-0765 F1): sha256(commit_salt || القيمة)، يحسبُها مُطلِقٌ؛ والمحوُ يُفرغ
    -- القيمَ والملحَ وتبقى الالتزاماتُ فتبقى السلسلةُ قابلةً للتحقّق.
    reviewer_commit             TEXT        NOT NULL CHECK (reviewer_commit ~ '^[0-9a-f]{64}$'),
    order_commit                TEXT        CHECK (order_commit ~ '^[0-9a-f]{64}$'),
    initial_body_commit         TEXT        CHECK (initial_body_commit ~ '^[0-9a-f]{64}$'),
    erased_at                   TIMESTAMPTZ,
    commit_salt                 TEXT        CHECK (commit_salt ~ '^[0-9a-f]{64}$'),

    CONSTRAINT fk_customer_reviews_store FOREIGN KEY (store_id) REFERENCES stores (store_id),
    CONSTRAINT ck_customer_reviews_revision_shape CHECK ((revision = 1) = (revised_at IS NULL)),
    CONSTRAINT ck_customer_reviews_retraction_shape CHECK ((status = 'retracted') = (retracted_at IS NOT NULL)),
    CONSTRAINT ck_customer_reviews_erasure_shape CHECK (
        (erased_at IS NULL AND reviewer_public_id IS NOT NULL)
        OR (erased_at IS NOT NULL AND reviewer_public_id IS NULL AND order_public_id IS NULL AND body IS NULL
            AND commit_salt IS NULL))
);

-- تقييمٌ نشطٌ واحدٌ لكلِّ عميلٍ في متجر؛ جزئيٌّ كي لا يمنعَ تقييمٌ مسحوبٌ تقييماً جديداً.
CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_reviews_active_reviewer
    ON customer_reviews (store_id, reviewer_public_id) WHERE status = 'active';
CREATE INDEX IF NOT EXISTS ix_customer_reviews_store_submitted
    ON customer_reviews (store_id, submitted_at DESC, review_id DESC);

-- >>> CLM-0765 verified purchase + window anchor (customer_reviews)
-- ترقيةُ قاعدةٍ قائمة: إنشاءُ الجدولِ المشروطُ أعلاه لا يُضيف عموداً لجدولٍ موجود، فيُضاف
-- هنا بلا أثرٍ على قاعدةٍ جديدة، والتعبئةُ هويّةُ القاعدةِ السابقة (المدّةُ من `submitted_at`).
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS order_public_id TEXT CHECK (order_public_id IS NULL OR order_public_id ~ '^WS-[0-9]{10}$');
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS revision_window_started_at TIMESTAMPTZ;
UPDATE customer_reviews SET revision_window_started_at = submitted_at WHERE revision_window_started_at IS NULL;
ALTER TABLE customer_reviews ALTER COLUMN revision_window_started_at SET NOT NULL;
-- طلبٌ واحدٌ لا يُبنى عليه إلّا تقييمٌ نشطٌ واحد.
CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_reviews_active_order
    ON customer_reviews (order_public_id) WHERE status = 'active' AND order_public_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_customer_reviews_reviewer_window
    ON customer_reviews (store_id, reviewer_public_id, revision_window_started_at);
-- <<< CLM-0765

-- ─────────────────────────────────────────────────────────────────────
-- 12) customer_review_revisions — سجلُّ تدقيقٍ إلحاقيٌّ لكلِّ تعديلٍ أو سحب
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS customer_review_revisions (
    revision_id                 UUID        PRIMARY KEY,
    review_id                   UUID        NOT NULL,
    revision                    INTEGER     NOT NULL CHECK (revision >= 2),
    action                      TEXT        NOT NULL CHECK (action IN ('amended', 'retracted')),
    actor_type                  TEXT        NOT NULL CHECK (actor_type IN ('reviewer', 'admin')),
    -- `NULL` only for a reviewer actor after erasure (CLM-0765 F1).
    actor_public_id             TEXT        CHECK (actor_public_id ~ '^WS-[0-9]{10}$'),
    admin_reason_code           TEXT        CHECK (admin_reason_code IN ('reviewer_request_after_window', 'policy_violation', 'abusive_content', 'data_correction')),
    previous_rating             SMALLINT    NOT NULL CHECK (previous_rating BETWEEN 1 AND 5),
    new_rating                  SMALLINT    CHECK (new_rating BETWEEN 1 AND 5),
    previous_body               TEXT,
    new_body                    TEXT,
    revised_at                  TIMESTAMPTZ NOT NULL,
    created_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- سلسلةُ البصمات (CLM-0765): يحسبُهما مُطلِقٌ لا المُنادي؛ المراجعةُ 2 تتّصلُ ببصمةِ المنشأ.
    prev_hash                   TEXT        NOT NULL CHECK (prev_hash ~ '^[0-9a-f]{64}$'),
    entry_hash                  TEXT        NOT NULL CHECK (entry_hash ~ '^[0-9a-f]{64}$'),
    actor_commit                TEXT        NOT NULL CHECK (actor_commit ~ '^[0-9a-f]{64}$'),
    previous_body_commit        TEXT        CHECK (previous_body_commit ~ '^[0-9a-f]{64}$'),
    new_body_commit             TEXT        CHECK (new_body_commit ~ '^[0-9a-f]{64}$'),

    CONSTRAINT fk_customer_review_revisions_review FOREIGN KEY (review_id) REFERENCES customer_reviews (review_id),
    CONSTRAINT ck_customer_review_revisions_admin_reason
        CHECK ((actor_type = 'admin') = (admin_reason_code IS NOT NULL)),
    CONSTRAINT ck_customer_review_revisions_action_shape
        CHECK ((action = 'amended' AND new_rating IS NOT NULL) OR (action = 'retracted' AND new_rating IS NULL AND new_body IS NULL)),
    CONSTRAINT ck_customer_review_revisions_erased_actor
        CHECK (actor_public_id IS NOT NULL OR actor_type = 'reviewer')
);

CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_review_revisions_sequence
    ON customer_review_revisions (review_id, revision);

-- >>> CLM-0765 tamper-evident audit chain (customer_reviews · customer_review_revisions)
-- مرآةُ drizzle/0007_customer_review_audit_chain.sql: الأعمدةُ لقاعدةٍ أقدم، ثمّ الدوالّ، ثمّ تعبئةُ
-- الصفوفِ القائمةِ بالترتيب، ثمّ NOT NULL، ثمّ المُطلِقات. الإلحاقُ وحدَه مفروضٌ في القاعدةِ لكلِّ دور.
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS genesis_hash TEXT CHECK (genesis_hash ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS reviewer_commit TEXT CHECK (reviewer_commit ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS order_commit TEXT CHECK (order_commit ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS initial_body_commit TEXT CHECK (initial_body_commit ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS erased_at TIMESTAMPTZ;
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS commit_salt TEXT CHECK (commit_salt ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_reviews ALTER COLUMN reviewer_public_id DROP NOT NULL;
ALTER TABLE customer_reviews DROP CONSTRAINT IF EXISTS ck_customer_reviews_erasure_shape;
ALTER TABLE customer_reviews ADD CONSTRAINT ck_customer_reviews_erasure_shape CHECK (
    (erased_at IS NULL AND reviewer_public_id IS NOT NULL)
    OR (erased_at IS NOT NULL AND reviewer_public_id IS NULL AND order_public_id IS NULL AND body IS NULL
        AND commit_salt IS NULL));
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS prev_hash TEXT CHECK (prev_hash ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS entry_hash TEXT CHECK (entry_hash ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS actor_commit TEXT CHECK (actor_commit ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS previous_body_commit TEXT CHECK (previous_body_commit ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS new_body_commit TEXT CHECK (new_body_commit ~ '^[0-9a-f]{64}$');
ALTER TABLE customer_review_revisions ALTER COLUMN actor_public_id DROP NOT NULL;
ALTER TABLE customer_review_revisions DROP CONSTRAINT IF EXISTS ck_customer_review_revisions_erased_actor;
ALTER TABLE customer_review_revisions ADD CONSTRAINT ck_customer_review_revisions_erased_actor
    CHECK (actor_public_id IS NOT NULL OR actor_type = 'reviewer');
CREATE OR REPLACE FUNCTION customer_review_ts(at TIMESTAMPTZ) RETURNS TEXT
    LANGUAGE sql STABLE STRICT
    AS $fn$ SELECT to_char(at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') $fn$;
CREATE OR REPLACE FUNCTION customer_review_commit(p_salt TEXT, p_value TEXT) RETURNS TEXT
    LANGUAGE sql IMMUTABLE
    AS $fn$
    SELECT CASE WHEN p_value IS NULL THEN NULL
                ELSE encode(sha256(decode(p_salt, 'hex') || convert_to(p_value, 'UTF8')), 'hex') END
    $fn$;
CREATE OR REPLACE FUNCTION customer_review_new_salt() RETURNS TEXT
    LANGUAGE sql VOLATILE
    AS $fn$ SELECT encode(sha256(convert_to(gen_random_uuid()::text || gen_random_uuid()::text || clock_timestamp()::text, 'UTF8')), 'hex') $fn$;
CREATE OR REPLACE FUNCTION customer_review_genesis_digest(
    p_review_id UUID, p_store_id UUID, p_reviewer_commit TEXT, p_order_commit TEXT, p_submitted_at TIMESTAMPTZ,
    p_rating SMALLINT, p_body_commit TEXT
) RETURNS TEXT
    LANGUAGE sql STABLE
    AS $fn$
    SELECT encode(sha256(convert_to(jsonb_build_array(
        'wasla.customer_review.genesis.v2', p_review_id, p_store_id, p_reviewer_commit, p_order_commit,
        customer_review_ts(p_submitted_at), p_rating, p_body_commit)::text, 'UTF8')), 'hex')
    $fn$;
CREATE OR REPLACE FUNCTION customer_review_revision_digest(
    p_prev_hash TEXT, p_review_id UUID, p_revision INTEGER, p_action TEXT, p_actor_type TEXT,
    p_actor_commit TEXT, p_reason TEXT, p_previous_rating SMALLINT, p_new_rating SMALLINT,
    p_previous_body_commit TEXT, p_new_body_commit TEXT, p_revised_at TIMESTAMPTZ
) RETURNS TEXT
    LANGUAGE sql STABLE
    AS $fn$
    SELECT encode(sha256(convert_to(jsonb_build_array(
        'wasla.customer_review.revision.v2', p_prev_hash, p_review_id, p_revision, p_action, p_actor_type,
        p_actor_commit, p_reason, p_previous_rating, p_new_rating, p_previous_body_commit, p_new_body_commit,
        customer_review_ts(p_revised_at))::text, 'UTF8')), 'hex')
    $fn$;
-- True only inside customer_review_erase_reviewer(): the transaction-local flag is set AND the
-- statement runs as the table owner (the function is SECURITY INVOKER and refuses any other caller).
-- A runtime role that sets the flag itself is still not the owner, so it gains nothing.
CREATE OR REPLACE FUNCTION customer_review_erasure_context() RETURNS BOOLEAN
    LANGUAGE sql STABLE
    AS $fn$
    SELECT coalesce(current_setting('wasla.customer_review_erasure', true), '') = 'on'
       AND current_user = (SELECT pg_get_userbyid(c.relowner) FROM pg_class c WHERE c.oid = 'customer_reviews'::regclass)
    $fn$;
CREATE OR REPLACE FUNCTION customer_reviews_seal() RETURNS TRIGGER
    LANGUAGE plpgsql
    AS $fn$
DECLARE
    v_salt TEXT;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'customer_reviews is never deleted (retraction is a status): %', OLD.review_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF TG_OP = 'INSERT' THEN
        IF NEW.erased_at IS NOT NULL THEN
            RAISE EXCEPTION 'customer_reviews: a new review cannot be erased' USING ERRCODE = 'insufficient_privilege';
        END IF;
        -- Salt, commitments and genesis are computed here, never accepted from the caller.
        v_salt := customer_review_new_salt();
        NEW.commit_salt := v_salt;
        NEW.reviewer_commit := customer_review_commit(v_salt, NEW.reviewer_public_id);
        NEW.order_commit := customer_review_commit(v_salt, NEW.order_public_id);
        NEW.initial_body_commit := customer_review_commit(v_salt, NEW.body);
        NEW.genesis_hash := customer_review_genesis_digest(
            NEW.review_id, NEW.store_id, NEW.reviewer_commit, NEW.order_commit, NEW.submitted_at,
            NEW.rating, NEW.initial_body_commit);
        RETURN NEW;
    END IF;
    IF NEW.review_id IS DISTINCT FROM OLD.review_id
        OR NEW.store_id IS DISTINCT FROM OLD.store_id
        OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at
        OR NEW.genesis_hash IS DISTINCT FROM OLD.genesis_hash
        OR NEW.reviewer_commit IS DISTINCT FROM OLD.reviewer_commit
        OR NEW.order_commit IS DISTINCT FROM OLD.order_commit
        OR NEW.initial_body_commit IS DISTINCT FROM OLD.initial_body_commit THEN
        RAISE EXCEPTION 'customer_reviews identity and genesis are immutable: %', OLD.review_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF OLD.erased_at IS NOT NULL THEN
        RAISE EXCEPTION 'customer_reviews: an erased review is frozen: %', OLD.review_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.erased_at IS NOT NULL THEN
        -- Erasure: only the personal columns change, only to NULL, only from the erasure function.
        IF NOT customer_review_erasure_context()
            OR NEW.rating IS DISTINCT FROM OLD.rating OR NEW.status IS DISTINCT FROM OLD.status
            OR NEW.revision IS DISTINCT FROM OLD.revision OR NEW.revised_at IS DISTINCT FROM OLD.revised_at
            OR NEW.retracted_at IS DISTINCT FROM OLD.retracted_at
            OR NEW.core_subject_identity_id IS DISTINCT FROM OLD.core_subject_identity_id
            OR NEW.revision_window_started_at IS DISTINCT FROM OLD.revision_window_started_at THEN
            RAISE EXCEPTION 'customer_reviews: erasure only through customer_review_erase_reviewer(): %', OLD.review_id
                USING ERRCODE = 'insufficient_privilege';
        END IF;
        RETURN NEW;
    END IF;
    IF NEW.reviewer_public_id IS DISTINCT FROM OLD.reviewer_public_id
        OR NEW.order_public_id IS DISTINCT FROM OLD.order_public_id
        OR NEW.commit_salt IS DISTINCT FROM OLD.commit_salt THEN
        RAISE EXCEPTION 'customer_reviews identity and genesis are immutable: %', OLD.review_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
END;
$fn$;
CREATE OR REPLACE FUNCTION customer_review_revisions_chain() RETURNS TRIGGER
    LANGUAGE plpgsql
    AS $fn$
DECLARE
    v_prev TEXT;
    v_salt TEXT;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        -- The only permitted update: erasure nulls the personal columns; every hashed input stays.
        IF customer_review_erasure_context()
            AND NEW.revision_id = OLD.revision_id AND NEW.review_id = OLD.review_id
            AND NEW.revision = OLD.revision AND NEW.action = OLD.action AND NEW.actor_type = OLD.actor_type
            AND NEW.admin_reason_code IS NOT DISTINCT FROM OLD.admin_reason_code
            AND NEW.previous_rating = OLD.previous_rating
            AND NEW.new_rating IS NOT DISTINCT FROM OLD.new_rating
            AND NEW.revised_at = OLD.revised_at AND NEW.created_at = OLD.created_at
            AND NEW.prev_hash = OLD.prev_hash AND NEW.entry_hash = OLD.entry_hash
            AND NEW.actor_commit = OLD.actor_commit
            AND NEW.previous_body_commit IS NOT DISTINCT FROM OLD.previous_body_commit
            AND NEW.new_body_commit IS NOT DISTINCT FROM OLD.new_body_commit
            AND NEW.previous_body IS NULL AND NEW.new_body IS NULL
            AND (NEW.actor_public_id IS NOT DISTINCT FROM OLD.actor_public_id
                 OR (OLD.actor_type = 'reviewer' AND NEW.actor_public_id IS NULL)) THEN
            RETURN NEW;
        END IF;
        RAISE EXCEPTION 'customer_review_revisions is append-only (% refused)', TG_OP
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'customer_review_revisions is append-only (% refused)', TG_OP
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.revision = 2 THEN
        SELECT genesis_hash INTO v_prev FROM customer_reviews WHERE review_id = NEW.review_id;
    ELSE
        SELECT entry_hash INTO v_prev FROM customer_review_revisions
            WHERE review_id = NEW.review_id AND revision = NEW.revision - 1;
    END IF;
    IF v_prev IS NULL THEN
        RAISE EXCEPTION 'customer_review_revisions: no predecessor for review % revision %', NEW.review_id, NEW.revision
            USING ERRCODE = 'foreign_key_violation';
    END IF;
    SELECT commit_salt INTO v_salt FROM customer_reviews WHERE review_id = NEW.review_id;
    IF v_salt IS NULL OR NEW.actor_public_id IS NULL THEN
        RAISE EXCEPTION 'customer_review_revisions: review % is erased or has no salt', NEW.review_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    -- Commitments and both hashes are computed here; whatever the caller sent is overwritten.
    NEW.actor_commit := customer_review_commit(v_salt, NEW.actor_public_id);
    NEW.previous_body_commit := customer_review_commit(v_salt, NEW.previous_body);
    NEW.new_body_commit := customer_review_commit(v_salt, NEW.new_body);
    NEW.prev_hash := v_prev;
    NEW.entry_hash := customer_review_revision_digest(
        v_prev, NEW.review_id, NEW.revision, NEW.action, NEW.actor_type, NEW.actor_commit,
        NEW.admin_reason_code, NEW.previous_rating, NEW.new_rating, NEW.previous_body_commit, NEW.new_body_commit,
        NEW.revised_at);
    RETURN NEW;
END;
$fn$;
CREATE OR REPLACE FUNCTION customer_review_audit_problems()
    RETURNS TABLE (review_id UUID, revision INTEGER, problem TEXT)
    LANGUAGE plpgsql STABLE
    AS $fn$
#variable_conflict use_column
DECLARE
    r RECORD;
    v RECORD;
    v_salt TEXT;
    v_erased BOOLEAN;
    v_prev TEXT;
    v_next INTEGER;
    v_seen BOOLEAN;
    v_initial_rating SMALLINT;
    v_initial_body TEXT;
    v_last_action TEXT;
    v_last_rating SMALLINT;
    v_last_body_commit TEXT;
    v_last_body TEXT;
BEGIN
    FOR r IN SELECT * FROM customer_reviews cr ORDER BY cr.review_id LOOP
        v_erased := r.erased_at IS NOT NULL;
        v_salt := r.commit_salt;
        IF v_erased AND (v_salt IS NOT NULL OR r.reviewer_public_id IS NOT NULL OR r.order_public_id IS NOT NULL
                OR r.body IS NOT NULL OR EXISTS (SELECT 1 FROM customer_review_revisions c WHERE c.review_id = r.review_id
                    AND (c.previous_body IS NOT NULL OR c.new_body IS NOT NULL
                         OR (c.actor_type = 'reviewer' AND c.actor_public_id IS NOT NULL)))) THEN
            review_id := r.review_id; revision := 1; problem := 'erasure_residue'; RETURN NEXT;
        END IF;
        IF NOT v_erased AND v_salt IS NULL THEN
            review_id := r.review_id; revision := 1; problem := 'salt_missing'; RETURN NEXT;
        END IF;
        SELECT c.previous_rating, c.previous_body INTO v_initial_rating, v_initial_body
            FROM customer_review_revisions c WHERE c.review_id = r.review_id ORDER BY c.revision LIMIT 1;
        IF NOT FOUND THEN
            v_initial_rating := r.rating;
            v_initial_body := r.body;
        END IF;
        IF NOT v_erased AND v_salt IS NOT NULL AND (
                r.reviewer_commit IS DISTINCT FROM customer_review_commit(v_salt, r.reviewer_public_id)
                OR r.order_commit IS DISTINCT FROM customer_review_commit(v_salt, r.order_public_id)
                OR r.initial_body_commit IS DISTINCT FROM customer_review_commit(v_salt, v_initial_body)) THEN
            review_id := r.review_id; revision := 1; problem := 'genesis_hash'; RETURN NEXT;
        ELSIF r.genesis_hash IS DISTINCT FROM customer_review_genesis_digest(
                r.review_id, r.store_id, r.reviewer_commit, r.order_commit, r.submitted_at,
                v_initial_rating, r.initial_body_commit) THEN
            review_id := r.review_id; revision := 1; problem := 'genesis_hash'; RETURN NEXT;
        END IF;
        v_prev := r.genesis_hash;
        v_next := 2;
        v_seen := false;
        v_last_body_commit := r.initial_body_commit;
        FOR v IN SELECT * FROM customer_review_revisions c WHERE c.review_id = r.review_id ORDER BY c.revision LOOP
            IF v.revision <> v_next THEN
                review_id := r.review_id; revision := v_next; problem := 'missing_revision'; RETURN NEXT;
            END IF;
            IF v.prev_hash IS DISTINCT FROM v_prev THEN
                review_id := r.review_id; revision := v.revision; problem := 'prev_hash'; RETURN NEXT;
            END IF;
            IF v.entry_hash IS DISTINCT FROM customer_review_revision_digest(
                    v.prev_hash, v.review_id, v.revision, v.action, v.actor_type, v.actor_commit,
                    v.admin_reason_code, v.previous_rating, v.new_rating, v.previous_body_commit, v.new_body_commit,
                    v.revised_at)
                OR (NOT v_erased AND v_salt IS NOT NULL AND (
                    v.actor_commit IS DISTINCT FROM customer_review_commit(v_salt, v.actor_public_id)
                    OR v.previous_body_commit IS DISTINCT FROM customer_review_commit(v_salt, v.previous_body)
                    OR v.new_body_commit IS DISTINCT FROM customer_review_commit(v_salt, v.new_body))) THEN
                review_id := r.review_id; revision := v.revision; problem := 'entry_hash'; RETURN NEXT;
            END IF;
            IF v_seen AND (v.previous_rating IS DISTINCT FROM v_last_rating
                    OR v.previous_body_commit IS DISTINCT FROM v_last_body_commit) THEN
                review_id := r.review_id; revision := v.revision; problem := 'discontinuity'; RETURN NEXT;
            END IF;
            v_prev := v.entry_hash;
            v_next := v.revision + 1;
            v_seen := true;
            v_last_action := v.action;
            v_last_rating := v.new_rating;
            v_last_body_commit := v.new_body_commit;
            v_last_body := v.new_body;
        END LOOP;
        IF r.revision <> v_next - 1 THEN
            review_id := r.review_id; revision := r.revision; problem := 'revision_count'; RETURN NEXT;
        END IF;
        IF (NOT v_seen AND r.status <> 'active')
            OR (v_seen AND v_last_action = 'retracted' AND r.status <> 'retracted')
            OR (v_seen AND v_last_action = 'amended' AND (r.status <> 'active'
                OR r.rating IS DISTINCT FROM v_last_rating
                OR (NOT v_erased AND r.body IS DISTINCT FROM v_last_body))) THEN
            review_id := r.review_id; revision := r.revision; problem := 'current_state'; RETURN NEXT;
        END IF;
    END LOOP;
END;
$fn$;
-- The single authorised erasure path (review F1, round 26). It nulls the reviewer's identity, order
-- reference and every body, on the review and in its revisions, and the per-review salt. The
-- chain keeps verifying because it hashes the salted commitments, not the raw values. Without the salt,
-- a commitment cannot be tested against a guessed value. Idempotent: a second call finds nothing and
-- returns 0. Never a hard delete. SECURITY INVOKER: it borrows no privilege. It runs only as the
-- owner of customer_reviews; the runtime role (DML, not the owner) is refused here and, even with the
-- flag set by hand, by the seal triggers.
CREATE OR REPLACE FUNCTION customer_review_erase_reviewer(p_reviewer TEXT) RETURNS INTEGER
    LANGUAGE plpgsql
    SECURITY INVOKER
    AS $fn$
DECLARE
    v_ids UUID[];
BEGIN
    IF current_user IS DISTINCT FROM (SELECT pg_get_userbyid(c.relowner) FROM pg_class c WHERE c.oid = 'customer_reviews'::regclass) THEN
        RAISE EXCEPTION 'customer_review_erase_reviewer: only the owner of customer_reviews may erase (current user %)', current_user
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF p_reviewer IS NULL OR p_reviewer !~ '^WS-[0-9]{10}$' THEN
        RAISE EXCEPTION 'customer_review_erase_reviewer: invalid public id' USING ERRCODE = 'invalid_parameter_value';
    END IF;
    SELECT coalesce(array_agg(l.review_id ORDER BY l.review_id), '{}') INTO v_ids
        FROM (SELECT cr.review_id FROM customer_reviews cr WHERE cr.reviewer_public_id = p_reviewer
              ORDER BY cr.review_id FOR UPDATE) l;
    IF cardinality(v_ids) = 0 THEN
        RETURN 0;
    END IF;
    PERFORM set_config('wasla.customer_review_erasure', 'on', true);
    UPDATE customer_review_revisions c SET previous_body = NULL, new_body = NULL,
            actor_public_id = CASE WHEN c.actor_type = 'reviewer' THEN NULL ELSE c.actor_public_id END
        WHERE c.review_id = ANY (v_ids);
    UPDATE customer_reviews cr SET reviewer_public_id = NULL, order_public_id = NULL, body = NULL,
            commit_salt = NULL, erased_at = now()
        WHERE cr.review_id = ANY (v_ids);
    -- The replay cache holds the full response and a hash of the request. The key stays consumed (a
    -- replay never re-executes), but the stored response becomes a tombstone and the request hash a
    -- random value: a same-key retry then gets the named KEY_REUSED conflict, never the erased data.
    UPDATE marketplace_idempotency i SET response_body = jsonb_build_object('review_id', i.response_body ->> 'review_id', 'erased', true),
            request_hash = customer_review_new_salt()
        WHERE i.route_key LIKE 'customer\_review.%' AND (i.response_body ->> 'review_id') = ANY (v_ids::text[]);
    PERFORM set_config('wasla.customer_review_erasure', '', true);
    RETURN cardinality(v_ids);
END;
$fn$;
REVOKE ALL ON FUNCTION customer_review_erase_reviewer(TEXT) FROM PUBLIC;
-- Review round 27 (CLM-0765 F1): the search_path is pinned to the schema the function is created in,
-- then pg_temp last, so no temporary object can shadow a table or function it resolves. No role is
-- created and no EXECUTE is granted (owner decision, round 8, option (b)): the migrator has no
-- CREATEROLE under infra/db/roles/least-privilege.sql (CLM-0779), and the owner calls its own function.
DO $erasure$
BEGIN
    EXECUTE format('ALTER FUNCTION customer_review_erase_reviewer(TEXT) SET search_path = %I, pg_temp', current_schema());
END
$erasure$;

-- Runtime EXECUTE on the pure helpers the seal and chain triggers call (measured on PostgreSQL 17,
-- round 8). infra/db/roles/least-privilege.sql (CLM-0779) revokes EXECUTE on every function the
-- migrator creates from PUBLIC and from wasla_runtime by default; a trigger function fires without
-- EXECUTE, but the functions it calls are checked against the caller. Without this grant the runtime
-- role could not submit or amend a review ("permission denied for function customer_review_new_salt").
-- Granted to PUBLIC (no environment-specific role name), only to SECURITY INVOKER helpers that read no
-- table and borrow no privilege -- the file's own model: an invoker function is not excess privilege.
-- customer_review_erase_reviewer and customer_review_audit_problems are NOT granted. The block fails
-- closed if any listed helper is SECURITY DEFINER.
DO $helpers$
DECLARE
    fn TEXT;
BEGIN
    FOREACH fn IN ARRAY ARRAY[
        'customer_review_ts(timestamptz)',
        'customer_review_commit(text, text)',
        'customer_review_new_salt()',
        'customer_review_genesis_digest(uuid, uuid, text, text, timestamptz, smallint, text)',
        'customer_review_revision_digest(text, uuid, integer, text, text, text, text, smallint, smallint, text, text, timestamptz)',
        'customer_review_erasure_context()'
    ] LOOP
        IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = fn::regprocedure) THEN
            RAISE EXCEPTION 'migration 0007: helper % must be SECURITY INVOKER', fn USING ERRCODE = 'insufficient_privilege';
        END IF;
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO PUBLIC', fn::regprocedure);
    END LOOP;
END
$helpers$;
DO $backfill$
DECLARE
    r RECORD;
    v RECORD;
    v_prev TEXT;
    v_salt TEXT;
    v_initial_rating SMALLINT;
    v_initial_body TEXT;
BEGIN
    FOR r IN SELECT * FROM customer_reviews cr WHERE cr.genesis_hash IS NULL ORDER BY cr.review_id LOOP
        v_salt := customer_review_new_salt();
        SELECT c.previous_rating, c.previous_body INTO v_initial_rating, v_initial_body
            FROM customer_review_revisions c WHERE c.review_id = r.review_id ORDER BY c.revision LIMIT 1;
        IF NOT FOUND THEN
            v_initial_rating := r.rating;
            v_initial_body := r.body;
        END IF;
        UPDATE customer_reviews cr SET
                commit_salt = v_salt,
                reviewer_commit = customer_review_commit(v_salt, r.reviewer_public_id),
                order_commit = customer_review_commit(v_salt, r.order_public_id),
                initial_body_commit = customer_review_commit(v_salt, v_initial_body),
                genesis_hash = customer_review_genesis_digest(r.review_id, r.store_id,
                    customer_review_commit(v_salt, r.reviewer_public_id), customer_review_commit(v_salt, r.order_public_id),
                    r.submitted_at, v_initial_rating, customer_review_commit(v_salt, v_initial_body))
            WHERE cr.review_id = r.review_id;
    END LOOP;
    FOR v IN SELECT * FROM customer_review_revisions c WHERE c.entry_hash IS NULL ORDER BY c.review_id, c.revision LOOP
        IF v.revision = 2 THEN
            SELECT genesis_hash INTO v_prev FROM customer_reviews WHERE review_id = v.review_id;
        ELSE
            SELECT entry_hash INTO v_prev FROM customer_review_revisions
                WHERE review_id = v.review_id AND revision = v.revision - 1;
        END IF;
        IF v_prev IS NULL THEN
            RAISE EXCEPTION 'backfill: review % has a gap before revision %', v.review_id, v.revision;
        END IF;
        SELECT commit_salt INTO v_salt FROM customer_reviews WHERE review_id = v.review_id;
        UPDATE customer_review_revisions SET prev_hash = v_prev,
            actor_commit = customer_review_commit(v_salt, v.actor_public_id),
            previous_body_commit = customer_review_commit(v_salt, v.previous_body),
            new_body_commit = customer_review_commit(v_salt, v.new_body),
            entry_hash = customer_review_revision_digest(v_prev, v.review_id, v.revision, v.action, v.actor_type,
                customer_review_commit(v_salt, v.actor_public_id), v.admin_reason_code, v.previous_rating, v.new_rating,
                customer_review_commit(v_salt, v.previous_body), customer_review_commit(v_salt, v.new_body), v.revised_at)
            WHERE revision_id = v.revision_id;
    END LOOP;
END
$backfill$;
ALTER TABLE customer_reviews ALTER COLUMN genesis_hash SET NOT NULL;
ALTER TABLE customer_reviews ALTER COLUMN reviewer_commit SET NOT NULL;
ALTER TABLE customer_review_revisions ALTER COLUMN prev_hash SET NOT NULL;
ALTER TABLE customer_review_revisions ALTER COLUMN entry_hash SET NOT NULL;
ALTER TABLE customer_review_revisions ALTER COLUMN actor_commit SET NOT NULL;
-- One trigger per event: each catalog row then has its own name (deterministic parity order).
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_insert ON customer_reviews;
CREATE TRIGGER trg_customer_reviews_seal_insert
    BEFORE INSERT ON customer_reviews
    FOR EACH ROW EXECUTE FUNCTION customer_reviews_seal();
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_update ON customer_reviews;
CREATE TRIGGER trg_customer_reviews_seal_update
    BEFORE UPDATE ON customer_reviews
    FOR EACH ROW EXECUTE FUNCTION customer_reviews_seal();
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_delete ON customer_reviews;
CREATE TRIGGER trg_customer_reviews_seal_delete
    BEFORE DELETE ON customer_reviews
    FOR EACH ROW EXECUTE FUNCTION customer_reviews_seal();
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_insert ON customer_review_revisions;
CREATE TRIGGER trg_customer_review_revisions_chain_insert
    BEFORE INSERT ON customer_review_revisions
    FOR EACH ROW EXECUTE FUNCTION customer_review_revisions_chain();
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_update ON customer_review_revisions;
CREATE TRIGGER trg_customer_review_revisions_chain_update
    BEFORE UPDATE ON customer_review_revisions
    FOR EACH ROW EXECUTE FUNCTION customer_review_revisions_chain();
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_delete ON customer_review_revisions;
CREATE TRIGGER trg_customer_review_revisions_chain_delete
    BEFORE DELETE ON customer_review_revisions
    FOR EACH ROW EXECUTE FUNCTION customer_review_revisions_chain();
-- <<< CLM-0765 audit chain

-- ─────────────────────────────────────────────────────────────────────
-- 13) customer_review_core_signals — صندوقُ صادرٍ إلى CORE في معاملةِ التقييمِ نفسِها
--     `market.review.rated` v1 و`market.review.retracted` v1. والتعديلُ إشارتان مرتّبتان:
--     سحبُ المرجعِ السابقِ ثمّ تقييمٌ بمرجعٍ جديد (`<review_id>:<revision>`)، فلا يتغيّرُ عقدُ
--     CORE. والعاملُ لا يُرسِلُ إشارةً قبلَ أن تُرسَلَ كلُّ إشارةٍ أقدمَ للتقييمِ نفسِه.
-- ─────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS customer_review_core_signals (
    signal_sequence             BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id                    UUID        NOT NULL,
    review_id                   UUID        NOT NULL,
    event_type                  TEXT        NOT NULL CHECK (event_type IN ('market.review.rated', 'market.review.retracted')),
    review_reference            TEXT        NOT NULL,
    organization_id             UUID        NOT NULL,
    payload                     JSONB       NOT NULL,
    occurred_at                 TIMESTAMPTZ NOT NULL,
    status                      TEXT        NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'submitted', 'dead_lettered')),
    attempts                    INTEGER     NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    next_attempt_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
    submitted_at                TIMESTAMPTZ,
    last_error                  TEXT,
    created_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT fk_customer_review_core_signals_review FOREIGN KEY (review_id) REFERENCES customer_reviews (review_id),
    CONSTRAINT ck_customer_review_core_signals_submitted CHECK ((status = 'submitted') = (submitted_at IS NOT NULL))
);

CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_review_core_signals_event ON customer_review_core_signals (event_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_review_core_signals_kind_reference
    ON customer_review_core_signals (event_type, review_reference);
CREATE INDEX IF NOT EXISTS ix_customer_review_core_signals_due
    ON customer_review_core_signals (next_attempt_at, signal_sequence) WHERE status = 'pending';

COMMIT;
