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


SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ DECLARE first_row public.member_directory; second_row public.member_directory; same_row public.member_directory; BEGIN
 first_row:=public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic shared contact',p_phone=>'01000000091',p_group_name=>'Synthetic group');
 second_row:=public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic shared contact',p_phone=>'010-0000-0091',p_group_name=>'Synthetic group');
 IF first_row.person_id=second_row.person_id OR first_row.id=second_row.id THEN RAISE EXCEPTION 'FAIL: shared contact merged independent people'; END IF;
 same_row:=public.upsert_member_person_membership(p_person_id=>first_row.person_id,p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic shared contact',p_phone=>'01000000091',p_group_name=>'Synthetic group');
 IF same_row.id<>first_row.id THEN RAISE EXCEPTION 'FAIL: explicit person assignment duplicated'; END IF;
 same_row:=public.upsert_member_person_membership(p_person_id=>first_row.person_id,p_church_id=>first_row.church_id,p_department_id=>first_row.department_id,p_full_name=>'Synthetic updated contact',p_phone=>'01000000093',p_group_name=>'Synthetic group');
 IF same_row.id<>first_row.id OR same_row.phone<>'01000000093' THEN RAISE EXCEPTION 'FAIL: explicit person contact edit did not reuse assignment'; END IF;
 BEGIN
  INSERT INTO public.member_directory(church_id,department_id,person_id,full_name,phone,group_name)
  VALUES(first_row.church_id,first_row.department_id,first_row.person_id,'Synthetic changed name','01000000092','Synthetic group');
  RAISE EXCEPTION 'FAIL: changed contact bypassed person assignment uniqueness';
 EXCEPTION WHEN unique_violation THEN RAISE NOTICE 'PASS: person assignment uniqueness survives changed contact'; END;
 RAISE NOTICE 'PASS: same name and normalized contact remain distinct people; explicit reuse is stable';
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
