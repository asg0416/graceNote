-- Roll back only the canonical church-transfer RPC from its isolated candidate.
-- Existing canonical tables, history, and helpers are intentionally untouched.
\set ON_ERROR_STOP on

BEGIN;

DO $guard$
DECLARE
  v_signature regprocedure;
  v_comment text;
BEGIN
  v_signature := to_regprocedure(
    'public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text)'
  );
  IF v_signature IS NULL THEN
    RAISE EXCEPTION 'Canonical church-transfer RPC is not installed.';
  END IF;
  v_comment := obj_description(v_signature::oid, 'pg_proc');
  IF v_comment IS DISTINCT FROM
    'Canonical person church transfer v1: closes source periods, inserts a new destination membership, preserves history, and synchronizes the current season.' THEN
    RAISE EXCEPTION 'Refusing to drop an unrecognised canonical church-transfer RPC.';
  END IF;
END
$guard$;

DROP FUNCTION public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text);

COMMIT;
