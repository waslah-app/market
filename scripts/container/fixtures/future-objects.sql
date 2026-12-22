-- Creates objects AFTER least-privilege.sql has run, as the migrator, so the next
-- probe measures the default privileges on objects that did not exist when the
-- setup looked at the catalog. Without this, the default-privilege assertions are
-- only checked as catalog rows; with it, a future table and sequence are measured
-- from the runtime role like any migrated object.
--
-- SET ROLE is used because the connection is the administrative one: the harness
-- never holds the migrator's password, and a superuser may SET ROLE without a
-- membership. Everything below is created by wasla_migrator, so exactly the
-- default privileges declared for that role apply.
SET ROLE wasla_migrator;

CREATE TABLE public.role_probe_future (id bigint PRIMARY KEY, note text);
CREATE SEQUENCE public.role_probe_future_seq;

RESET ROLE;
