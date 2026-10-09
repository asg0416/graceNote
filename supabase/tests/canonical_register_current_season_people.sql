-- Synthetic regression for canonical_register_current_season_people.sql.
-- Run only after the candidate on an isolated local clone. Every fixture is
-- synthetic and the transaction is rolled back. No DEV or remote database is
-- touched by this test.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

DO $preflight$
DECLARE
  v_definition text;
  v_wrapper text;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL
     OR to_regclass('public.regrouping_seasons') IS NULL
     OR to_regclass('public.regrouping_plan_groups') IS NULL
     OR to_regclass('public.regrouping_plan_assignments') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL
     OR to_regprocedure('public.register_current_regrouping_season(uuid,uuid,text,date)') IS NULL
     OR to_regprocedure('public.register_current_regrouping_season(uuid,uuid,text,date,date)') IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical current-season source, helper, table, or overload is missing';
  END IF;

  SELECT pg_get_functiondef('public.register_current_regrouping_season(uuid,uuid,text,date,date)'::regprocedure)
    INTO v_definition;
  IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) > 0
     OR coalesce(v_definition, '') ~* 'public[.]member_profiles|public[.]group_members'
     OR position('md.full_name' IN lower(coalesce(v_definition, ''))) > 0 THEN
    RAISE EXCEPTION 'FAIL: current-season registration still reads a retired directory/profile source';
  END IF;
  IF position('public.people p' IN lower(coalesce(v_definition, ''))) = 0
     OR position('public.memberships m' IN lower(coalesce(v_definition, ''))) = 0
     OR position('can_manage_department(p_church_id, p_department_id)' IN coalesce(v_definition, '')) = 0 THEN
    RAISE EXCEPTION 'FAIL: canonical people/membership source or department authority guard is missing';
  END IF;
  IF position('source_member_directory_id' IN lower(coalesce(v_definition, ''))) = 0
     OR position('legacy_member_directory_id' IN lower(coalesce(v_definition, ''))) = 0
     OR position('starts_week_date' IN lower(coalesce(v_definition, ''))) = 0
     OR position('ends_week_date' IN lower(coalesce(v_definition, ''))) = 0
     OR position('on conflict do nothing' IN lower(coalesce(v_definition, ''))) = 0 THEN
    RAISE EXCEPTION 'FAIL: current-season source/period/conflict contract changed';
  END IF;
  SELECT pg_get_functiondef('public.register_current_regrouping_season(uuid,uuid,text,date)'::regprocedure)
    INTO v_wrapper;
  IF position('public.register_current_regrouping_season(' IN lower(coalesce(v_wrapper, ''))) = 0
     OR position('null::date' IN lower(coalesce(v_wrapper, ''))) = 0 THEN
    RAISE EXCEPTION 'FAIL: four-argument wrapper no longer delegates with a null end date';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.register_current_regrouping_season(uuid,uuid,text,date,date)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.register_current_regrouping_season(uuid,uuid,text,date,date)', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: current-season execute grants changed';
  END IF;
  RAISE NOTICE 'PASS: current-season registration has canonical sources, preserved wrapper/period contract, and department authority guard.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES
  ('fcb10000-0000-0000-0000-000000000001', 'Synthetic current-season church A'),
  ('fcb10000-0000-0000-0000-000000000002', 'Synthetic current-season church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('fcb20000-0000-0000-0000-000000000001', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic current-season department A1'),
  ('fcb20000-0000-0000-0000-000000000002', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic current-season department A2'),
  ('fcb20000-0000-0000-0000-000000000003', 'fcb10000-0000-0000-0000-000000000002', 'Synthetic current-season department B1');

INSERT INTO public.groups(id, church_id, department_id, name, color_hex, is_active, active_from)
VALUES
  ('fcb30000-0000-0000-0000-000000000001', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'Synthetic current-season target group', '#123456', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 7),
  ('fcb30000-0000-0000-0000-000000000002', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000002', 'Synthetic current-season other department group', '#654321', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 7),
  ('fcb30000-0000-0000-0000-000000000003', 'fcb10000-0000-0000-0000-000000000002', 'fcb20000-0000-0000-0000-000000000003', 'Synthetic current-season other church group', '#abcdef', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 7);

INSERT INTO public.people(id, church_id, display_name, normalized_phone)
VALUES
  ('fcb40000-0000-0000-0000-000000000001', 'fcb10000-0000-0000-0000-000000000001', 'Canonical season leader', '01097770001'),
  ('fcb40000-0000-0000-0000-000000000002', 'fcb10000-0000-0000-0000-000000000001', 'Canonical season member', '01097770002'),
  ('fcb40000-0000-0000-0000-000000000003', 'fcb10000-0000-0000-0000-000000000001', 'Canonical other department member', '01097770003');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES (
  'fcb50000-0000-0000-0000-000000000001',
  'canonical-current-season-actor@example.invalid',
  '{"full_name":"Synthetic current-season actor"}'
)
ON CONFLICT (id) DO NOTHING;

-- The local auth trigger creates profiles. Update the row instead of
-- inserting a duplicate profile fixture.
UPDATE public.profiles
SET church_id = 'fcb10000-0000-0000-0000-000000000001',
    department_id = 'fcb20000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_master = false,
    is_onboarding_complete = true
WHERE id = 'fcb50000-0000-0000-0000-000000000001';

INSERT INTO public.account_admin_scopes(account_id, church_id, department_id, scope_role)
VALUES (
  'fcb50000-0000-0000-0000-000000000001',
  'fcb10000-0000-0000-0000-000000000001',
  'fcb20000-0000-0000-0000-000000000001',
  'department_pastor'
);

INSERT INTO public.person_department_details(
  person_id, department_id, family_name, spouse_name, children_info, notes
)
VALUES
  ('fcb40000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'A1-only detail', NULL, NULL, 'canonical detail stays department-owned'),
  ('fcb40000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000002', 'A2-only detail', NULL, NULL, 'must not affect A1 assignment');

-- This legacy projection supplies only a compatibility pointer. Its divergent
-- label must not become the source for the canonical assignment ordering.
-- The local trigger creates the canonical leader membership for the target group.
INSERT INTO public.member_directory(
  id, church_id, department_id, full_name, group_name, role_in_group,
  person_id, is_active, joined_at
)
VALUES (
  'fcb60000-0000-0000-0000-000000000001',
  'fcb10000-0000-0000-0000-000000000001',
  'fcb20000-0000-0000-0000-000000000001',
  'Retired directory leader label',
  'Synthetic current-season target group',
  'leader',
  'fcb40000-0000-0000-0000-000000000001',
  true,
  now() - interval '8 days'
);

-- Restore the canonical identity after the legacy projection trigger runs.
UPDATE public.people
SET display_name = 'Canonical season leader'
WHERE id = 'fcb40000-0000-0000-0000-000000000001';

-- This canonical membership has no legacy pointer and must still be included.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES (
  'fcb70000-0000-0000-0000-000000000001',
  'fcb40000-0000-0000-0000-000000000002',
  'fcb10000-0000-0000-0000-000000000001',
  'fcb20000-0000-0000-0000-000000000001',
  'fcb30000-0000-0000-0000-000000000001',
  'member',
  'active',
  now() - interval '3 days',
  NULL,
  NULL
), (
  'fcb70000-0000-0000-0000-000000000002',
  'fcb40000-0000-0000-0000-000000000003',
  'fcb10000-0000-0000-0000-000000000001',
  'fcb20000-0000-0000-0000-000000000002',
  'fcb30000-0000-0000-0000-000000000002',
  'member',
  'active',
  now() - interval '3 days',
  NULL,
  NULL
);

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fcb50000-0000-0000-0000-000000000001"}',
  true
);

DO $behavior$
DECLARE
  v_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date);
  v_end_week date := v_week + 14;
  v_season_id uuid;
  v_plan_group_id uuid;
  v_leader_membership_id uuid;
  v_count integer;
  v_leader_source_member uuid;
  v_leader_source_membership uuid;
  v_leader_role text;
  v_leader_start date;
  v_leader_end date;
  v_member_source_member uuid;
  v_member_source_membership uuid;
  v_member_start date;
  v_member_end date;
  v_leader_person uuid;
BEGIN
  IF NOT public.can_manage_department(
    'fcb10000-0000-0000-0000-000000000001',
    'fcb20000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: synthetic department actor lacks target department scope';
  END IF;

  v_season_id := public.register_current_regrouping_season(
    'fcb10000-0000-0000-0000-000000000001',
    'fcb20000-0000-0000-0000-000000000001',
    'Synthetic canonical current season',
    v_week,
    v_end_week
  );
  IF v_season_id IS NULL THEN
    RAISE EXCEPTION 'FAIL: current-season registration returned no season id';
  END IF;

  SELECT count(*) INTO v_count
  FROM public.regrouping_seasons
  WHERE id = v_season_id
    AND church_id = 'fcb10000-0000-0000-0000-000000000001'
    AND department_id = 'fcb20000-0000-0000-0000-000000000001'
    AND status = 'applied'
    AND effective_week_date = v_week
    AND end_week_date = v_end_week;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: season identity/status/period changed';
  END IF;

  SELECT count(*) INTO v_count
  FROM public.regrouping_plan_groups
  WHERE season_id = v_season_id;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: current season included a group outside the requested department';
  END IF;

  SELECT id, leader_person_id
    INTO v_plan_group_id, v_leader_person
  FROM public.regrouping_plan_groups
  WHERE season_id = v_season_id
    AND source_group_id = 'fcb30000-0000-0000-0000-000000000001';
  IF v_plan_group_id IS NULL OR v_leader_person <> 'fcb40000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: plan group leader/person mapping changed';
  END IF;

  SELECT id INTO v_leader_membership_id
  FROM public.memberships
  WHERE legacy_member_directory_id = 'fcb60000-0000-0000-0000-000000000001'
    AND person_id = 'fcb40000-0000-0000-0000-000000000001';
  IF v_leader_membership_id IS NULL THEN
    RAISE EXCEPTION 'FAIL: synthetic legacy pointer did not resolve to a canonical membership';
  END IF;

  SELECT source_member_directory_id, source_membership_id, role_in_group,
         starts_week_date, ends_week_date
    INTO v_leader_source_member, v_leader_source_membership, v_leader_role,
         v_leader_start, v_leader_end
  FROM public.regrouping_plan_assignments
  WHERE season_id = v_season_id
    AND person_id = 'fcb40000-0000-0000-0000-000000000001';
  IF v_leader_source_member <> 'fcb60000-0000-0000-0000-000000000001'
     OR v_leader_source_membership <> v_leader_membership_id
     OR v_leader_role <> 'leader'
     OR v_leader_start <> v_week
     OR v_leader_end <> v_end_week THEN
    RAISE EXCEPTION 'FAIL: leader source pointer, role, or period changed';
  END IF;

  SELECT source_member_directory_id, source_membership_id,
         starts_week_date, ends_week_date
    INTO v_member_source_member, v_member_source_membership, v_member_start, v_member_end
  FROM public.regrouping_plan_assignments
  WHERE season_id = v_season_id
    AND person_id = 'fcb40000-0000-0000-0000-000000000002';
  IF v_member_source_member IS NOT NULL
     OR v_member_source_membership <> 'fcb70000-0000-0000-0000-000000000001'
     OR v_member_start <> v_week
     OR v_member_end <> v_end_week THEN
    RAISE EXCEPTION 'FAIL: canonical membership without a legacy pointer was not preserved';
  END IF;

  SELECT count(*) INTO v_count
  FROM public.regrouping_plan_assignments
  WHERE season_id = v_season_id;
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'FAIL: assignment count or department boundary changed';
  END IF;

  -- A department-scoped actor must not register an adjacent department season.
  BEGIN
    PERFORM public.register_current_regrouping_season(
      'fcb10000-0000-0000-0000-000000000001',
      'fcb20000-0000-0000-0000-000000000002',
      'Should be rejected',
      v_week,
      NULL
    );
    RAISE EXCEPTION 'FAIL: current-season registration crossed department boundary';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'not allowed to register regrouping season.' THEN
      RAISE;
    END IF;
  END;

  RAISE NOTICE 'PASS: current-season identity, canonical people/membership assignments, legacy pointer preservation, periods, and department boundary verified.';
END
$behavior$;

-- The details table remains department-owned and is not copied into the
-- assignment projection. Verify both synthetic rows physically while using
-- the fixture owner; this avoids changing the authenticated read policy.
SET LOCAL ROLE service_role;
DO $details$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.person_department_details
  WHERE person_id = 'fcb40000-0000-0000-0000-000000000001';
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'FAIL: department detail rows were changed or collapsed';
  END IF;
  RAISE NOTICE 'PASS: department-owned detail rows remain unchanged and are not copied across departments.';
END
$details$;

RESET ROLE;
RESET SESSION AUTHORIZATION;
ROLLBACK;
