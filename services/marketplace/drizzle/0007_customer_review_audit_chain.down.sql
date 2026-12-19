-- Refuses to drop the audit chain while reviews exist: the hashes are the only
-- tamper evidence for those rows (CLM-0765). Export and verify them first.
DO $guard$
BEGIN
    IF EXISTS (SELECT 1 FROM customer_reviews) THEN
        RAISE EXCEPTION 'refusing to roll back 0007_customer_review_audit_chain: customer reviews exist (export and verify customer_review_audit_problems() first; CLM-0765)';
    END IF;
END
$guard$;
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_delete ON customer_review_revisions;
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_update ON customer_review_revisions;
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_insert ON customer_review_revisions;
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_delete ON customer_reviews;
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_update ON customer_reviews;
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_insert ON customer_reviews;
DROP FUNCTION IF EXISTS customer_review_erase_reviewer(TEXT);
-- The cluster-wide role wasla_review_eraser is kept (other databases may use it); only its usage of
-- this schema is revoked. Dropping the function above dropped its EXECUTE grant.
DO $eraser$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'wasla_review_eraser') THEN
        EXECUTE format('REVOKE USAGE ON SCHEMA %I FROM wasla_review_eraser', current_schema());
    END IF;
END
$eraser$;
DROP FUNCTION IF EXISTS customer_review_audit_problems();
DROP FUNCTION IF EXISTS customer_review_revisions_chain();
DROP FUNCTION IF EXISTS customer_reviews_seal();
DROP FUNCTION IF EXISTS customer_review_revision_digest(TEXT, UUID, INTEGER, TEXT, TEXT, TEXT, TEXT, SMALLINT, SMALLINT, TEXT, TEXT, TIMESTAMPTZ);
DROP FUNCTION IF EXISTS customer_review_genesis_digest(UUID, UUID, TEXT, TEXT, TIMESTAMPTZ, SMALLINT, TEXT);
DROP FUNCTION IF EXISTS customer_review_erasure_context();
DROP FUNCTION IF EXISTS customer_review_new_salt();
DROP FUNCTION IF EXISTS customer_review_commit(TEXT, TEXT);
DROP FUNCTION IF EXISTS customer_review_ts(TIMESTAMPTZ);
ALTER TABLE customer_review_revisions DROP CONSTRAINT IF EXISTS ck_customer_review_revisions_erased_actor;
ALTER TABLE customer_review_revisions ALTER COLUMN actor_public_id SET NOT NULL;
ALTER TABLE customer_review_revisions DROP COLUMN IF EXISTS new_body_commit;
ALTER TABLE customer_review_revisions DROP COLUMN IF EXISTS previous_body_commit;
ALTER TABLE customer_review_revisions DROP COLUMN IF EXISTS actor_commit;
ALTER TABLE customer_reviews DROP CONSTRAINT IF EXISTS ck_customer_reviews_erasure_shape;
ALTER TABLE customer_reviews ALTER COLUMN reviewer_public_id SET NOT NULL;
ALTER TABLE customer_reviews DROP COLUMN IF EXISTS erased_at;
ALTER TABLE customer_reviews DROP COLUMN IF EXISTS commit_salt;
ALTER TABLE customer_reviews DROP COLUMN IF EXISTS initial_body_commit;
ALTER TABLE customer_reviews DROP COLUMN IF EXISTS order_commit;
ALTER TABLE customer_reviews DROP COLUMN IF EXISTS reviewer_commit;
ALTER TABLE customer_review_revisions DROP COLUMN IF EXISTS entry_hash;
ALTER TABLE customer_review_revisions DROP COLUMN IF EXISTS prev_hash;
ALTER TABLE customer_reviews DROP COLUMN IF EXISTS genesis_hash;
