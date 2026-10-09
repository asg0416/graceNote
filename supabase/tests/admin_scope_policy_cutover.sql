-- Synthetic, rollback-only verification for
-- supabase/candidates/admin_scope_policy_cutover.sql.
--
-- Run this file only after the candidate on an isolated local clone. Every
-- fixture is synthetic and the transaction is rolled back. No remote or DEV
-- database is touched by this test.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

DO $preflight$
DECLARE
  v_definition text;
  v_policy text;
  v_table text;
  v_name text;
  v_cmd text;
BEGIN
  SELECT pg_get_functiondef('public.is_admin_approved(uuid)'::regprocedure)
    INTO v_definition;
  IF coalesce(v_definition, '') !~* 'can_manage_department'
     OR coalesce(v_definition, '') ~* 'role[[:space:]]*=[[:space:]]*''admin'''
     OR coalesce(v_definition, '') ~* 'admin_status[[:space:]]*=[[:space:]]*''approved''' THEN
    RAISE EXCEPTION 'FAIL: is_admin_approved is not narrowed to the explicit full scope helper.';
  END IF;

  FOREACH v_name IN ARRAY ARRAY[
    'public.can_manage_group_week_record_submission(uuid,uuid,uuid)',
    'public.get_prayer_pending_drafts(uuid[])',
    'public.create_weekly_joint_group(uuid,uuid,uuid,uuid,uuid)',
    'public.save_weekly_joint_group_records(uuid,jsonb,jsonb)',
    'public.get_weekly_joint_group_roster(uuid)'
  ] LOOP
    SELECT pg_get_functiondef(v_name::regprocedure)
      INTO v_definition;
    IF coalesce(v_definition, '') !~* 'can_manage_department'
       OR coalesce(v_definition, '') ~* 'is_admin_approved' THEN
      RAISE EXCEPTION 'FAIL: scoped runtime function was not cut over: %', v_name;
    END IF;
  END LOOP;

  FOREACH v_table IN ARRAY ARRAY[
    'attendance',
    'prayer_entries'
  ] LOOP
    SELECT string_agg(coalesce(p.qual, '') || ' ' || coalesce(p.with_check, ''), ' ')
      INTO v_policy
    FROM pg_policies p
    WHERE p.schemaname = 'public'
      AND p.tablename = v_table;
    IF coalesce(v_policy, '') !~* 'recorded_department_id' THEN
      RAISE EXCEPTION 'FAIL: % policy set does not use recorded_department_id.', v_table;
    END IF;
  END LOOP;

  FOREACH v_name IN ARRAY ARRAY[
    'Depts admin manage',
    'Families admin manage',
    'Groups admin manage',
    'Directory admin manage',
    'no_meeting_days_select',
    'no_meeting_days_write',
    'Notices admin manage',
    'person_department_details_read',
    'regrouping_seasons_manage_admin',
    'regrouping_seasons_select_same_church',
    'regrouping_plan_groups_manage_admin',
    'regrouping_plan_groups_select_same_church',
    'regrouping_plan_assignments_manage_admin',
    'regrouping_plan_assignments_select_same_church',
    'weekly_joint_groups_insert',
    'weekly_joint_groups_select'
  ] LOOP
    SELECT p.tablename, coalesce(p.qual, '') || ' ' || coalesce(p.with_check, '')
      INTO v_table, v_policy
    FROM pg_policies p
    WHERE p.schemaname = 'public'
      AND p.policyname = v_name;
    IF coalesce(v_policy, '') !~* 'can_manage_department' THEN
      RAISE EXCEPTION 'FAIL: department policy % on % does not use can_manage_department.', v_name, v_table;
    END IF;
  END LOOP;

  SELECT coalesce(p.qual, '') || ' ' || coalesce(p.with_check, '')
    INTO v_policy
  FROM pg_policies p
  WHERE p.schemaname = 'public'
    AND p.tablename = 'prayer_entries'
    AND p.policyname = 'Prayers church isolation';
  IF coalesce(v_policy, '') ~* 'role[[:space:]]+in[[:space:]]*\([^)]*admin'
     OR coalesce(v_policy, '') !~* 'role[[:space:]]*=[[:space:]]*''leader''' THEN
    RAISE EXCEPTION 'FAIL: published prayer policy still grants the membership admin role a department-wide bypass.';
  END IF;

  SELECT coalesce(p.qual, '') || ' ' || coalesce(p.with_check, '')
    INTO v_policy
  FROM pg_policies p
  WHERE p.schemaname = 'public'
    AND p.tablename = 'weeks'
    AND p.policyname = 'Weeks admin manage';
  IF coalesce(v_policy, '') !~* 'is_admin_approved'
     OR coalesce(v_policy, '') ~* 'can_manage_department' THEN
    RAISE EXCEPTION 'FAIL: week-wide settings were broadened to department scopes.';
  END IF;

  FOREACH v_name IN ARRAY ARRAY['churches','weeks'] LOOP
    SELECT CASE WHEN v_name = 'churches' THEN 'Churches master manage' ELSE 'Weeks admin manage' END
      INTO v_cmd;
    IF NOT EXISTS (
      SELECT 1 FROM pg_policies p
      WHERE p.schemaname = 'public'
        AND p.tablename = v_name
        AND p.policyname = v_cmd
    ) THEN
      RAISE EXCEPTION 'FAIL: full-only policy disappeared from %.', v_name;
    END IF;
  END LOOP;

  IF NOT has_function_privilege('anon', 'public.is_admin_approved(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: legacy anonymous execute compatibility was removed from the narrowed helper.';
  END IF;
  RAISE NOTICE 'PASS: scoped function, recorded department, policy, full-only, and privilege metadata verified.';
END
$preflight$;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
DO $anonymous$
BEGIN
  IF public.is_admin_approved(NULL::uuid) THEN
    RAISE EXCEPTION 'FAIL: anonymous authority helper returned true.';
  END IF;
  RAISE NOTICE 'PASS: anonymous compatibility execute returns false without account access.';
END
$anonymous$;
RESET ROLE;

INSERT INTO public.churches(id, name)
VALUES
  ('fb810000-0000-0000-0000-000000000001', 'Synthetic policy church A'),
  ('fb810000-0000-0000-0000-000000000002', 'Synthetic policy church B');

INSERT INTO public.departments(id, church_id, name, is_active)
VALUES
  ('fb820000-0000-0000-0000-000000000001', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy department A1', true),
  ('fb820000-0000-0000-0000-000000000002', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy department A2', true),
  ('fb820000-0000-0000-0000-000000000003', 'fb810000-0000-0000-0000-000000000002', 'Synthetic policy department B1', true);

INSERT INTO public.people(id, church_id, display_name)
VALUES
  ('fb830000-0000-0000-0000-000000000001', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy department actor'),
  ('fb830000-0000-0000-0000-000000000002', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy scope zero'),
  ('fb830000-0000-0000-0000-000000000003', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy full actor'),
  ('fb830000-0000-0000-0000-000000000004', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy master'),
  ('fb830000-0000-0000-0000-000000000005', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy membership viewer'),
  ('fb830000-0000-0000-0000-000000000006', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy record A'),
  ('fb830000-0000-0000-0000-000000000007', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy record B'),
  ('fb830000-0000-0000-0000-000000000008', 'fb810000-0000-0000-0000-000000000001', 'Synthetic policy same-group viewer');

-- The local auth trigger creates profiles. Update those rows instead of
-- inserting duplicate profile fixtures. Keep the fixture insert under the
-- test owner: local service_role commonly has RLS bypass but no direct
-- auth.users table grant.
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('fb840000-0000-0000-0000-000000000001', 'policy-department@example.invalid', '{"full_name":"Synthetic policy department actor"}'),
  ('fb840000-0000-0000-0000-000000000002', 'policy-scope-zero@example.invalid', '{"full_name":"Synthetic policy scope zero"}'),
  ('fb840000-0000-0000-0000-000000000003', 'policy-full@example.invalid', '{"full_name":"Synthetic policy full actor"}'),
  ('fb840000-0000-0000-0000-000000000004', 'policy-master@example.invalid', '{"full_name":"Synthetic policy master"}'),
  ('fb840000-0000-0000-0000-000000000005', 'policy-viewer@example.invalid', '{"full_name":"Synthetic policy membership viewer"}'),
  ('fb840000-0000-0000-0000-000000000006', 'policy-same-group-viewer@example.invalid', '{"full_name":"Synthetic policy same-group viewer"}')
ON CONFLICT (id) DO NOTHING;

UPDATE public.profiles
SET church_id = 'fb810000-0000-0000-0000-000000000001',
    department_id = 'fb820000-0000-0000-0000-000000000001',
    person_id = CASE id
      WHEN 'fb840000-0000-0000-0000-000000000001' THEN 'fb830000-0000-0000-0000-000000000001'::uuid
      WHEN 'fb840000-0000-0000-0000-000000000002' THEN 'fb830000-0000-0000-0000-000000000002'::uuid
      WHEN 'fb840000-0000-0000-0000-000000000003' THEN 'fb830000-0000-0000-0000-000000000003'::uuid
      WHEN 'fb840000-0000-0000-0000-000000000004' THEN 'fb830000-0000-0000-0000-000000000004'::uuid
      WHEN 'fb840000-0000-0000-0000-000000000005' THEN 'fb830000-0000-0000-0000-000000000005'::uuid
      WHEN 'fb840000-0000-0000-0000-000000000006' THEN 'fb830000-0000-0000-0000-000000000008'::uuid
    END,
    role = CASE WHEN id IN ('fb840000-0000-0000-0000-000000000001', 'fb840000-0000-0000-0000-000000000002', 'fb840000-0000-0000-0000-000000000003', 'fb840000-0000-0000-0000-000000000004') THEN 'admin' ELSE 'member' END,
    admin_status = CASE WHEN id IN ('fb840000-0000-0000-0000-000000000001', 'fb840000-0000-0000-0000-000000000002', 'fb840000-0000-0000-0000-000000000003', 'fb840000-0000-0000-0000-000000000004') THEN 'approved' ELSE NULL END,
    is_master = (id = 'fb840000-0000-0000-0000-000000000004')
WHERE id IN (
  'fb840000-0000-0000-0000-000000000001',
  'fb840000-0000-0000-0000-000000000002',
  'fb840000-0000-0000-0000-000000000003',
  'fb840000-0000-0000-0000-000000000004',
  'fb840000-0000-0000-0000-000000000005',
  'fb840000-0000-0000-0000-000000000006'
);

INSERT INTO public.groups(id, church_id, department_id, name, is_active, active_from, ended_at)
VALUES
  ('fb850000-0000-0000-0000-000000000001', 'fb810000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000001', 'Synthetic policy group A', true, NULL, NULL),
  ('fb850000-0000-0000-0000-000000000002', 'fb810000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000001', 'Synthetic policy group B', true, NULL, NULL),
  ('fb850000-0000-0000-0000-000000000003', 'fb810000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000002', 'Synthetic policy group C', true, NULL, NULL);

INSERT INTO public.weeks(id, church_id, week_date, is_active)
VALUES
  ('fb860000-0000-0000-0000-000000000001', 'fb810000-0000-0000-0000-000000000001', CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer, true);

-- The viewer is deliberately a member of a different group. The published
-- prayer policy must not treat membership in the department as a read grant.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status, starts_at, ends_at
)
VALUES (
  'fb870000-0000-0000-0000-000000000001',
  'fb830000-0000-0000-0000-000000000005',
  'fb810000-0000-0000-0000-000000000001',
  'fb820000-0000-0000-0000-000000000001',
  'fb850000-0000-0000-0000-000000000002',
  'member', 'active', now() - interval '1 day', NULL
);

-- A separate ordinary member belongs to the published row's group. This
-- verifies that the same-group read branch remains available after removing
-- the old membership-admin bypass.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status, starts_at, ends_at
)
VALUES (
  'fb870000-0000-0000-0000-000000000002',
  'fb830000-0000-0000-0000-000000000008',
  'fb810000-0000-0000-0000-000000000001',
  'fb820000-0000-0000-0000-000000000001',
  'fb850000-0000-0000-0000-000000000001',
  'member', 'active', now() - interval '1 day', NULL
);

INSERT INTO public.account_admin_scopes(
  account_id, church_id, department_id, scope_role, status, starts_at,
  granted_at, grant_source
)
VALUES
  ('fb840000-0000-0000-0000-000000000001', 'fb810000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000001', 'department_pastor', 'active', now() - interval '1 hour', now() - interval '1 hour', 'manual'),
  ('fb840000-0000-0000-0000-000000000003', 'fb810000-0000-0000-0000-000000000001', NULL, 'church_admin', 'active', now() - interval '1 hour', now() - interval '1 hour', 'legacy_admin_backfill');

INSERT INTO public.attendance(
  id, week_id, group_id, person_id, recorded_group_id, recorded_department_id, status
)
VALUES
  ('fb880000-0000-0000-0000-000000000001', 'fb860000-0000-0000-0000-000000000001', 'fb850000-0000-0000-0000-000000000001', 'fb830000-0000-0000-0000-000000000006', 'fb850000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000001', 'present'),
  -- The row's group is in A1 but its recorded department is A2. The A1
  -- administrator must not receive it through the current group fallback.
  ('fb880000-0000-0000-0000-000000000002', 'fb860000-0000-0000-0000-000000000001', 'fb850000-0000-0000-0000-000000000002', 'fb830000-0000-0000-0000-000000000007', 'fb850000-0000-0000-0000-000000000002', 'fb820000-0000-0000-0000-000000000002', 'absent');

INSERT INTO public.prayer_entries(
  id, week_id, group_id, person_id, recorded_group_id, recorded_department_id,
  status, draft_content, draft_updated_at, content
)
VALUES
  ('fb890000-0000-0000-0000-000000000001', 'fb860000-0000-0000-0000-000000000001', 'fb850000-0000-0000-0000-000000000001', 'fb830000-0000-0000-0000-000000000006', 'fb850000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000001', 'draft', 'synthetic draft A', now(), 'synthetic content A'),
  ('fb890000-0000-0000-0000-000000000002', 'fb860000-0000-0000-0000-000000000001', 'fb850000-0000-0000-0000-000000000002', 'fb830000-0000-0000-0000-000000000007', 'fb850000-0000-0000-0000-000000000002', 'fb820000-0000-0000-0000-000000000002', 'draft', 'synthetic draft A2', now(), 'synthetic content A2'),
  -- Keep the published row on the same group but use the separate synthetic
  -- member so the canonical (week, person, recorded_group) key is unique.
  ('fb890000-0000-0000-0000-000000000003', 'fb860000-0000-0000-0000-000000000001', 'fb850000-0000-0000-0000-000000000001', 'fb830000-0000-0000-0000-000000000008', 'fb850000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000001', 'published', NULL, NULL, 'synthetic published A');

INSERT INTO public.person_department_details(
  person_id, department_id, family_name, notes
)
VALUES
  ('fb830000-0000-0000-0000-000000000006', 'fb820000-0000-0000-0000-000000000001', 'synthetic A1 family', 'synthetic A1 detail'),
  ('fb830000-0000-0000-0000-000000000007', 'fb820000-0000-0000-0000-000000000002', 'synthetic A2 family', 'synthetic A2 detail');
RESET ROLE;

-- A department role is valid only for its assigned department. Its church-wide
-- legacy helper is false, while the full backfill and master remain broad.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fb840000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $department$
DECLARE
  v_visible_attendance bigint;
  v_visible_drafts bigint;
  v_visible_details bigint;
  v_inserted_group uuid;
BEGIN
  IF public.is_admin_approved('fb810000-0000-0000-0000-000000000001')
     OR public.is_admin_approved(NULL::uuid) THEN
    RAISE EXCEPTION 'FAIL: department-only actor still satisfies is_admin_approved.';
  END IF;
  IF NOT public.can_manage_department(
    'fb810000-0000-0000-0000-000000000001',
    'fb820000-0000-0000-0000-000000000001'
  ) OR public.can_manage_department(
    'fb810000-0000-0000-0000-000000000001',
    'fb820000-0000-0000-0000-000000000002'
  ) THEN
    RAISE EXCEPTION 'FAIL: department role scope escaped or lost its department.';
  END IF;
  IF NOT public.can_manage_group_week_record_submission(
    'fb850000-0000-0000-0000-000000000001',
    'fb860000-0000-0000-0000-000000000001',
    'fb810000-0000-0000-0000-000000000001'
  ) OR public.can_manage_group_week_record_submission(
    'fb850000-0000-0000-0000-000000000003',
    'fb860000-0000-0000-0000-000000000001',
    'fb810000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: weekly group helper crossed the department boundary.';
  END IF;

  SELECT count(*) INTO v_visible_attendance
  FROM public.attendance
  WHERE id IN ('fb880000-0000-0000-0000-000000000001', 'fb880000-0000-0000-0000-000000000002');
  IF v_visible_attendance <> 1 THEN
    RAISE EXCEPTION 'FAIL: attendance recorded_department_id priority was not enforced; visible rows=%', v_visible_attendance;
  END IF;

  SELECT count(*) INTO v_visible_drafts
  FROM public.get_prayer_pending_drafts(ARRAY[
    'fb890000-0000-0000-0000-000000000001'::uuid,
    'fb890000-0000-0000-0000-000000000002'::uuid
  ]);
  IF v_visible_drafts <> 1 THEN
    RAISE EXCEPTION 'FAIL: pending prayer draft scope was not limited by recorded department; visible rows=%', v_visible_drafts;
  END IF;

  SELECT count(*) INTO v_visible_details
  FROM public.person_department_details
  WHERE person_id IN (
    'fb830000-0000-0000-0000-000000000006',
    'fb830000-0000-0000-0000-000000000007'
  );
  IF v_visible_details <> 1 THEN
    RAISE EXCEPTION 'FAIL: person department details escaped the assigned department; visible rows=%', v_visible_details;
  END IF;

  INSERT INTO public.groups(id, church_id, department_id, name, is_active, active_from, ended_at)
  VALUES ('fb850000-0000-0000-0000-000000000011', 'fb810000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000001', 'Synthetic policy writable A1', true, NULL, NULL)
  RETURNING id INTO v_inserted_group;
  IF v_inserted_group IS NULL THEN
    RAISE EXCEPTION 'FAIL: department actor could not manage its own group.';
  END IF;

  BEGIN
    INSERT INTO public.groups(id, church_id, department_id, name, is_active, active_from, ended_at)
    VALUES ('fb850000-0000-0000-0000-000000000012', 'fb810000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000002', 'Synthetic policy forbidden A2', true, NULL, NULL);
    RAISE EXCEPTION 'FAIL: department actor wrote another department group.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: department group write is limited to its assigned department.';
  END;

  BEGIN
    INSERT INTO public.no_meeting_days(id, department_id, week_date, reason, created_by)
    VALUES ('fb8a0000-0000-0000-0000-000000000001', 'fb820000-0000-0000-0000-000000000002', CURRENT_DATE, 'synthetic forbidden department', auth.uid());
    RAISE EXCEPTION 'FAIL: department actor wrote another department no-meeting row.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: no-meeting write is department-scoped.';
  END;

  RAISE NOTICE 'PASS: department actor has recorded attendance/prayer and own department management only.';
END
$department$;
RESET ROLE;

-- A member of a different group in the same department does not receive a
-- department-wide published-prayer read grant.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fb840000-0000-0000-0000-000000000005","role":"authenticated"}', true);
DO $different_group_member$
DECLARE
  v_visible_published bigint;
BEGIN
  SELECT count(*) INTO v_visible_published
  FROM public.prayer_entries
  WHERE id = 'fb890000-0000-0000-0000-000000000003';
  IF v_visible_published <> 0 THEN
    RAISE EXCEPTION 'FAIL: different-group member received another group published-prayer access.';
  END IF;
  RAISE NOTICE 'PASS: different-group member cannot read another group published prayer.';
END
$different_group_member$;
RESET ROLE;

-- A member of the published prayer's own group retains the ordinary
-- same-group read path.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fb840000-0000-0000-0000-000000000006","role":"authenticated"}', true);
DO $same_group_member$
DECLARE
  v_visible_published bigint;
BEGIN
  SELECT count(*) INTO v_visible_published
  FROM public.prayer_entries
  WHERE id = 'fb890000-0000-0000-0000-000000000003';
  IF v_visible_published <> 1 THEN
    RAISE EXCEPTION 'FAIL: same-group member lost published-prayer read access.';
  END IF;
  RAISE NOTICE 'PASS: same-group member can read the published prayer.';
END
$same_group_member$;
RESET ROLE;

-- A scope-zero approved account is still an approved profile for UI display,
-- but it has no global or department data authority until a scope is granted.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fb840000-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $scope_zero$
BEGIN
  IF public.is_admin_approved('fb810000-0000-0000-0000-000000000001')
     OR public.can_manage_department(
       'fb810000-0000-0000-0000-000000000001',
       'fb820000-0000-0000-0000-000000000001'
     ) THEN
    RAISE EXCEPTION 'FAIL: scope-zero approved account received an implicit administrator scope.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id IN (
      'fb830000-0000-0000-0000-000000000006',
      'fb830000-0000-0000-0000-000000000007'
    )
  ) THEN
    RAISE EXCEPTION 'FAIL: scope-zero account received department detail access.';
  END IF;
  RAISE NOTICE 'PASS: approved scope-zero account is fail-closed.';
END
$scope_zero$;
RESET ROLE;

-- A legacy full-admin backfill remains church-wide, while another church is
-- still excluded. Master remains global even without a local scope row.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fb840000-0000-0000-0000-000000000003","role":"authenticated"}', true);
DO $full$
BEGIN
  IF NOT public.is_admin_approved('fb810000-0000-0000-0000-000000000001')
     OR public.is_admin_approved('fb810000-0000-0000-0000-000000000002')
     OR NOT public.can_manage_department(
       'fb810000-0000-0000-0000-000000000001',
       'fb820000-0000-0000-0000-000000000002'
     ) THEN
    RAISE EXCEPTION 'FAIL: full church-admin backfill lost same-church breadth or crossed churches.';
  END IF;
END
$full$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fb840000-0000-0000-0000-000000000004","role":"authenticated"}', true);
DO $master$
BEGIN
  IF NOT public.is_admin_approved('fb810000-0000-0000-0000-000000000002')
     OR NOT public.can_manage_department(
       'fb810000-0000-0000-0000-000000000002',
       'fb820000-0000-0000-0000-000000000003'
     ) THEN
    RAISE EXCEPTION 'FAIL: master lost global authority.';
  END IF;
  RAISE NOTICE 'PASS: full church-admin backfill and master global authority remain available.';
END
$master$;
RESET ROLE;

ROLLBACK;
