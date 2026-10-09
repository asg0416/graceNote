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
SET LOCAL ROLE authenticated;
DO $$ DECLARE v_member public.member_directory; v_count integer; BEGIN
 v_member := public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic midweek addition',p_group_name=>'Synthetic group');
 SELECT count(*) INTO v_count FROM public.regrouping_plan_assignments WHERE source_member_directory_id=v_member.id;
 IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL: midweek addition must appear exactly once, got %',v_count; END IF;
 RAISE NOTICE 'PASS: new member of midweek group is in current season';
 v_member := public.upsert_member_person_membership(p_member_directory_id=>v_member.id,p_full_name=>'Synthetic midweek edited');
 SELECT count(*) INTO v_count FROM public.regrouping_plan_assignments WHERE source_member_directory_id=v_member.id;
 IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL: repeated member edit duplicated assignment'; END IF;
 RAISE NOTICE 'PASS: repeated edit preserves one assignment';
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims','{}',true);
UPDATE public.groups SET active_from = public.phase3_week_start((now() at time zone 'Asia/Seoul')::date) + 7
 WHERE id='dd000000-0000-0000-0000-000000000001';
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"cc000000-0000-0000-0000-000000000001"}',true);
SET LOCAL ROLE authenticated;
DO $$ DECLARE v_member public.member_directory; BEGIN
 v_member := public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic future addition',p_group_name=>'Synthetic group');
 IF EXISTS (SELECT 1 FROM public.regrouping_plan_assignments WHERE source_member_directory_id=v_member.id) THEN RAISE EXCEPTION 'FAIL: future group entered current season'; END IF;
 RAISE NOTICE 'PASS: next-week group excluded even with existing current plan group';
END $$;
RESET ROLE;
ROLLBACK;
