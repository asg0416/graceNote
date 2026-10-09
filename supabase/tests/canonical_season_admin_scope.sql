-- Scoped administrator season execution. Run only against an isolated local clone. All fixtures are synthetic and rolled back.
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



INSERT INTO public.account_admin_scopes(account_id,church_id,department_id,scope_role) VALUES ('cc000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','department_pastor');
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"cc000000-0000-0000-0000-000000000001"}',true);
CREATE TEMP TABLE canonical_test_season AS SELECT public.create_regrouping_season('aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Canonical season',public.phase3_week_start((now() at time zone 'Asia/Seoul')::date),NULL) AS id;
INSERT INTO public.regrouping_plan_groups(id,season_id,source_group_id,name,starts_week_date)
SELECT 'ad110000-0000-0000-0000-000000000001',id,'dd000000-0000-0000-0000-000000000001','Synthetic group',public.phase3_week_start((now() at time zone 'Asia/Seoul')::date) FROM canonical_test_season;
INSERT INTO public.regrouping_plan_assignments(season_id,plan_group_id,person_id,source_member_directory_id,role_in_group,starts_week_date)
SELECT s.id,'ad110000-0000-0000-0000-000000000001',md.person_id,md.id,md.role_in_group,public.phase3_week_start((now() at time zone 'Asia/Seoul')::date)
FROM canonical_test_season s CROSS JOIN public.member_directory md WHERE md.church_id='aa000000-0000-0000-0000-000000000001';
GRANT SELECT ON canonical_test_season TO authenticated;
SET LOCAL ROLE authenticated;
SELECT * FROM public.apply_regrouping_season((SELECT id FROM canonical_test_season));
DO $$ BEGIN
 IF (SELECT status FROM public.regrouping_seasons WHERE id=(SELECT id FROM canonical_test_season)) <> 'applied' THEN RAISE EXCEPTION 'FAIL season not applied'; END IF;
 IF (SELECT count(DISTINCT person_id) FROM public.memberships WHERE church_id='aa000000-0000-0000-0000-000000000001' AND group_id='dd000000-0000-0000-0000-000000000001' AND status='active') <> 2 THEN RAISE EXCEPTION 'FAIL canonical members not preserved'; END IF;
 IF EXISTS(SELECT 1 FROM public.member_directory WHERE church_id='aa000000-0000-0000-0000-000000000001' AND person_id IS NULL) THEN RAISE EXCEPTION 'FAIL person lost'; END IF;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
SELECT public.revoke_account_admin_scope(id) FROM public.account_admin_scopes
WHERE account_id='cc000000-0000-0000-0000-000000000001' AND status='active';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"cc000000-0000-0000-0000-000000000001"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.apply_regrouping_season((SELECT id FROM canonical_test_season));
  RAISE EXCEPTION 'FAIL revoked scope still allowed season management';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM <> 'not allowed to apply regrouping season.' THEN RAISE; END IF;
 END;
 RAISE NOTICE 'PASS: revoked department scope denies existing season management';
END $$;
RESET ROLE;
ROLLBACK;
