-- CLM-0765 (owner directive §5.2, 2026-12-12): a customer review rests on a
-- server-verified completed store order, and retract-then-resubmit must not
-- reopen the self-service revision window.
--  * order_public_id: the delivery-owned store order the review is anchored to.
--    A reference, never a copy of its state; nullable only for rows written
--    before this migration (the service now requires it on every new review).
--  * revision_window_started_at: the window anchor. Backfilled from submitted_at
--    (the old anchor) so existing rows keep exactly the window they had; a review
--    submitted after a retraction inherits the earliest anchor of the reviewer in
--    that store.
--  * ux_customer_reviews_active_order: one active review per order.
-- Backfill-safe: additive columns, backfill is the identity of the previous rule.
-- @wasla-upgrade-proof: all-non-baseline

ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS order_public_id TEXT CHECK (order_public_id IS NULL OR order_public_id ~ '^WS-[0-9]{10}$');
--> statement-breakpoint
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS revision_window_started_at TIMESTAMPTZ;
--> statement-breakpoint
UPDATE customer_reviews SET revision_window_started_at = submitted_at WHERE revision_window_started_at IS NULL;
--> statement-breakpoint
ALTER TABLE customer_reviews ALTER COLUMN revision_window_started_at SET NOT NULL;
--> statement-breakpoint
CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_reviews_active_order
    ON customer_reviews (order_public_id) WHERE status = 'active' AND order_public_id IS NOT NULL;
--> statement-breakpoint
CREATE INDEX IF NOT EXISTS ix_customer_reviews_reviewer_window
    ON customer_reviews (store_id, reviewer_public_id, revision_window_started_at);
