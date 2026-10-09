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
INSERT INTO public.account_admin_scopes(account_id,church_id,scope_role)
 VALUES('cc000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','church_admin');
INSERT INTO public.groups(id, church_id, department_id, name) VALUES
 ('dd000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic group');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic leader', 'Synthetic group', 'cc000000-0000-0000-0000-000000000002', 'leader');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic member', 'Synthetic group', 'cc000000-0000-0000-0000-000000000003', 'member');
INSERT INTO public.people(id, church_id, display_name) VALUES
 ('ee000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic outside person');


UPDATE public.groups SET active_from = public.phase3_week_start((now() at time zone 'Asia/Seoul')::date) + 1
 WHERE id='dd000000-0000-0000-0000-000000000001';
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"cc000000-0000-0000-0000-000000000001"}',true);
SELECT public.register_current_regrouping_season('aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Midweek regression season',public.phase3_week_start((now() at time zone 'Asia/Seoul')::date),NULL);

SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO public.memberships(id,person_id,church_id,department_id,group_id,role,status,starts_at)
VALUES('fa000000-0000-0000-0000-000000000001','ee000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','dd000000-0000-0000-0000-000000000001','member','active',now());
SELECT public.sync_membership_to_current_season('fa000000-0000-0000-0000-000000000001');
SELECT public.sync_membership_to_current_season('fa000000-0000-0000-0000-000000000001');
DO $$ BEGIN
 IF (SELECT count(*) FROM public.regrouping_plan_assignments WHERE source_membership_id='fa000000-0000-0000-0000-000000000001' AND source_member_directory_id IS NULL)<>1 THEN RAISE EXCEPTION 'FAIL canonical-only current season insertion/idempotency'; END IF;
 IF EXISTS(SELECT 1 FROM public.member_directory WHERE person_id='ee000000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL helper created legacy directory'; END IF;
 IF has_function_privilege('authenticated','public.sync_membership_to_current_season(uuid)','EXECUTE') THEN RAISE EXCEPTION 'FAIL internal helper exposed'; END IF;
END $$;
INSERT INTO public.people(id,church_id,display_name) VALUES('ee000000-0000-0000-0000-000000000002','aa000000-0000-0000-0000-000000000001','Synthetic future canonical person');
INSERT INTO public.memberships(id,person_id,church_id,department_id,group_id,role,status,starts_at)
VALUES('fa000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000002','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','dd000000-0000-0000-0000-000000000001','member','active',now()+interval '14 days');
SELECT public.sync_membership_to_current_season('fa000000-0000-0000-0000-000000000002');
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.regrouping_plan_assignments WHERE source_membership_id='fa000000-0000-0000-0000-000000000002') THEN RAISE EXCEPTION 'FAIL future membership entered current season'; END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
