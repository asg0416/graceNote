-- Synthetic regression for canonical_attendance_snapshot_department_scope.sql.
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
    IF coalesce(v_definition, '') !~* 'can_manage_department'
       OR coalesce(v_definition, '') ~* 'is_admin_approved'
       OR coalesce(v_definition, '') ~* 'member_profiles|group_members' THEN
      RAISE EXCEPTION 'FAIL: snapshot function is not canonical department-scoped: %', v_name;
    END IF;
    IF NOT has_function_privilege('authenticated', v_name, 'EXECUTE')
       OR NOT has_function_privilege('service_role', v_name, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: authenticated/service_role execution grant missing: %', v_name;
    END IF;
    IF has_function_privilege('anon', v_name, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: anonymous execution grant unexpectedly present: %', v_name;
    END IF;
  END LOOP;

  SELECT pg_get_functiondef(
    'public.ensure_attendance_roster_snapshot(uuid,uuid)'::regprocedure
  ) INTO v_definition;
  IF coalesce(v_definition, '') !~* 'w[[:space:]]*\.[[:space:]]*church_id'
     OR coalesce(v_definition, '') !~* 'd[[:space:]]*\.[[:space:]]*church_id' THEN
    RAISE EXCEPTION 'FAIL: ensure RPC does not validate the week/department church boundary.';
  END IF;

  FOREACH v_name IN ARRAY ARRAY[
    'public.set_attendance_roster_snapshot_member_included(uuid,boolean,text)',
    'public.set_attendance_roster_snapshot_member_status(uuid,text,text)'
  ] LOOP
    SELECT pg_get_functiondef(v_name::regprocedure)
      INTO v_definition;
    IF coalesce(v_definition, '') !~* 'v_department_id'
       OR coalesce(v_definition, '') !~* 's[[:space:]]*\.[[:space:]]*department_id' THEN
      RAISE EXCEPTION 'FAIL: setter does not obtain department_id from the snapshot row: %', v_name;
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS: six snapshot definitions, canonical dependencies, scoped grants, and snapshot department lookup verified.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES
  ('ac810000-0000-0000-0000-000000000001', 'Synthetic snapshot church A'),
  ('ac810000-0000-0000-0000-000000000002', 'Synthetic snapshot church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('ac820000-0000-0000-0000-000000000001', 'ac810000-0000-0000-0000-000000000001', 'Synthetic snapshot department A1'),
  ('ac820000-0000-0000-0000-000000000002', 'ac810000-0000-0000-0000-000000000001', 'Synthetic snapshot department A2'),
  ('ac820000-0000-0000-0000-000000000003', 'ac810000-0000-0000-0000-000000000002', 'Synthetic snapshot department B1');

INSERT INTO public.people(id, church_id, display_name)
VALUES
  ('ac830000-0000-0000-0000-000000000001', 'ac810000-0000-0000-0000-000000000001', 'Synthetic snapshot department actor'),
  ('ac830000-0000-0000-0000-000000000002', 'ac810000-0000-0000-0000-000000000001', 'Synthetic snapshot A1 member'),
  ('ac830000-0000-0000-0000-000000000003', 'ac810000-0000-0000-0000-000000000001', 'Synthetic snapshot A2 member'),
  ('ac830000-0000-0000-0000-000000000004', 'ac810000-0000-0000-0000-000000000001', 'Synthetic snapshot master');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('ac840000-0000-0000-0000-000000000001', 'snapshot-department@example.invalid', '{"full_name":"Synthetic snapshot department actor"}'),
  ('ac840000-0000-0000-0000-000000000002', 'snapshot-master@example.invalid', '{"full_name":"Synthetic snapshot master"}')
ON CONFLICT (id) DO NOTHING;

-- The local auth trigger creates profiles. Update those rows instead of
-- inserting duplicate profile fixtures.
UPDATE public.profiles
SET church_id = 'ac810000-0000-0000-0000-000000000001',
    department_id = 'ac820000-0000-0000-0000-000000000001',
    person_id = CASE id
      WHEN 'ac840000-0000-0000-0000-000000000001' THEN 'ac830000-0000-0000-0000-000000000001'::uuid
      WHEN 'ac840000-0000-0000-0000-000000000002' THEN 'ac830000-0000-0000-0000-000000000004'::uuid
    END,
    role = CASE WHEN id IN ('ac840000-0000-0000-0000-000000000001', 'ac840000-0000-0000-0000-000000000002') THEN 'admin' ELSE role END,
    admin_status = CASE WHEN id IN ('ac840000-0000-0000-0000-000000000001', 'ac840000-0000-0000-0000-000000000002') THEN 'approved' ELSE admin_status END,
    is_master = (id = 'ac840000-0000-0000-0000-000000000002'),
    is_onboarding_complete = true
WHERE id IN ('ac840000-0000-0000-0000-000000000001', 'ac840000-0000-0000-0000-000000000002');

INSERT INTO public.account_admin_scopes(
  account_id, church_id, department_id, scope_role, status, starts_at,
  granted_at, grant_source
)
VALUES (
  'ac840000-0000-0000-0000-000000000001',
  'ac810000-0000-0000-0000-000000000001',
  'ac820000-0000-0000-0000-000000000001',
  'department_pastor',
  'active',
  now() - interval '1 hour',
  now() - interval '1 hour',
  'manual'
);

INSERT INTO public.groups(id, church_id, department_id, name, active_from, ended_at)
VALUES
  ('ac850000-0000-0000-0000-000000000001', 'ac810000-0000-0000-0000-000000000001', 'ac820000-0000-0000-0000-000000000001', 'Synthetic snapshot group A1', now() - interval '8 days', NULL),
  ('ac850000-0000-0000-0000-000000000002', 'ac810000-0000-0000-0000-000000000001', 'ac820000-0000-0000-0000-000000000002', 'Synthetic snapshot group A2', now() - interval '8 days', NULL);

INSERT INTO public.weeks(id, church_id, week_date, is_active)
VALUES
  ('ac860000-0000-0000-0000-000000000001', 'ac810000-0000-0000-0000-000000000001', CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer, true),
  ('ac860000-0000-0000-0000-000000000002', 'ac810000-0000-0000-0000-000000000002', CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer, true);

INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES
  ('ac870000-0000-0000-0000-000000000001', 'ac830000-0000-0000-0000-000000000002', 'ac810000-0000-0000-0000-000000000001', 'ac820000-0000-0000-0000-000000000001', 'ac850000-0000-0000-0000-000000000001', 'member', 'active', now() - interval '8 days', NULL),
  ('ac870000-0000-0000-0000-000000000002', 'ac830000-0000-0000-0000-000000000003', 'ac810000-0000-0000-0000-000000000001', 'ac820000-0000-0000-0000-000000000002', 'ac850000-0000-0000-0000-000000000002', 'member', 'active', now() - interval '8 days', NULL);

-- This pre-existing snapshot is in the actor's church but another department.
-- Its member row lets every setter exercise the snapshot.department_id lookup.
INSERT INTO public.attendance_roster_snapshots(
  id, church_id, department_id, week_id, status, source
)
VALUES (
  'ac880000-0000-0000-0000-000000000002',
  'ac810000-0000-0000-0000-000000000001',
  'ac820000-0000-0000-0000-000000000002',
  'ac860000-0000-0000-0000-000000000001',
  'system_generated',
  'auto'
);

INSERT INTO public.attendance_roster_snapshot_members(
  id, snapshot_id, person_id, membership_id, group_id, role,
  display_name, attendance_status, included, source
)
VALUES (
  'ac890000-0000-0000-0000-000000000002',
  'ac880000-0000-0000-0000-000000000002',
  'ac830000-0000-0000-0000-000000000003',
  'ac870000-0000-0000-0000-000000000002',
  'ac850000-0000-0000-0000-000000000002',
  'member',
  'Synthetic snapshot A2 member',
  'unknown',
  true,
  'auto_membership'
);

SET LOCAL ROLE authenticated;

SELECT set_config(
  'request.jwt.claims',
  '{"sub":"ac840000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);

DO $department$
DECLARE
  v_snapshot_id uuid;
  v_snapshot_member_id uuid;
BEGIN
  v_snapshot_id := public.ensure_attendance_roster_snapshot(
    'ac820000-0000-0000-0000-000000000001',
    'ac860000-0000-0000-0000-000000000001'
  );
  IF v_snapshot_id IS NULL THEN
    RAISE EXCEPTION 'FAIL: department-scoped actor could not ensure its own snapshot.';
  END IF;

  SELECT id INTO v_snapshot_member_id
  FROM public.attendance_roster_snapshot_members
  WHERE snapshot_id = v_snapshot_id
    AND person_id = 'ac830000-0000-0000-0000-000000000002';
  IF v_snapshot_member_id IS NULL THEN
    RAISE EXCEPTION 'FAIL: ensure RPC did not preserve the current department membership roster.';
  END IF;

  PERFORM public.add_attendance_roster_snapshot_member(
    v_snapshot_id,
    'ac830000-0000-0000-0000-000000000002',
    'ac850000-0000-0000-0000-000000000001',
    'synthetic manual add'
  );
  PERFORM public.load_group_roster_into_attendance_snapshot(
    v_snapshot_id,
    'ac850000-0000-0000-0000-000000000001'
  );
  PERFORM public.load_missing_group_rosters_into_attendance_snapshot(v_snapshot_id);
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
      'ac820000-0000-0000-0000-000000000002',
      'ac860000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via ensure.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: ensure is limited to snapshot department scope.';
  END;

  BEGIN
    PERFORM public.add_attendance_roster_snapshot_member(
      'ac880000-0000-0000-0000-000000000002',
      'ac830000-0000-0000-0000-000000000003',
      'ac850000-0000-0000-0000-000000000002',
      'cross-department add'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via add.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: add is limited to snapshot department scope.';
  END;

  BEGIN
    PERFORM public.load_group_roster_into_attendance_snapshot(
      'ac880000-0000-0000-0000-000000000002',
      'ac850000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via group load.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: group load is limited to snapshot department scope.';
  END;

  BEGIN
    PERFORM public.load_missing_group_rosters_into_attendance_snapshot(
      'ac880000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via missing-group load.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: missing-group load is limited to snapshot department scope.';
  END;

  BEGIN
    PERFORM public.set_attendance_roster_snapshot_member_included(
      'ac890000-0000-0000-0000-000000000002',
      false,
      'cross-department exclude'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via included setter.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: included setter is limited to snapshot department scope.';
  END;

  BEGIN
    PERFORM public.set_attendance_roster_snapshot_member_status(
      'ac890000-0000-0000-0000-000000000002',
      'present',
      'cross-department status'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another department via status setter.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: status setter is limited to snapshot department scope.';
  END;

  BEGIN
    PERFORM public.ensure_attendance_roster_snapshot(
      'ac820000-0000-0000-0000-000000000003',
      'ac860000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'FAIL: department actor crossed into another church via ensure.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: ensure rejects a different church.';
  END;

  RAISE NOTICE 'PASS: department-scoped actor can use all six own snapshot RPC paths and is denied every other department path.';
END
$department$;

-- Master retains the global maintenance path after the department narrowing.
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"ac840000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);

DO $master$
DECLARE
  v_snapshot_id uuid;
BEGIN
  v_snapshot_id := public.ensure_attendance_roster_snapshot(
    'ac820000-0000-0000-0000-000000000002',
    'ac860000-0000-0000-0000-000000000001'
  );
  IF v_snapshot_id <> 'ac880000-0000-0000-0000-000000000002' THEN
    RAISE EXCEPTION 'FAIL: master could not maintain the other department snapshot.';
  END IF;
  PERFORM public.set_attendance_roster_snapshot_member_status(
    'ac890000-0000-0000-0000-000000000002',
    'present',
    'synthetic master status'
  );
  RAISE NOTICE 'PASS: master maintenance path remains available across departments.';
END
$master$;

RESET ROLE;
ROLLBACK;
