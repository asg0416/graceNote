\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF to_regclass('public.person_identifiers') IS NOT NULL THEN
  RAISE EXCEPTION 'Redundant identifier table remains';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname IN ('public','private') AND p.prokind='f'
     AND pg_get_functiondef(p.oid) ~ '\mperson_identifiers\M') THEN
  RAISE EXCEPTION 'Live function still references retired identifier table';
 END IF;
 IF EXISTS(SELECT 1 FROM public.member_directory md LEFT JOIN public.people p ON p.id=md.person_id
   WHERE p.id IS NULL) THEN RAISE EXCEPTION 'Directory lost canonical person'; END IF;
 RAISE NOTICE 'PASS: identifier mirror and live function dependencies removed; canonical links remain';
END $$;
ROLLBACK;
