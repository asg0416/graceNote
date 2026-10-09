-- These trigger functions only belonged to the two removed identity mirrors.
BEGIN;
DO $$ BEGIN
 IF to_regclass('public.member_profiles') IS NOT NULL OR to_regclass('public.person_identifiers') IS NOT NULL THEN
  RAISE EXCEPTION 'Remove identity mirrors before retiring their trigger functions';
 END IF;
END $$;
DROP FUNCTION public.set_member_profile_church_context() RESTRICT;
DROP FUNCTION public.set_person_identifier_church_context() RESTRICT;
COMMIT;
