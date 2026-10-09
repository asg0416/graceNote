-- Roll back only the additive canonical move RPC from
-- candidates/move_person_membership_to_group.sql.
\set ON_ERROR_STOP on

BEGIN;

DO $guard$
DECLARE
  v_signature regprocedure := to_regprocedure(
    'public.move_person_membership_to_group(uuid,uuid,date,uuid)'
  );
  v_comment text;
BEGIN
  IF v_signature IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42704',
      MESSAGE = 'move_person_membership_to_group is not installed.';
  END IF;

  v_comment := obj_description(v_signature::oid, 'pg_proc');
  IF v_comment IS DISTINCT FROM
      'Canonical person membership move v3: same-church period split, cross-department scope, explicit target departments, unassigned transitions, and explicit season synchronization.'
  THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'The installed move RPC is not the guarded candidate version.';
  END IF;
END
$guard$;

DROP FUNCTION public.move_person_membership_to_group(uuid,uuid,date,uuid);

COMMIT;
