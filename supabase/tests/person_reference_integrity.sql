\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.profiles pr WHERE pr.person_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.people p WHERE p.id=pr.person_id)) THEN
  RAISE EXCEPTION 'Dangling profile identity remains';
 END IF;
 IF EXISTS (SELECT 1 FROM public.member_directory md WHERE md.person_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.people p WHERE p.id=md.person_id)) THEN
  RAISE EXCEPTION 'Dangling directory identity remains';
 END IF;
 BEGIN
  UPDATE public.profiles SET person_id='ffffffff-ffff-ffff-ffff-ffffffffffff'
  WHERE is_master=true AND church_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Missing platform master fixture'; END IF;
  SET CONSTRAINTS ALL IMMEDIATE;
  RAISE EXCEPTION 'FAIL: dangling profile person accepted';
 EXCEPTION WHEN foreign_key_violation THEN
  RAISE NOTICE 'PASS: nonexistent person rejected at transaction boundary';
 END;
END $$;
ROLLBACK;
