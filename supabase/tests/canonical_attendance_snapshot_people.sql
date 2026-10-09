-- Synthetic regression for canonical_attendance_snapshot_people.sql.
-- Run only after the candidate on an isolated local clone. Every fixture is
-- synthetic and the transaction is rolled back. No DEV or remote database is
-- touched by this test.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

DO $preflight$
DECLARE
  v_name text;
  v_definition text;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical people/membership/detail tables are missing';
  END IF;

  FOREACH v_name IN ARRAY ARRAY[
    'public.ensure_attendance_roster_snapshot(uuid,uuid)',
    'public.load_missing_group_rosters_into_attendance_snapshot(uuid)',
    'public.add_attendance_roster_snapshot_member(uuid,uuid,uuid,text)',
    'public.load_group_roster_into_attendance_snapshot(uuid,uuid)',
    'public.set_attendance_roster_snapshot_member_included(uuid,boolean,text)',
    'public.set_attendance_roster_snapshot_member_status(uuid,text,text)'
  ] LOOP
    SELECT pg_get_functiondef(v_name::regprocedure)
      INTO v_definition;
    IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) > 0
       OR coalesce(v_definition, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
      RAISE EXCEPTION 'FAIL: snapshot function still has a retired direct source: %', v_name;
    END IF;
    IF NOT has_function_privilege('authenticated', v_name, 'EXECUTE')
       OR NOT has_function_privilege('service_role', v_name, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: authenticated/service_role execution grant missing: %', v_name;
    END IF;
    IF has_function_privilege('anon', v_name, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: anonymous execution grant unexpectedly present: %', v_name;
    END IF;
  END LOOP;

  FOREACH v_name IN ARRAY ARRAY[
    'public.ensure_attendance_roster_snapshot(uuid,uuid)',
    'public.load_group_roster_into_attendance_snapshot(uuid,uuid)'
  ] LOOP
    SELECT pg_get_functiondef(v_name::regprocedure)
      INTO v_definition;
    IF position('public.people' IN lower(coalesce(v_definition, ''))) = 0
       OR position('public.memberships' IN lower(coalesce(v_definition, ''))) = 0
       OR position('legacy_member_directory_id' IN lower(coalesce(v_definition, ''))) = 0 THEN
      RAISE EXCEPTION 'FAIL: changed snapshot function does not use canonical people/membership fields: %', v_name;
    END IF;
  END LOOP;

  -- Details are intentionally not projected into this snapshot schema: it has
  -- no family/phone columns. Their presence here verifies that future callers
  -- have the department-scoped canonical store without widening this query.
  RAISE NOTICE 'PASS: six snapshot definitions use no direct member_directory/member_profiles/group_members read; pdd table is present for scoped detail reads.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES
  ('af810000-0000-0000-0000-000000000001', 'Synthetic people snapshot church A'),
  ('af810000-0000-0000-0000-000000000002', 'Synthetic people snapshot church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('af820000-0000-0000-0000-000000000001', 'af810000-0000-0000-0000-000000000001', 'Synthetic people snapshot department A1'),
  ('af820000-0000-0000-0000-000000000002', 'af810000-0000-0000-0000-000000000001', 'Synthetic people snapshot department A2'),
  ('af820000-0000-0000-0000-000000000003', 'af810000-0000-0000-0000-000000000002', 'Synthetic people snapshot department B1');

INSERT INTO public.people(id, church_id, display_name, normalized_phone)
VALUES
  ('af830000-0000-0000-0000-000000000001', 'af810000-0000-0000-0000-000000000001', 'Synthetic people snapshot department actor', '01099990001'),
  ('af830000-0000-0000-0000-000000000002', 'af810000-0000-0000-0000-000000000001', 'Canonical A1 person name', '01099990002'),
  ('af830000-0000-0000-0000-000000000003', 'af810000-0000-0000-0000-000000000001', 'Canonical A2 person name', '01099990003'),
  ('af830000-0000-0000-0000-000000000004', 'af810000-0000-0000-0000-000000000001', 'Canonical A1 attendance person', '01099990004'),
  ('af830000-0000-0000-0000-000000000005', 'af810000-0000-0000-0000-000000000001', 'Synthetic people snapshot master', '01099990005');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('af840000-0000-0000-0000-000000000001', 'snapshot-people-department@example.invalid', '{"full_name":"Synthetic people snapshot department actor"}'),
  ('af840000-0000-0000-0000-000000000002', 'snapshot-people-master@example.invalid', '{"full_name":"Synthetic people snapshot master"}')
ON CONFLICT (id) DO NOTHING;

-- The local auth trigger creates profiles. Update those rows instead of
-- inserting duplicate profile fixtures.
UPDATE public.profiles
SET church_id = CASE id
      WHEN 'af840000-0000-0000-0000-000000000001' THEN 'af810000-0000-0000-0000-000000000001'::uuid
      WHEN 'af840000-0000-0000-0000-000000000002' THEN 'af810000-0000-0000-0000-000000000001'::uuid
    END,
    department_id = CASE id
      WHEN 'af840000-0000-0000-0000-000000000001' THEN 'af820000-0000-0000-0000-000000000001'::uuid
      WHEN 'af840000-0000-0000-0000-000000000002' THEN 'af820000-0000-0000-0000-000000000001'::uuid
    END,
    person_id = CASE id
      WHEN 'af840000-0000-0000-0000-000000000001' THEN 'af830000-0000-0000-0000-000000000001'::uuid
      WHEN 'af840000-0000-0000-0000-000000000002' THEN 'af830000-0000-0000-0000-000000000005'::uuid
    END,
    role = 'admin',
    admin_status = 'approved',
    is_master = (id = 'af840000-0000-0000-0000-000000000002'),
    is_onboarding_complete = true
WHERE id IN (
  'af840000-0000-0000-0000-000000000001',
  'af840000-0000-0000-0000-000000000002'
);

INSERT INTO public.account_admin_scopes(
  account_id, church_id, department_id, scope_role, status, starts_at,
  granted_at, grant_source
)
VALUES (
  'af840000-0000-0000-0000-000000000001',
  'af810000-0000-0000-0000-000000000001',
  'af820000-0000-0000-0000-000000000001',
  'department_pastor',
  'active',
  now() - interval '1 hour',
  now() - interval '1 hour',
  'manual'
);

INSERT INTO public.groups(id, church_id, department_id, name, active_from, ended_at, is_active)
VALUES
  ('af850000-0000-0000-0000-000000000001', 'af810000-0000-0000-0000-000000000001', 'af820000-0000-0000-0000-000000000001', 'Synthetic people snapshot group A1', (now() - interval '8 days')::date, NULL, true),
  ('af850000-0000-0000-0000-000000000002', 'af810000-0000-0000-0000-000000000001', 'af820000-0000-0000-0000-000000000002', 'Synthetic people snapshot group A2', (now() - interval '8 days')::date, NULL, true);

INSERT INTO public.weeks(id, church_id, week_date, is_active)
VALUES
  ('af860000-0000-0000-0000-000000000001', 'af810000-0000-0000-0000-000000000001', CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer, true),
  ('af860000-0000-0000-0000-000000000002', 'af810000-0000-0000-0000-000000000002', CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer, true);

INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES
  ('af870000-0000-0000-0000-000000000001', 'af830000-0000-0000-0000-000000000002', 'af810000-0000-0000-0000-000000000001', 'af820000-0000-0000-0000-000000000001', 'af850000-0000-0000-0000-000000000001', 'member', 'active', now() - interval '8 days', NULL),
  ('af870000-0000-0000-0000-000000000002', 'af830000-0000-0000-0000-000000000003', 'af810000-0000-0000-0000-000000000001', 'af820000-0000-0000-0000-000000000002', 'af850000-0000-0000-0000-000000000002', 'member', 'active', now() - interval '8 days', NULL);

INSERT INTO public.person_department_details(
  person_id, department_id, family_name, spouse_name, children_info, notes
)
VALUES
  ('af830000-0000-0000-0000-000000000002', 'af820000-0000-0000-0000-000000000001', 'A1 family detail', NULL, NULL, 'A1 scoped detail'),
  ('af830000-0000-0000-0000-000000000002', 'af820000-0000-0000-0000-000000000002', 'A2 family detail must stay separate', NULL, NULL, 'A2 scoped detail'),
  ('af830000-0000-0000-0000-000000000003', 'af820000-0000-0000-0000-000000000002', 'A2 member detail', NULL, NULL, 'A2 member scoped detail');

-- No membership exists for this person. The attendance fallback must resolve
-- the person from attendance.person_id + people and must not dereference a
-- member_directory row.
INSERT INTO public.attendance(
  id, week_id, status, person_id, group_id, recorded_group_id, recorded_department_id
)
VALUES (
  'af8a0000-0000-0000-0000-000000000001',
  'af860000-0000-0000-0000-000000000001',
  'present',
  'af830000-0000-0000-0000-000000000004',
  'af850000-0000-0000-0000-000000000001',
  'af850000-0000-0000-0000-000000000001',
  'af820000-0000-0000-0000-000000000001'
);

-- Existing snapshot values model a historical/manual label. The candidate
-- must keep those source-display values while refreshing canonical membership
-- data around them.
INSERT INTO public.attendance_roster_snapshots(
  id, church_id, department_id, week_id, status, source
)
VALUES
  ('af880000-0000-0000-0000-000000000001', 'af810000-0000-0000-0000-000000000001', 'af820000-0000-0000-0000-000000000001', 'af860000-0000-0000-0000-000000000001', 'system_generated', 'auto'),
  ('af880000-0000-0000-0000-000000000002', 'af810000-0000-0000-0000-000000000001', 'af820000-0000-0000-0000-000000000002', 'af860000-0000-0000-0000-000000000001', 'system_generated', 'auto');

INSERT INTO public.attendance_roster_snapshot_members(
  id, snapshot_id, person_id, membership_id, group_id, role,
  display_name, group_name, attendance_status, included, source
)
VALUES
  ('af890000-0000-0000-0000-000000000001', 'af880000-0000-0000-0000-000000000001', 'af830000-0000-0000-0000-000000000002', 'af870000-0000-0000-0000-000000000001', 'af850000-0000-0000-0000-000000000001', 'member', 'Historical A1 snapshot label', 'Historical A1 group label', 'unknown', true, 'manual_add'),
  ('af890000-0000-0000-0000-000000000002', 'af880000-0000-0000-0000-000000000002', 'af830000-0000-0000-0000-000000000003', 'af870000-0000-0000-0000-000000000002', 'af850000-0000-0000-0000-000000000002', 'member', 'Historical A2 snapshot label', 'Historical A2 group label', 'unknown', true, 'auto_membership');

SET SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"af840000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);

DO $department$
DECLARE
  v_snapshot_id uuid;
  v_snapshot_member_id uuid;
  v_display_name text;
  v_group_name text;
  v_membership_id uuid;
  v_legacy_id uuid;
  v_count integer;
BEGIN
  v_snapshot_id := public.ensure_attendance_roster_snapshot(
    'af820000-0000-0000-0000-000000000001',
    'af860000-0000-0000-0000-000000000001'
  );
  IF v_snapshot_id <> 'af880000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: ensure did not reuse the existing department snapshot.';
  END IF;

  SELECT display_name, group_name, membership_id, legacy_member_directory_id
    INTO v_display_name, v_group_name, v_membership_id, v_legacy_id
  FROM public.attendance_roster_snapshot_members
  WHERE id = 'af890000-0000-0000-0000-000000000001';
  IF v_display_name <> 'Historical A1 snapshot label'
     OR v_group_name <> 'Historical A1 group label'
     OR v_membership_id <> 'af870000-0000-0000-0000-000000000001'
     OR v_legacy_id IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: ensure rewrote an existing historical snapshot source value.';
  END IF;

  SELECT display_name, membership_id, legacy_member_directory_id
    INTO v_display_name, v_membership_id, v_legacy_id
  FROM public.attendance_roster_snapshot_members
  WHERE snapshot_id = v_snapshot_id
    AND person_id = 'af830000-0000-0000-0000-000000000004';
  IF v_display_name <> 'Canonical A1 attendance person'
     OR v_membership_id IS NOT NULL
     OR v_legacy_id IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: attendance fallback did not use people.person_id without a legacy directory read.';
  END IF;

  PERFORM public.load_group_roster_into_attendance_snapshot(
    v_snapshot_id,
    'af850000-0000-0000-0000-000000000001'
  );

  SELECT display_name, group_name
    INTO v_display_name, v_group_name
  FROM public.attendance_roster_snapshot_members
  WHERE id = 'af890000-0000-0000-0000-000000000001';
  IF v_display_name <> 'Historical A1 snapshot label'
     OR v_group_name <> 'Historical A1 group label' THEN
    RAISE EXCEPTION 'FAIL: group load rewrote historical snapshot display values.';
  END IF;

  PERFORM public.add_attendance_roster_snapshot_member(
    v_snapshot_id,
    'af830000-0000-0000-0000-000000000002',
    'af850000-0000-0000-0000-000000000001',
    'synthetic canonical add'
  );
  v_count := public.load_missing_group_rosters_into_attendance_snapshot(v_snapshot_id);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL: missing-group load changed the existing included roster unexpectedly: %', v_count;
  END IF;

  SELECT id INTO v_snapshot_member_id
  FROM public.attendance_roster_snapshot_members
  WHERE snapshot_id = v_snapshot_id
    AND person_id = 'af830000-0000-0000-0000-000000000002';
  PERFORM public.set_attendance_roster_snapshot_member_included(
    v_snapshot_member_id,
    false,
    'synthetic exclude'
  );
  PERFORM public.set_attendance_roster_snapshot_member_status(
    v_snapshot_member_id,
    'present',
    'synthetic status'
  );

  BEGIN
    PERFORM public.ensure_attendance_roster_snapshot(
      'af820000-0000-0000-0000-000000000002',
      'af860000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via ensure.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: ensure remains limited to the snapshot department.';
  END;

  BEGIN
    PERFORM public.add_attendance_roster_snapshot_member(
      'af880000-0000-0000-0000-000000000002',
      'af830000-0000-0000-0000-000000000003',
      'af850000-0000-0000-0000-000000000002',
      'cross-department add'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via add.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: add remains limited to the snapshot department.';
  END;

  BEGIN
    PERFORM public.load_group_roster_into_attendance_snapshot(
      'af880000-0000-0000-0000-000000000002',
      'af850000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via group load.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: group load remains limited to the snapshot department.';
  END;

  BEGIN
    PERFORM public.load_missing_group_rosters_into_attendance_snapshot(
      'af880000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via missing-group load.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: missing-group load remains limited to the snapshot department.';
  END;

  BEGIN
    PERFORM public.set_attendance_roster_snapshot_member_included(
      'af890000-0000-0000-0000-000000000002',
      false,
      'cross-department exclude'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via included setter.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: included setter remains limited to the snapshot department.';
  END;

  BEGIN
    PERFORM public.set_attendance_roster_snapshot_member_status(
      'af890000-0000-0000-0000-000000000002',
      'present',
      'cross-department status'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via status setter.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: status setter remains limited to the snapshot department.';
  END;

  BEGIN
    PERFORM public.ensure_attendance_roster_snapshot(
      'af820000-0000-0000-0000-000000000003',
      'af860000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another church via ensure.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: ensure rejects another church.';
  END;

  RAISE NOTICE 'PASS: department actor exercised canonical people/membership snapshot paths and all cross-scope calls were denied.';
END
$department$;

SELECT set_config(
  'request.jwt.claims',
  '{"sub":"af840000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);

DO $master$
DECLARE
  v_snapshot_id uuid;
  v_display_name text;
  v_group_name text;
BEGIN
  v_snapshot_id := public.ensure_attendance_roster_snapshot(
    'af820000-0000-0000-0000-000000000002',
    'af860000-0000-0000-0000-000000000001'
  );
  IF v_snapshot_id <> 'af880000-0000-0000-0000-000000000002' THEN
    RAISE EXCEPTION 'FAIL: master could not maintain the other department snapshot.';
  END IF;
  PERFORM public.load_group_roster_into_attendance_snapshot(
    v_snapshot_id,
    'af850000-0000-0000-0000-000000000002'
  );
  SELECT display_name, group_name
    INTO v_display_name, v_group_name
  FROM public.attendance_roster_snapshot_members
  WHERE id = 'af890000-0000-0000-0000-000000000002';
  IF v_display_name <> 'Historical A2 snapshot label'
     OR v_group_name <> 'Historical A2 group label' THEN
    RAISE EXCEPTION 'FAIL: master load rewrote historical snapshot display values.';
  END IF;
  RAISE NOTICE 'PASS: master retains global maintenance access while historical source values remain stable.';
END
$master$;

RESET ROLE;
RESET SESSION AUTHORIZATION;
ROLLBACK;
