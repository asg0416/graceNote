-- Run only against an isolated local clone. All fixtures are synthetic and rolled back.
\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;
INSERT INTO public.churches(id, name) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'Synthetic church A'),
 ('aa000000-0000-0000-0000-000000000002', 'Synthetic church B');
INSERT INTO public.departments(id, church_id, name) VALUES
 ('bb000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic department A'),
 ('bb000000-0000-0000-0000-000000000002', 'aa000000-0000-0000-0000-000000000002', 'Synthetic department B');
INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
 ('cc000000-0000-0000-0000-000000000001', 'boundary-admin@example.invalid', '{"full_name":"Synthetic admin"}'),
 ('cc000000-0000-0000-0000-000000000002', 'boundary-leader@example.invalid', '{"full_name":"Synthetic leader"}'),
 ('cc000000-0000-0000-0000-000000000003', 'boundary-member@example.invalid', '{"full_name":"Synthetic member"}');
UPDATE public.profiles SET church_id = 'aa000000-0000-0000-0000-000000000001',
 department_id = 'bb000000-0000-0000-0000-000000000001', is_onboarding_complete = true
 WHERE id IN ('cc000000-0000-0000-0000-000000000001', 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000003');
UPDATE public.profiles SET role = 'admin', admin_status = 'approved'
 WHERE id = 'cc000000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF to_regclass('public.account_admin_scopes') IS NOT NULL THEN
  INSERT INTO public.account_admin_scopes(account_id,church_id,scope_role)
  VALUES ('cc000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','church_admin');
 END IF;
END $$;

INSERT INTO public.groups(id, church_id, department_id, name) VALUES
 ('dd000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic group');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic leader', 'Synthetic group', 'cc000000-0000-0000-0000-000000000002', 'leader');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic member', 'Synthetic group', 'cc000000-0000-0000-0000-000000000003', 'member');
INSERT INTO public.people(id, church_id, display_name) VALUES
 ('ee000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic outside person');

INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES ('cc000000-0000-0000-0000-000000000009','link-empty@example.invalid','{"full_name":"Synthetic outside person"}');
UPDATE public.profiles SET church_id='aa000000-0000-0000-0000-000000000001',full_name='Synthetic outside person',phone='01000000091' WHERE id='cc000000-0000-0000-0000-000000000009';
INSERT INTO public.member_directory(id,church_id,department_id,person_id,full_name,phone,group_name)
VALUES('ff000000-0000-0000-0000-000000000009','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','ee000000-0000-0000-0000-000000000001','Synthetic outside person','01000000091','Synthetic group');
CREATE TEMP TABLE old_account_person AS SELECT person_id FROM public.profiles WHERE id='cc000000-0000-0000-0000-000000000009';
INSERT INTO public.weeks(id,church_id,week_date) VALUES('ff100000-0000-0000-0000-000000000009','aa000000-0000-0000-0000-000000000001','2026-09-06');
INSERT INTO public.prayer_entries(id,week_id,group_id,person_id,member_id,content,status)
SELECT 'ff200000-0000-0000-0000-000000000009','ff100000-0000-0000-0000-000000000009','dd000000-0000-0000-0000-000000000001',person_id,'cc000000-0000-0000-0000-000000000009','Synthetic existing account history','draft' FROM old_account_person;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000009","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  UPDATE public.profiles SET person_id='ee000000-0000-0000-0000-000000000001' WHERE id='cc000000-0000-0000-0000-000000000009';
  RAISE EXCEPTION 'FAIL: direct profile edit detached existing prayer history';
 EXCEPTION WHEN insufficient_privilege THEN
  IF SQLERRM <> 'Existing person history cannot be detached through a profile edit.' THEN RAISE EXCEPTION 'FAIL: direct history guard did not fire: %', SQLERRM; END IF;
  RAISE NOTICE 'PASS: direct profile edit cannot detach old person history'; END;
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.link_member_account('ff000000-0000-0000-0000-000000000009','cc000000-0000-0000-0000-000000000009');
  RAISE EXCEPTION 'FAIL: existing history silently merged';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: existing history requires reviewed merge'; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000009') THEN RAISE EXCEPTION 'FAIL: refused merge deleted prayer'; END IF;
END $$;
DELETE FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000009';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000009","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.link_member_account('ff000000-0000-0000-0000-000000000009',auth.uid());
  RAISE EXCEPTION 'FAIL: ordinary account linked without admin';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: ordinary account cannot use administrator linking'; END;
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
SELECT public.link_member_account('ff000000-0000-0000-0000-000000000009','cc000000-0000-0000-0000-000000000009');
RESET ROLE;
SELECT p.person_id AS profile_person,md.person_id AS directory_person,pe.primary_profile_id
 FROM public.profiles p JOIN public.member_directory md ON md.profile_id=p.id JOIN public.people pe ON pe.id=md.person_id
 WHERE p.id='cc000000-0000-0000-0000-000000000009';
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.member_directory md JOIN public.profiles p ON p.id=md.profile_id WHERE p.id='cc000000-0000-0000-0000-000000000009' AND md.person_id IS DISTINCT FROM p.person_id) THEN RAISE EXCEPTION 'FAIL: split identity remains'; END IF;
 IF EXISTS(SELECT 1 FROM public.people WHERE id IN(SELECT person_id FROM old_account_person)) THEN RAISE EXCEPTION 'FAIL: empty provisional person remains'; END IF;
 RAISE NOTICE 'PASS: account and directory point to same person; empty provisional identity removed';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
