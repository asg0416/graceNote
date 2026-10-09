-- Rollback for canonical_person_membership_writer.sql.
-- The RPC is additive and has no callers yet, so dropping it restores the
-- pre-candidate surface without touching canonical data or the old writer.

\set ON_ERROR_STOP on

BEGIN;

DROP FUNCTION IF EXISTS public.upsert_canonical_person_membership(
  uuid, uuid, uuid, uuid, text, text, text, text, text, text,
  date, date, text, text, uuid, uuid, boolean, timestamptz, timestamptz,
  boolean, boolean, boolean
) RESTRICT;

COMMIT;
