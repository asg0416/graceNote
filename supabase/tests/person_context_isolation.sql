\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public, auth TO authenticated;
INSERT INTO public.churches(id,name) VALUES
 ('ac100000-0000-0000-0000-000000000001','Synthetic context A'),
 ('ac100000-0000-0000-0000-000000000002','Synthetic context B');
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('ac200000-0000-0000-0000-000000000001','context-a@example.invalid','{"full_name":"Synthetic viewer A"}'),
 ('ac200000-0000-0000-0000-000000000002','context-b@example.invalid','{"full_name":"Synthetic viewer B"}');
UPDATE public.profiles SET church_id='ac100000-0000-0000-0000-000000000001' WHERE id='ac200000-0000-0000-0000-000000000001';
UPDATE public.profiles SET church_id='ac100000-0000-0000-0000-000000000002' WHERE id='ac200000-0000-0000-0000-000000000002';
INSERT INTO public.people(id,church_id,display_name) VALUES
 ('ac300000-0000-0000-0000-000000000001','ac100000-0000-0000-0000-000000000001','Synthetic moving person');
INSERT INTO public.member_profiles(person_id,full_name,family_name) VALUES
 ('ac300000-0000-0000-0000-000000000001','Synthetic moving person','Synthetic old church detail');
INSERT INTO public.person_identifiers(person_id,kind,value) VALUES
 ('ac300000-0000-0000-0000-000000000001','legacy_directory','synthetic-old-church-identifier');
-- Simulate a future transfer's current-church cache change. Historical contexts stay A.
UPDATE public.people SET church_id='ac100000-0000-0000-0000-000000000002'
 WHERE id='ac300000-0000-0000-0000-000000000001';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"ac200000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.member_profiles WHERE person_id='ac300000-0000-0000-0000-000000000001') THEN
  RAISE EXCEPTION 'FAIL: new church can see old member details'; END IF;
 IF EXISTS(SELECT 1 FROM public.person_identifiers WHERE person_id='ac300000-0000-0000-0000-000000000001') THEN
  RAISE EXCEPTION 'FAIL: new church can see old identifiers'; END IF;
 RAISE NOTICE 'PASS: destination church cannot read original church context';
END $$;
SELECT set_config('request.jwt.claims','{"sub":"ac200000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ BEGIN
 IF (SELECT count(*) FROM public.member_profiles WHERE person_id='ac300000-0000-0000-0000-000000000001')<>1 THEN
  RAISE EXCEPTION 'FAIL: original church lost historical context'; END IF;
 IF (SELECT count(*) FROM public.person_identifiers WHERE person_id='ac300000-0000-0000-0000-000000000001')<>1 THEN
  RAISE EXCEPTION 'FAIL: original church lost identifier context'; END IF;
 RAISE NOTICE 'PASS: original church retains its own context';
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
