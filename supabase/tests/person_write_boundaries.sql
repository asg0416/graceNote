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

SET LOCAL ROLE anon;
DO $$ BEGIN
 BEGIN
  PERFORM public.phase2_upsert_person('aa000000-0000-0000-0000-000000000001',NULL,NULL,NULL,'Forbidden',NULL);
  RAISE EXCEPTION 'FAIL: anonymous internal RPC succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: anonymous internal RPC blocked'; END;
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
DO $$ BEGIN
 BEGIN
  UPDATE public.profiles SET is_master = true WHERE id = auth.uid();
  RAISE EXCEPTION 'FAIL: self master escalation succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: self master escalation blocked'; END;
 BEGIN
  UPDATE public.profiles SET role = 'admin', admin_status = 'approved' WHERE id = auth.uid();
  RAISE EXCEPTION 'FAIL: self admin approval succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: self admin approval blocked'; END;
 BEGIN
  UPDATE public.group_members SET role_in_group = 'leader' WHERE profile_id = auth.uid();
  RAISE EXCEPTION 'FAIL: self leader escalation succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: self leader escalation blocked'; END;
 UPDATE public.profiles SET push_prayer_enabled = false, full_name = 'Synthetic member edited' WHERE id = auth.uid();
 IF NOT FOUND THEN RAISE EXCEPTION 'FAIL: ordinary profile edit missing'; END IF;
 RAISE NOTICE 'PASS: ordinary profile and preference update';
 BEGIN
  PERFORM public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Forbidden',p_group_name=>'Synthetic group');
  RAISE EXCEPTION 'FAIL: ordinary member write succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: ordinary member write blocked'; END;
 BEGIN
  PERFORM public.phase2_upsert_person('aa000000-0000-0000-0000-000000000001',NULL,NULL,NULL,'Forbidden',NULL);
  RAISE EXCEPTION 'FAIL: authenticated internal RPC succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: authenticated internal RPC blocked'; END;
END $$;

SELECT set_config('request.jwt.claims', '{"sub":"cc000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $$ DECLARE v_row public.member_directory; BEGIN
 v_row := public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic new member',p_group_name=>'Synthetic group');
 IF v_row.id IS NULL OR v_row.person_id IS NULL THEN RAISE EXCEPTION 'FAIL: leader create'; END IF;
 v_row := public.upsert_member_person_membership(p_member_directory_id=>v_row.id,p_full_name=>'Synthetic edited member');
 IF v_row.full_name <> 'Synthetic edited member' THEN RAISE EXCEPTION 'FAIL: leader edit'; END IF;
 RAISE NOTICE 'PASS: leader create and edit';
 BEGIN
  UPDATE public.profiles SET person_id=v_row.person_id WHERE id=auth.uid();
  RAISE EXCEPTION 'FAIL: leader claimed unverified person through profile';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: leader cannot claim unverified person through profile'; END;

 BEGIN
  PERFORM public.upsert_member_person_membership(p_member_directory_id=>v_row.id,p_group_name=>'Other group');
  RAISE EXCEPTION 'FAIL: leader moved member outside scope';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: leader destination scope enforced'; END;
 BEGIN
  PERFORM public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Forbidden overwrite',p_group_name=>'Synthetic group',p_person_id=>'ee000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: unrelated person accepted on new directory';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: new directory cannot hijack outside person'; END;
 BEGIN
  PERFORM public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Forbidden profile overwrite',p_group_name=>'Synthetic group',p_profile_id=>'cc000000-0000-0000-0000-000000000004');
  RAISE EXCEPTION 'FAIL: unrelated profile accepted on new directory';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: profile ID alias cannot hijack outside person'; END;
 BEGIN
  INSERT INTO public.member_directory(church_id,department_id,full_name,group_name,person_id)
  VALUES ('aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Forbidden direct write','Synthetic group','ee000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: direct directory insert hijacked person';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: direct directory insert cannot hijack person'; END;
 BEGIN
  UPDATE public.member_directory SET person_id='ee000000-0000-0000-0000-000000000001' WHERE id=v_row.id;
  RAISE EXCEPTION 'FAIL: direct directory update replaced identity';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: direct directory identity replacement blocked'; END;
END $$;

SELECT set_config('request.jwt.claims', '{"sub":"cc000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $$ DECLARE v_row public.member_directory; BEGIN
 v_row := public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic unassigned member');
 IF v_row.id IS NULL THEN RAISE EXCEPTION 'FAIL: admin unassigned create'; END IF;
 RAISE NOTICE 'PASS: admin unassigned create';
 BEGIN
  PERFORM public.upsert_member_person_membership(p_member_directory_id=>v_row.id,p_person_id=>v_row.person_id,p_profile_id=>'cc000000-0000-0000-0000-000000000003');
  RAISE EXCEPTION 'FAIL: unrelated canonical person linked by ordinary member update';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: administrator must use explicit account link instead of creating split identity'; END;
 BEGIN
  PERFORM public.upsert_member_person_membership(p_member_directory_id=>v_row.id,p_department_id=>'bb000000-0000-0000-0000-000000000002');
  RAISE EXCEPTION 'FAIL: cross-church department accepted';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: department church mismatch blocked'; END;
 BEGIN
  PERFORM public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000002',p_department_id=>'bb000000-0000-0000-0000-000000000002',p_full_name=>'Forbidden');
  RAISE EXCEPTION 'FAIL: cross-church admin write succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: admin tenant scope enforced'; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims', '{}', true);
DO $$ DECLARE v_person uuid; BEGIN
 v_person := public.phase2_upsert_person('aa000000-0000-0000-0000-000000000001',NULL,NULL,NULL,'Synthetic person',NULL);
 BEGIN
  PERFORM public.phase2_upsert_person('aa000000-0000-0000-0000-000000000002',v_person,NULL,NULL,'Forbidden',NULL);
  RAISE EXCEPTION 'FAIL: cross-church identity overwrite succeeded';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: cross-church identity overwrite blocked'; END;
END $$;
-- A real legacy-row deletion must preserve the person's historical membership.
CREATE TEMP TABLE deleted_directory_membership AS
 SELECT m.id,m.person_id,m.starts_at FROM public.memberships m
 JOIN public.member_directory md ON md.id=m.legacy_member_directory_id
 WHERE md.full_name='Synthetic leader' AND md.church_id='aa000000-0000-0000-0000-000000000001';
DELETE FROM public.member_directory WHERE full_name='Synthetic leader'
 AND church_id='aa000000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM deleted_directory_membership) THEN RAISE EXCEPTION 'Missing history fixture'; END IF;
 IF EXISTS (SELECT 1 FROM deleted_directory_membership b LEFT JOIN public.memberships m ON m.id=b.id
 WHERE m.id IS NULL OR m.person_id<>b.person_id OR m.starts_at<>b.starts_at OR m.ends_at IS NULL) THEN
 RAISE EXCEPTION 'FAIL: deleting directory damaged person history'; END IF;
 IF EXISTS (SELECT 1 FROM public.group_members gm WHERE gm.member_directory_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.member_directory md WHERE md.id=gm.member_directory_id)) THEN
 RAISE EXCEPTION 'FAIL: new orphan reference created'; END IF;
 RAISE NOTICE 'PASS: deleted legacy directory retains canonical history without a dangling link';
END $$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
