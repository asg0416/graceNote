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
INSERT INTO public.account_admin_scopes(account_id,church_id,scope_role) VALUES ('cc000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','church_admin');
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


INSERT INTO public.member_directory(church_id,department_id,full_name,group_name,is_active)
VALUES('aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Synthetic archived directory','Synthetic group',false);
INSERT INTO public.groups(id,church_id,department_id,name) VALUES('dd000000-0000-0000-0000-000000000002','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Synthetic collision group');
CREATE TEMP TABLE rename_periods_before AS SELECT id,person_id,church_id,department_id,group_id,role,status,starts_at,ends_at FROM public.memberships;
GRANT SELECT ON rename_periods_before TO authenticated;
SET LOCAL ROLE anon;
DO $$ BEGIN
 BEGIN
  PERFORM public.rename_member_directory_group_assignments('aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Synthetic group','Forbidden anonymous rename');
  RAISE EXCEPTION 'FAIL: anonymous renamed directories';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: anonymous rename blocked'; END;
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.rename_member_directory_group_assignments('aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Synthetic group','Forbidden leader rename');
  RAISE EXCEPTION 'FAIL: leader renamed group directories';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: non-admin rename denied'; END;
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ DECLARE message text; BEGIN
 UPDATE public.groups SET name='Synthetic renamed group' WHERE id='dd000000-0000-0000-0000-000000000001';
 IF NOT FOUND THEN RAISE EXCEPTION 'FAIL: admin group rename unavailable'; END IF;
 IF (SELECT count(*) FROM public.person_department_directory_read WHERE church_id='aa000000-0000-0000-0000-000000000001' AND group_name='Synthetic renamed group' AND membership_state='current')<>2 THEN
  RAISE EXCEPTION 'FAIL: canonical roster did not reflect group rename'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.member_directory WHERE full_name='Synthetic archived directory' AND group_name='Synthetic group') THEN
  RAISE EXCEPTION 'FAIL: archived label rewritten'; END IF;
 BEGIN
  UPDATE public.groups SET name=' ' WHERE id='dd000000-0000-0000-0000-000000000001';
  RAISE EXCEPTION 'FAIL: blank group name accepted';
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS message=MESSAGE_TEXT;
  IF message<>'Group name cannot be blank.' THEN RAISE EXCEPTION 'FAIL: unexpected rejection %',message; END IF;
 END;
 IF NOT EXISTS(SELECT 1 FROM public.groups WHERE id='dd000000-0000-0000-0000-000000000001' AND name='Synthetic renamed group') THEN
  RAISE EXCEPTION 'FAIL: invalid rename changed group'; END IF;
 BEGIN
  UPDATE public.groups SET name='Synthetic collision group' WHERE id='dd000000-0000-0000-0000-000000000001';
  RAISE EXCEPTION 'FAIL: rename merged distinct group identities';
 EXCEPTION WHEN check_violation OR unique_violation THEN RAISE NOTICE 'PASS: colliding group name denied'; END;
 RAISE NOTICE 'PASS: canonical rename, rejected update rollback, archived projection retained';
END $$;
RESET ROLE;
DO $$ BEGIN
 IF EXISTS((SELECT * FROM rename_periods_before EXCEPT SELECT id,person_id,church_id,department_id,group_id,role,status,starts_at,ends_at FROM public.memberships)
 UNION ALL (SELECT id,person_id,church_id,department_id,group_id,role,status,starts_at,ends_at FROM public.memberships EXCEPT SELECT * FROM rename_periods_before)) THEN
  RAISE EXCEPTION 'FAIL: group rename changed person affiliation periods'; END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
