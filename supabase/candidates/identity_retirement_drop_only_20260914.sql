-- Local replay only: apply the retired-table drops after current DEV function snapshots.
-- Do not reinstall older mirror-sync function bodies from the five-step manifest.
BEGIN;

DO $$
BEGIN
  IF to_regclass('public.person_identifiers') IS NULL
     OR to_regclass('public.member_profiles') IS NULL THEN
    RAISE EXCEPTION 'Expected identity mirror tables are not present';
  END IF;
END;
$$;

DROP TABLE public.person_identifiers RESTRICT;
DROP TABLE public.member_profiles RESTRICT;
DROP FUNCTION public.set_person_identifier_church_context() RESTRICT;
DROP FUNCTION public.set_member_profile_church_context() RESTRICT;

COMMIT;
