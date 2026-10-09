\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF to_regclass('public.member_profiles') IS NOT NULL OR to_regclass('public.person_identifiers') IS NOT NULL THEN
  RAISE EXCEPTION 'FAIL redundant identity tables remain';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname IN ('public','private') AND p.prokind='f'
   AND pg_get_functiondef(p.oid) ~* '\m(from|join|into|update|table)\s+(public\.)?member_profiles\M') THEN
  RAISE EXCEPTION 'FAIL function still depends on member mirror';
 END IF;
 IF to_regprocedure('public.set_member_profile_church_context()') IS NOT NULL
    OR to_regprocedure('public.set_person_identifier_church_context()') IS NOT NULL THEN
  RAISE EXCEPTION 'FAIL retired identity context functions remain';
 END IF;
 IF EXISTS(SELECT 1 FROM public.member_directory md LEFT JOIN public.people p ON p.id=md.person_id WHERE p.id IS NULL) THEN
  RAISE EXCEPTION 'FAIL canonical directory person missing';
 END IF;
END $$;
ROLLBACK;
