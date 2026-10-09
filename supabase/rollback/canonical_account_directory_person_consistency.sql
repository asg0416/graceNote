-- Exact rollback for canonical_account_directory_person_consistency.sql.
-- Restores the function captured from the isolated local clone before the
-- candidate. Triggers, ACLs, and projection writes are untouched.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE
  v_definition text;
BEGIN
  SELECT pg_get_functiondef('public.check_account_directory_person_consistency()'::regprocedure)
    INTO v_definition;
  IF position('public.member_directory' IN lower(v_definition)) > 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical consistency candidate is not applied or rollback source is stale';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.check_account_directory_person_consistency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF TG_TABLE_NAME='profiles' THEN
  IF EXISTS(SELECT 1 FROM public.member_directory md JOIN public.profiles p ON p.id=md.profile_id
    WHERE p.id=NEW.id AND md.person_id IS DISTINCT FROM p.person_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account and directory person links must match.';
  END IF;
 ELSE
  IF EXISTS(SELECT 1 FROM public.member_directory md JOIN public.profiles p ON p.id=md.profile_id
    WHERE md.id=NEW.id AND md.person_id IS DISTINCT FROM p.person_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Use the explicit account linking workflow.';
  END IF;
 END IF;
 RETURN NULL;
END;
$function$

;

DO $verify$
DECLARE
  v_definition text;
  v_md_occurrences integer;
BEGIN
  SELECT pg_get_functiondef('public.check_account_directory_person_consistency()'::regprocedure)
    INTO v_definition;
  v_md_occurrences := (length(lower(v_definition))
    - length(replace(lower(v_definition), 'public.member_directory', '')))
    / length('public.member_directory');
  IF v_md_occurrences <> 2 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'exact consistency rollback did not restore the two captured legacy joins';
  END IF;
  IF v_definition ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'rollback restored an unexpected retired dependency';
  END IF;
  RAISE NOTICE 'PASS: exact consistency guard rollback restored the captured definition.';
END
$verify$;

COMMIT;
