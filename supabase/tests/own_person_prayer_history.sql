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
INSERT INTO public.groups(id, church_id, department_id, name) VALUES
 ('dd000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic group');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic leader', 'Synthetic group', 'cc000000-0000-0000-0000-000000000002', 'leader');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic member', 'Synthetic group', 'cc000000-0000-0000-0000-000000000003', 'member');
INSERT INTO public.people(id, church_id, display_name) VALUES
 ('ee000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic outside person');

-- A distinct account with no membership in the leader's management scope.
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES ('cc000000-0000-0000-0000-000000000004','boundary-outside-account@example.invalid','{"full_name":"Synthetic outside account"}');
UPDATE public.profiles SET church_id='aa000000-0000-0000-0000-000000000001' WHERE id='cc000000-0000-0000-0000-000000000004';


SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO public.weeks(id,church_id,week_date) VALUES('af910000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','2026-09-06');
INSERT INTO public.prayer_entries(id,week_id,group_id,person_id,directory_member_id,member_id,author_id,content,status)
SELECT 'af920000-0000-0000-0000-000000000001','af910000-0000-0000-0000-000000000001','dd000000-0000-0000-0000-000000000001',person_id,id,profile_id,profile_id,'Synthetic own old church prayer','published'
FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000003';
INSERT INTO public.prayer_entries(id,week_id,group_id,person_id,directory_member_id,member_id,author_id,content,status)
SELECT 'af920000-0000-0000-0000-000000000002','af910000-0000-0000-0000-000000000001','dd000000-0000-0000-0000-000000000001',person_id,id,profile_id,profile_id,'Synthetic other person prayer','published'
FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000002';
INSERT INTO public.weeks(id,church_id,week_date) VALUES('af910000-0000-0000-0000-000000000002','aa000000-0000-0000-0000-000000000001','2026-08-30');
INSERT INTO public.prayer_entries(id,week_id,group_id,person_id,directory_member_id,member_id,author_id,content,status)
SELECT 'af920000-0000-0000-0000-000000000003','af910000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001',person_id,id,profile_id,profile_id,'Synthetic unpublished own draft','draft'
FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000003';
SELECT public.transfer_person_to_church((SELECT person_id FROM public.profiles WHERE id='cc000000-0000-0000-0000-000000000003'),'aa000000-0000-0000-0000-000000000002','bb000000-0000-0000-0000-000000000002',NULL,'Synthetic own-history transfer');
DELETE FROM public.member_directory WHERE church_id='aa000000-0000-0000-0000-000000000001'
AND person_id=(SELECT person_id FROM public.profiles WHERE id='cc000000-0000-0000-0000-000000000003');
-- The old directory is gone and the new church has no assigned group; history must remain visible.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ DECLARE history jsonb; BEGIN
 SELECT jsonb_agg(item) INTO history FROM public.get_own_person_prayer_history() item;
 IF jsonb_array_length(history)<>1 OR history->0->>'id'<>'af920000-0000-0000-0000-000000000001'
  OR history->0->'weeks'->>'week_date'<>'2026-09-06' THEN
  RAISE EXCEPTION 'FAIL: own old-church history or week date missing, or another person exposed'; END IF;
 RAISE NOTICE 'PASS: own old-church history without current group, other person excluded';
END $$;
SELECT public.request_account_deletion(true);
RESET ROLE;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
UPDATE public.account_deletion_requests SET status='processing' WHERE user_id='cc000000-0000-0000-0000-000000000003';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.get_own_person_prayer_history();
  RAISE EXCEPTION 'FAIL: processing account bypassed history guard';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: erasing account history blocked'; END;
END $$;
RESET ROLE;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims','{"role":"anon"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.get_own_person_prayer_history();
  RAISE EXCEPTION 'FAIL: anonymous history exposed';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: anonymous history blocked'; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
