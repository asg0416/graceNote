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
INSERT INTO public.account_admin_scopes(account_id,church_id,department_id,scope_role)
VALUES ('cc000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','department_pastor');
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

SET LOCAL ROLE anon;
DO $$ BEGIN
 BEGIN
  PERFORM public.set_person_department_active_status('ee000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001',false);
  RAISE EXCEPTION 'FAIL anonymous lifecycle mutation';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;

CREATE TEMP TABLE lifecycle_target AS SELECT id,person_id FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000003' AND church_id='aa000000-0000-0000-0000-000000000001';
CREATE TEMP TABLE lifecycle_periods_before AS SELECT id,person_id,group_id,starts_at,ends_at,status FROM public.memberships WHERE person_id=(SELECT person_id FROM lifecycle_target);
CREATE TEMP TABLE lifecycle_people_before AS SELECT to_jsonb(p) AS data FROM public.people p WHERE id=(SELECT person_id FROM lifecycle_target);
CREATE TEMP TABLE lifecycle_details_before AS SELECT
 (SELECT jsonb_agg(jsonb_build_object('person_id',p.person_id,'name',p.full_name,'phone',p.phone,'notes',p.notes,'avatar',p.avatar_url) ORDER BY p.id) FROM public.member_directory p WHERE person_id=(SELECT person_id FROM lifecycle_target)) AS profiles;
GRANT SELECT ON lifecycle_target,lifecycle_periods_before,lifecycle_people_before TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.set_member_directory_active_status((SELECT id FROM lifecycle_target),false);
  RAISE EXCEPTION 'FAIL ordinary member changed activation';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_person_department_active_status((SELECT person_id FROM lifecycle_target),'aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001',false);
  RAISE EXCEPTION 'FAIL ordinary member archived affiliation';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.restore_person_department_affiliation((SELECT person_id FROM lifecycle_target),'aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001',null);
  RAISE EXCEPTION 'FAIL ordinary member restored affiliation';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ BEGIN
 PERFORM public.set_member_directory_active_status((SELECT id FROM lifecycle_target),false);
 IF (SELECT is_active FROM public.member_directory WHERE id=(SELECT id FROM lifecycle_target)) IS DISTINCT FROM false THEN RAISE EXCEPTION 'FAIL leader deactivation'; END IF;
 IF EXISTS(SELECT 1 FROM lifecycle_periods_before b LEFT JOIN public.memberships m ON m.id=b.id
   WHERE m.id IS NULL OR m.person_id IS DISTINCT FROM b.person_id OR m.group_id IS DISTINCT FROM b.group_id OR m.starts_at IS DISTINCT FROM b.starts_at
    OR (b.status='active' AND (m.status<>'inactive' OR m.ends_at IS NULL))
    OR (b.ends_at IS NOT NULL AND m.ends_at IS DISTINCT FROM b.ends_at)) THEN RAISE EXCEPTION 'FAIL affiliation history changed'; END IF;
 IF (SELECT count(*) FROM public.memberships WHERE person_id=(SELECT person_id FROM lifecycle_target))<>(SELECT count(*) FROM lifecycle_periods_before) THEN RAISE EXCEPTION 'FAIL extra legacy affiliation created'; END IF;

 BEGIN
  PERFORM public.set_person_department_active_status((SELECT person_id FROM lifecycle_target),'aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001',false);
  RAISE EXCEPTION 'FAIL leader department archive';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT to_jsonb(p) FROM public.people p WHERE id=(SELECT person_id FROM lifecycle_target)) IS DISTINCT FROM (SELECT data FROM lifecycle_people_before) THEN RAISE EXCEPTION 'FAIL unchanged identity rewritten'; END IF;
 IF (SELECT jsonb_agg(jsonb_build_object('person_id',p.person_id,'name',p.full_name,'phone',p.phone,'notes',p.notes,'avatar',p.avatar_url) ORDER BY p.id) FROM public.member_directory p WHERE person_id=(SELECT person_id FROM lifecycle_target)) IS DISTINCT FROM (SELECT profiles FROM lifecycle_details_before) THEN RAISE EXCEPTION 'FAIL member profile rewritten'; END IF;
END $$;
-- Restoration must work even when the obsolete profile mirror is absent.
DO $$ BEGIN IF to_regclass('public.member_profiles') IS NOT NULL THEN RAISE EXCEPTION 'Legacy profile mirror is still present'; END IF; END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ BEGIN
 PERFORM public.set_member_directory_active_status((SELECT id FROM lifecycle_target),true);
 IF (SELECT is_active FROM public.member_directory WHERE id=(SELECT id FROM lifecycle_target)) IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL admin reactivation'; END IF;
 PERFORM public.set_person_department_active_status((SELECT person_id FROM lifecycle_target),'aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001',false);
 PERFORM public.restore_person_department_affiliation((SELECT person_id FROM lifecycle_target),'aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','{}'::uuid[]);
 IF (SELECT is_active FROM public.member_directory WHERE id=(SELECT id FROM lifecycle_target)) IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL admin department restore'; END IF;
 BEGIN
  PERFORM public.set_person_department_active_status((SELECT person_id FROM lifecycle_target),'aa000000-0000-0000-0000-000000000002','bb000000-0000-0000-0000-000000000002',false);
  RAISE EXCEPTION 'FAIL other church archive';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE x regprocedure; BEGIN
 FOREACH x IN ARRAY ARRAY['public.set_member_directory_active_status(uuid,boolean)'::regprocedure,'public.set_person_department_active_status(uuid,uuid,uuid,boolean)'::regprocedure,'public.restore_person_department_affiliation(uuid,uuid,uuid,uuid[])'::regprocedure] LOOP
  IF has_function_privilege('anon',x,'EXECUTE') THEN RAISE EXCEPTION 'FAIL anonymous execute %',x; END IF;
 END LOOP;
END $$;
ROLLBACK;
