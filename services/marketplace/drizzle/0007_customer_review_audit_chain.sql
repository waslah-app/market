-- CLM-0765 (owner directive §5.2: tamper-evident audit trail for store reviews), with the
-- erasure path from review F1 (round 26, under CLM-0765).
--  * Every review has a random 32-byte commit_salt (hex), set by a trigger. Each personal value
--    (reviewer id, order reference, every body, the reviewer-actor id) is committed as
--    sha256(salt || value).
--  * customer_reviews.genesis_hash and the per-review chain customer_review_revisions.prev_hash /
--    entry_hash (revision 2 links to the genesis) hash the commitments, never the raw values. All
--    of them are computed by triggers; identity and genesis are immutable and rows are never deleted
--    (retraction is a status). Revisions are append-only for every role.
--  * customer_review_erase_reviewer(public_id): the single erasure path. It nulls the personal
--    values and the salt, and sets erased_at. The chain stays verifiable over the commitments, and
--    without the salt a commitment cannot be tested against a guessed value. SECURITY INVOKER, no new
--    role (owner decision, round 8: option (b), consistent with infra/db/roles/least-privilege.sql):
--    it runs only as the table owner (the migrator, an operator job); any other caller gets 42501.
--    EXECUTE revoked from PUBLIC, search_path pinned. Idempotent.
--  * customer_review_audit_problems(): recomputes everything and returns one row per broken link,
--    gap, discontinuity, current-state mismatch, commitment mismatch, missing salt or erasure residue
--    (empty = intact).
-- Limits: the table owner (migrator) can still disable triggers or rewrite the whole chain;
-- detecting that needs an external anchor (not built here). TRUNCATE is not a row event; the runtime
-- role has no TRUNCATE grant (CLM-0779). Which Core event triggers erasure, and whether a retention
-- basis replaces it, is an owner decision (ADR-078).
-- Backfill-safe: additive columns, backfilled from the existing rows in order.
-- @wasla-upgrade-proof: all-non-baseline

ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS genesis_hash TEXT CHECK (genesis_hash ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS reviewer_commit TEXT CHECK (reviewer_commit ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS order_commit TEXT CHECK (order_commit ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS initial_body_commit TEXT CHECK (initial_body_commit ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS erased_at TIMESTAMPTZ;
--> statement-breakpoint
ALTER TABLE customer_reviews ADD COLUMN IF NOT EXISTS commit_salt TEXT CHECK (commit_salt ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_reviews ALTER COLUMN reviewer_public_id DROP NOT NULL;
--> statement-breakpoint
ALTER TABLE customer_reviews DROP CONSTRAINT IF EXISTS ck_customer_reviews_erasure_shape;
--> statement-breakpoint
ALTER TABLE customer_reviews ADD CONSTRAINT ck_customer_reviews_erasure_shape CHECK (
    (erased_at IS NULL AND reviewer_public_id IS NOT NULL)
    OR (erased_at IS NOT NULL AND reviewer_public_id IS NULL AND order_public_id IS NULL AND body IS NULL
        AND commit_salt IS NULL));
--> statement-breakpoint
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS prev_hash TEXT CHECK (prev_hash ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS entry_hash TEXT CHECK (entry_hash ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS actor_commit TEXT CHECK (actor_commit ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS previous_body_commit TEXT CHECK (previous_body_commit ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_review_revisions ADD COLUMN IF NOT EXISTS new_body_commit TEXT CHECK (new_body_commit ~ '^[0-9a-f]{64}$');
--> statement-breakpoint
ALTER TABLE customer_review_revisions ALTER COLUMN actor_public_id DROP NOT NULL;
--> statement-breakpoint
ALTER TABLE customer_review_revisions DROP CONSTRAINT IF EXISTS ck_customer_review_revisions_erased_actor;
--> statement-breakpoint
ALTER TABLE customer_review_revisions ADD CONSTRAINT ck_customer_review_revisions_erased_actor
    CHECK (actor_public_id IS NOT NULL OR actor_type = 'reviewer');
--> statement-breakpoint
CREATE OR REPLACE FUNCTION customer_review_ts(at TIMESTAMPTZ) RETURNS TEXT
    LANGUAGE sql STABLE STRICT
    AS $fn$ SELECT to_char(at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') $fn$;
--> statement-breakpoint
CREATE OR REPLACE FUNCTION customer_review_commit(p_salt TEXT, p_value TEXT) RETURNS TEXT
    LANGUAGE sql IMMUTABLE
    AS $fn$
    SELECT CASE WHEN p_value IS NULL THEN NULL
                ELSE encode(sha256(decode(p_salt, 'hex') || convert_to(p_value, 'UTF8')), 'hex') END
    $fn$;
--> statement-breakpoint
CREATE OR REPLACE FUNCTION customer_review_new_salt() RETURNS TEXT
    LANGUAGE sql VOLATILE
    AS $fn$ SELECT encode(sha256(convert_to(gen_random_uuid()::text || gen_random_uuid()::text || clock_timestamp()::text, 'UTF8')), 'hex') $fn$;
--> statement-breakpoint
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
--> statement-breakpoint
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
--> statement-breakpoint
-- True only inside customer_review_erase_reviewer(): the transaction-local flag is set AND the
-- statement runs as the table owner (the function is SECURITY INVOKER and refuses any other caller).
-- A runtime role that sets the flag itself is still not the owner, so it gains nothing.
CREATE OR REPLACE FUNCTION customer_review_erasure_context() RETURNS BOOLEAN
    LANGUAGE sql STABLE
    AS $fn$
    SELECT coalesce(current_setting('wasla.customer_review_erasure', true), '') = 'on'
       AND current_user = (SELECT pg_get_userbyid(c.relowner) FROM pg_class c WHERE c.oid = 'customer_reviews'::regclass)
    $fn$;
--> statement-breakpoint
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
--> statement-breakpoint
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
--> statement-breakpoint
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
--> statement-breakpoint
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
--> statement-breakpoint
REVOKE ALL ON FUNCTION customer_review_erase_reviewer(TEXT) FROM PUBLIC;
--> statement-breakpoint
-- Review round 27 (CLM-0765 F1): the search_path is pinned to the schema the function is created in,
-- then pg_temp last, so no temporary object can shadow a table or function it resolves. No role is
-- created and no EXECUTE is granted (owner decision, round 8, option (b)): the migrator has no
-- CREATEROLE under infra/db/roles/least-privilege.sql (CLM-0779), and the owner calls its own function.
DO $erasure$
BEGIN
    EXECUTE format('ALTER FUNCTION customer_review_erase_reviewer(TEXT) SET search_path = %I, pg_temp', current_schema());
END
$erasure$;
--> statement-breakpoint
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
--> statement-breakpoint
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
--> statement-breakpoint
ALTER TABLE customer_reviews ALTER COLUMN genesis_hash SET NOT NULL;
--> statement-breakpoint
ALTER TABLE customer_reviews ALTER COLUMN reviewer_commit SET NOT NULL;
--> statement-breakpoint
ALTER TABLE customer_review_revisions ALTER COLUMN prev_hash SET NOT NULL;
--> statement-breakpoint
ALTER TABLE customer_review_revisions ALTER COLUMN entry_hash SET NOT NULL;
--> statement-breakpoint
ALTER TABLE customer_review_revisions ALTER COLUMN actor_commit SET NOT NULL;
--> statement-breakpoint
-- One trigger per event: each catalog row then has its own name (deterministic parity order).
--> statement-breakpoint
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_insert ON customer_reviews;
--> statement-breakpoint
CREATE TRIGGER trg_customer_reviews_seal_insert
    BEFORE INSERT ON customer_reviews
    FOR EACH ROW EXECUTE FUNCTION customer_reviews_seal();
--> statement-breakpoint
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_update ON customer_reviews;
--> statement-breakpoint
CREATE TRIGGER trg_customer_reviews_seal_update
    BEFORE UPDATE ON customer_reviews
    FOR EACH ROW EXECUTE FUNCTION customer_reviews_seal();
--> statement-breakpoint
DROP TRIGGER IF EXISTS trg_customer_reviews_seal_delete ON customer_reviews;
--> statement-breakpoint
CREATE TRIGGER trg_customer_reviews_seal_delete
    BEFORE DELETE ON customer_reviews
    FOR EACH ROW EXECUTE FUNCTION customer_reviews_seal();
--> statement-breakpoint
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_insert ON customer_review_revisions;
--> statement-breakpoint
CREATE TRIGGER trg_customer_review_revisions_chain_insert
    BEFORE INSERT ON customer_review_revisions
    FOR EACH ROW EXECUTE FUNCTION customer_review_revisions_chain();
--> statement-breakpoint
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_update ON customer_review_revisions;
--> statement-breakpoint
CREATE TRIGGER trg_customer_review_revisions_chain_update
    BEFORE UPDATE ON customer_review_revisions
    FOR EACH ROW EXECUTE FUNCTION customer_review_revisions_chain();
--> statement-breakpoint
DROP TRIGGER IF EXISTS trg_customer_review_revisions_chain_delete ON customer_review_revisions;
--> statement-breakpoint
CREATE TRIGGER trg_customer_review_revisions_chain_delete
    BEFORE DELETE ON customer_review_revisions
    FOR EACH ROW EXECUTE FUNCTION customer_review_revisions_chain();
