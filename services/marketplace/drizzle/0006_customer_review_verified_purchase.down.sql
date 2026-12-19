-- Refuses to drop the purchase anchor once a review carries one: it is the only
-- server-side proof that the review rests on a completed order (CLM-0765), and
-- the window anchor is what stops retract-then-resubmit from reopening the window.
DO $guard$
BEGIN
    IF EXISTS (SELECT 1 FROM customer_reviews WHERE order_public_id IS NOT NULL) THEN
        RAISE EXCEPTION 'refusing to roll back 0006_customer_review_verified_purchase: reviews anchored to orders exist (export them first; CLM-0765)';
    END IF;
END
$guard$;
DROP INDEX IF EXISTS ix_customer_reviews_reviewer_window;
DROP INDEX IF EXISTS ux_customer_reviews_active_order;
ALTER TABLE customer_reviews DROP COLUMN IF EXISTS revision_window_started_at;
ALTER TABLE customer_reviews DROP COLUMN IF EXISTS order_public_id;
