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

INSERT INTO public.weeks(id,church_id,week_date) VALUES ('ff000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','2026-09-06');
INSERT INTO public.attendance_roster_snapshots(id,church_id,department_id,week_id) VALUES ('ff000000-0000-0000-0000-000000000002','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
INSERT INTO public.attendance_roster_snapshot_members(id,snapshot_id,person_id,display_name,source) VALUES ('ff000000-0000-0000-0000-000000000003','ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001','Synthetic attendance member','manual_add');
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('cc000000-0000-0000-0000-000000000004','snapshot-other-admin@example.invalid','{"full_name":"Synthetic other admin"}'),
 ('cc000000-0000-0000-0000-000000000005','snapshot-master@example.invalid','{"full_name":"Synthetic master"}');
UPDATE public.profiles SET church_id='aa000000-0000-0000-0000-000000000002',role='admin',admin_status='approved' WHERE id='cc000000-0000-0000-0000-000000000004';
UPDATE public.profiles SET is_master=true WHERE id='cc000000-0000-0000-0000-000000000005';
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"cc000000-0000-0000-0000-000000000001"}',true);
SELECT public.register_current_regrouping_season('aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Synthetic current season','2026-09-06',NULL);
SELECT set_config('request.jwt.claims','{}',true);
ALTER FUNCTION public.add_attendance_roster_snapshot_member(uuid, uuid, uuid, text) OWNER TO postgres;
ALTER FUNCTION public.ensure_attendance_roster_snapshot(uuid, uuid) OWNER TO postgres;
ALTER FUNCTION public.load_group_roster_into_attendance_snapshot(uuid, uuid) OWNER TO postgres;
ALTER FUNCTION public.load_missing_group_rosters_into_attendance_snapshot(uuid) OWNER TO postgres;
ALTER FUNCTION public.set_attendance_roster_snapshot_member_included(uuid, boolean, text) OWNER TO postgres;
ALTER FUNCTION public.set_attendance_roster_snapshot_member_status(uuid, text, text) OWNER TO postgres;
SET SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims','{"role": "anon"}',true);
DO $$ BEGIN
 IF session_user <> 'authenticator' THEN RAISE EXCEPTION 'FAIL: test is not using an API-like session'; END IF;
 BEGIN
  PERFORM public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: anonymous call 0 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: anonymous call 1 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: anonymous call 2 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
  RAISE EXCEPTION 'FAIL: anonymous call 3 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
  RAISE EXCEPTION 'FAIL: anonymous call 4 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
  RAISE EXCEPTION 'FAIL: anonymous call 5 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 RAISE NOTICE 'PASS: anonymous six-RPC permission matrix';
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role": "authenticated", "sub": "cc000000-0000-0000-0000-000000000099"}',true);
DO $$ BEGIN
 IF session_user <> 'authenticator' THEN RAISE EXCEPTION 'FAIL: test is not using an API-like session'; END IF;
 BEGIN
  PERFORM public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: no-profile call 0 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: no-profile call 1 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: no-profile call 2 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
  RAISE EXCEPTION 'FAIL: no-profile call 3 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
  RAISE EXCEPTION 'FAIL: no-profile call 4 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
  RAISE EXCEPTION 'FAIL: no-profile call 5 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 RAISE NOTICE 'PASS: no-profile six-RPC permission matrix';
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role": "authenticated", "sub": "cc000000-0000-0000-0000-000000000003"}',true);
DO $$ BEGIN
 IF session_user <> 'authenticator' THEN RAISE EXCEPTION 'FAIL: test is not using an API-like session'; END IF;
 PERFORM public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
 BEGIN
  PERFORM public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: same-church-member call 1 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: same-church-member call 2 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
  RAISE EXCEPTION 'FAIL: same-church-member call 3 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
  RAISE EXCEPTION 'FAIL: same-church-member call 4 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
  RAISE EXCEPTION 'FAIL: same-church-member call 5 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 RAISE NOTICE 'PASS: same-church-member six-RPC permission matrix';
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role": "authenticated", "sub": "cc000000-0000-0000-0000-000000000002"}',true);
DO $$ BEGIN
 IF session_user <> 'authenticator' THEN RAISE EXCEPTION 'FAIL: test is not using an API-like session'; END IF;
 PERFORM public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
 BEGIN
  PERFORM public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: leader call 1 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: leader call 2 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
  RAISE EXCEPTION 'FAIL: leader call 3 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
  RAISE EXCEPTION 'FAIL: leader call 4 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
  RAISE EXCEPTION 'FAIL: leader call 5 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 RAISE NOTICE 'PASS: leader six-RPC permission matrix';
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role": "authenticated", "sub": "cc000000-0000-0000-0000-000000000004"}',true);
DO $$ BEGIN
 IF session_user <> 'authenticator' THEN RAISE EXCEPTION 'FAIL: test is not using an API-like session'; END IF;
 BEGIN
  PERFORM public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: foreign-admin call 0 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: foreign-admin call 1 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: foreign-admin call 2 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
  RAISE EXCEPTION 'FAIL: foreign-admin call 3 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
  RAISE EXCEPTION 'FAIL: foreign-admin call 4 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
  RAISE EXCEPTION 'FAIL: foreign-admin call 5 was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 RAISE NOTICE 'PASS: foreign-admin six-RPC permission matrix';
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role": "authenticated", "sub": "cc000000-0000-0000-0000-000000000001"}',true);
DO $$ BEGIN
 IF session_user <> 'authenticator' THEN RAISE EXCEPTION 'FAIL: test is not using an API-like session'; END IF;
 PERFORM public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
 PERFORM public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
 PERFORM public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
 PERFORM public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
 PERFORM public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
 PERFORM public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
 RAISE NOTICE 'PASS: approved-admin six-RPC permission matrix';
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role": "authenticated", "sub": "cc000000-0000-0000-0000-000000000005"}',true);
DO $$ BEGIN
 IF session_user <> 'authenticator' THEN RAISE EXCEPTION 'FAIL: test is not using an API-like session'; END IF;
 PERFORM public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
 PERFORM public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
 PERFORM public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
 PERFORM public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
 PERFORM public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
 PERFORM public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
 RAISE NOTICE 'PASS: master six-RPC permission matrix';
END $$;
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims','{"role": "service_role"}',true);
DO $$ BEGIN
 IF session_user <> 'authenticator' THEN RAISE EXCEPTION 'FAIL: test is not using an API-like session'; END IF;
 PERFORM public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
 PERFORM public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
 PERFORM public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
 PERFORM public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
 PERFORM public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
 PERFORM public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
 RAISE NOTICE 'PASS: service six-RPC permission matrix';
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION postgres;
SELECT set_config('request.jwt.claims','{}',true);
SELECT public.ensure_attendance_roster_snapshot('bb000000-0000-0000-0000-000000000001','ff000000-0000-0000-0000-000000000001');
SELECT public.add_attendance_roster_snapshot_member('ff000000-0000-0000-0000-000000000002','ee000000-0000-0000-0000-000000000001');
SELECT public.load_group_roster_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002','dd000000-0000-0000-0000-000000000001');
SELECT public.load_missing_group_rosters_into_attendance_snapshot('ff000000-0000-0000-0000-000000000002');
SELECT public.set_attendance_roster_snapshot_member_included('ff000000-0000-0000-0000-000000000003',false);
SELECT public.set_attendance_roster_snapshot_member_status('ff000000-0000-0000-0000-000000000003','present');
RESET SESSION AUTHORIZATION;
DO $$ BEGIN RAISE NOTICE 'PASS: direct postgres maintenance remains available'; END $$;
ROLLBACK;
