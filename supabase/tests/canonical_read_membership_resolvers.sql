-- Synthetic regression for canonical_read_membership_resolvers.sql.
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
     OR to_regclass('public.person_department_details') IS NULL
     OR to_regclass('public.weekly_joint_groups') IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical read source or weekly joint table is missing';
  END IF;

  FOREACH v_name IN ARRAY ARRAY[
    'public.get_weekly_joint_group_roster(uuid)',
    'public.phase3_resolve_membership_snapshot(uuid,uuid,uuid,uuid)'
  ] LOOP
    SELECT pg_get_functiondef(v_name::regprocedure)
      INTO v_definition;
    IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) > 0
       OR coalesce(v_definition, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
      RAISE EXCEPTION 'FAIL: read function still directly references a retired table: %', v_name;
    END IF;
    IF position('public.people' IN lower(coalesce(v_definition, ''))) = 0
       OR position('public.memberships' IN lower(coalesce(v_definition, ''))) = 0 THEN
      RAISE EXCEPTION 'FAIL: canonical people/membership source missing: %', v_name;
    END IF;
    IF NOT has_function_privilege('authenticated', v_name, 'EXECUTE')
       OR NOT has_function_privilege('service_role', v_name, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: authenticated/service_role grant missing: %', v_name;
    END IF;
  END LOOP;

  IF has_function_privilege('anon', 'public.get_weekly_joint_group_roster(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: weekly roster read unexpectedly became anonymous';
  END IF;
  IF NOT has_function_privilege('anon', 'public.phase3_resolve_membership_snapshot(uuid,uuid,uuid,uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: snapshot resolver anonymous compatibility grant was removed';
  END IF;

  IF position('p_group_member_id' IN lower(pg_get_functiondef('public.phase3_resolve_membership_snapshot(uuid,uuid,uuid,uuid)'::regprocedure))) = 0 THEN
    RAISE EXCEPTION 'FAIL: deprecated snapshot resolver signature was changed';
  END IF;
  IF position('public.weekly_joint_group_scope_is_valid' IN lower(pg_get_functiondef('public.get_weekly_joint_group_roster(uuid)'::regprocedure))) = 0
     OR position('public.can_manage_department' IN lower(pg_get_functiondef('public.get_weekly_joint_group_roster(uuid)'::regprocedure))) = 0 THEN
    RAISE EXCEPTION 'FAIL: weekly roster authority/scope predicates were removed';
  END IF;
  RAISE NOTICE 'PASS: two read-only functions have canonical sources, preserved signatures, and preserved role grants.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES
  ('ba810000-0000-0000-0000-000000000001', 'Synthetic canonical read church A'),
  ('ba810000-0000-0000-0000-000000000002', 'Synthetic canonical read church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('ba820000-0000-0000-0000-000000000001', 'ba810000-0000-0000-0000-000000000001', 'Synthetic canonical read department A1'),
  ('ba820000-0000-0000-0000-000000000002', 'ba810000-0000-0000-0000-000000000001', 'Synthetic canonical read department A2'),
  ('ba820000-0000-0000-0000-000000000003', 'ba810000-0000-0000-0000-000000000002', 'Synthetic canonical read department B1');

INSERT INTO public.groups(id, church_id, department_id, name, active_from, ended_at, is_active)
VALUES
  ('ba830000-0000-0000-0000-000000000001', 'ba810000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000001', 'Synthetic acting group A1', (now() - interval '8 days')::date, NULL, true),
  ('ba830000-0000-0000-0000-000000000002', 'ba810000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000001', 'Synthetic source group A1', (now() - interval '8 days')::date, NULL, true),
  ('ba830000-0000-0000-0000-000000000003', 'ba810000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000002', 'Synthetic source group A2', (now() - interval '8 days')::date, NULL, true),
  ('ba830000-0000-0000-0000-000000000006', 'ba810000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000002', 'Synthetic acting group A2', (now() - interval '8 days')::date, NULL, true),
  ('ba830000-0000-0000-0000-000000000004', 'ba810000-0000-0000-0000-000000000002', 'ba820000-0000-0000-0000-000000000003', 'Synthetic source group B1', (now() - interval '8 days')::date, NULL, true),
  ('ba830000-0000-0000-0000-000000000005', 'ba810000-0000-0000-0000-000000000002', 'ba820000-0000-0000-0000-000000000003', 'Synthetic acting group B1', (now() - interval '8 days')::date, NULL, true);

INSERT INTO public.weeks(id, church_id, week_date, is_active)
VALUES
  ('ba840000-0000-0000-0000-000000000001', 'ba810000-0000-0000-0000-000000000001', CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer, true),
  ('ba840000-0000-0000-0000-000000000002', 'ba810000-0000-0000-0000-000000000002', CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer, true);

INSERT INTO public.people(id, church_id, display_name, normalized_phone)
VALUES
  ('ba850000-0000-0000-0000-000000000001', 'ba810000-0000-0000-0000-000000000001', 'Canonical joint roster person', '01098880001'),
  ('ba850000-0000-0000-0000-000000000002', 'ba810000-0000-0000-0000-000000000001', 'Expired joint roster person', '01098880002'),
  ('ba850000-0000-0000-0000-000000000003', 'ba810000-0000-0000-0000-000000000001', 'Canonical other department person', '01098880003'),
  ('ba850000-0000-0000-0000-000000000004', 'ba810000-0000-0000-0000-000000000002', 'Canonical other church person', '01098880004'),
  ('ba850000-0000-0000-0000-000000000005', 'ba810000-0000-0000-0000-000000000001', 'Synthetic department actor', '01098880005'),
  ('ba850000-0000-0000-0000-000000000006', 'ba810000-0000-0000-0000-000000000001', 'Synthetic master', '01098880006'),
  ('ba850000-0000-0000-0000-000000000007', 'ba810000-0000-0000-0000-000000000001', 'Ambiguous resolver person', '01098880007');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('ba860000-0000-0000-0000-000000000001', 'canonical-read-actor@example.invalid', '{"full_name":"Synthetic department actor"}'),
  ('ba860000-0000-0000-0000-000000000002', 'canonical-read-person@example.invalid', '{"full_name":"Canonical joint roster person"}'),
  ('ba860000-0000-0000-0000-000000000003', 'canonical-read-master@example.invalid', '{"full_name":"Synthetic master"}')
ON CONFLICT (id) DO NOTHING;

-- The local auth trigger creates profiles. Update those rows instead of
-- inserting duplicate profile fixtures.
UPDATE public.profiles
SET church_id = CASE id
      WHEN 'ba860000-0000-0000-0000-000000000001' THEN 'ba810000-0000-0000-0000-000000000001'::uuid
      WHEN 'ba860000-0000-0000-0000-000000000002' THEN 'ba810000-0000-0000-0000-000000000001'::uuid
      WHEN 'ba860000-0000-0000-0000-000000000003' THEN 'ba810000-0000-0000-0000-000000000001'::uuid
    END,
    department_id = CASE id
      WHEN 'ba860000-0000-0000-0000-000000000001' THEN 'ba820000-0000-0000-0000-000000000001'::uuid
      WHEN 'ba860000-0000-0000-0000-000000000002' THEN 'ba820000-0000-0000-0000-000000000001'::uuid
      WHEN 'ba860000-0000-0000-0000-000000000003' THEN 'ba820000-0000-0000-0000-000000000001'::uuid
    END,
    person_id = CASE id
      WHEN 'ba860000-0000-0000-0000-000000000001' THEN 'ba850000-0000-0000-0000-000000000005'::uuid
      WHEN 'ba860000-0000-0000-0000-000000000002' THEN 'ba850000-0000-0000-0000-000000000001'::uuid
      WHEN 'ba860000-0000-0000-0000-000000000003' THEN 'ba850000-0000-0000-0000-000000000006'::uuid
    END,
    role = 'admin',
    admin_status = 'approved',
    is_master = (id = 'ba860000-0000-0000-0000-000000000003'),
    is_onboarding_complete = true
WHERE id IN (
  'ba860000-0000-0000-0000-000000000001',
  'ba860000-0000-0000-0000-000000000002',
  'ba860000-0000-0000-0000-000000000003'
);

INSERT INTO public.account_admin_scopes(
  account_id, church_id, department_id, scope_role, status, starts_at,
  granted_at, grant_source
)
VALUES (
  'ba860000-0000-0000-0000-000000000001',
  'ba810000-0000-0000-0000-000000000001',
  'ba820000-0000-0000-0000-000000000001',
  'department_pastor',
  'active',
  now() - interval '1 hour',
  now() - interval '1 hour',
  'manual'
);

INSERT INTO public.person_department_details(
  person_id, department_id, family_name, spouse_name, children_info, notes
)
VALUES
  ('ba850000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000001', 'A1-only family detail', NULL, NULL, 'same department detail'),
  ('ba850000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000002', 'A2-only family detail', NULL, NULL, 'different department detail');

-- This legacy row exists only to prove the membership pointer remains a
-- nullable compatibility value. The candidate never reads its name/details.
-- Its trigger creates the canonical membership for the source group.
INSERT INTO public.member_directory(
  id, church_id, department_id, full_name, group_name, role_in_group,
  person_id, is_active, joined_at
)
VALUES (
  'ba870000-0000-0000-0000-000000000001',
  'ba810000-0000-0000-0000-000000000001',
  'ba820000-0000-0000-0000-000000000001',
  'Legacy label must not override people',
  'Synthetic source group A1',
  'member',
  'ba850000-0000-0000-0000-000000000001',
  true,
  now() - interval '8 days'
);

-- The retired directory trigger may mirror its legacy label into the person
-- cache; restore the canonical fixture value before exercising the read path.
UPDATE public.people
SET display_name = 'Canonical joint roster person'
WHERE id = 'ba850000-0000-0000-0000-000000000001';

-- A second legacy pointer is intentionally attached to two different people.
-- The resolver must fail closed instead of selecting an arbitrary identity.
INSERT INTO public.member_directory(
  id, church_id, department_id, full_name, group_name, role_in_group,
  person_id, is_active, joined_at
)
VALUES (
  'ba870000-0000-0000-0000-000000000002',
  'ba810000-0000-0000-0000-000000000001',
  'ba820000-0000-0000-0000-000000000001',
  'Ambiguous legacy label',
  NULL,
  'member',
  'ba850000-0000-0000-0000-000000000001',
  true,
  now() - interval '8 days'
);
UPDATE public.people
SET display_name = 'Canonical joint roster person'
WHERE id = 'ba850000-0000-0000-0000-000000000001';
-- Hosted DEV still retains the old partial unique index until APK cutover.
-- Give the existing synthetic row its explicit old pointer only when present.
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.memberships'::regclass AND attname='legacy_group_member_id' AND NOT attisdropped) THEN
  EXECUTE $sql$UPDATE public.memberships SET legacy_group_member_id='ba990000-0000-0000-0000-000000000001' WHERE legacy_member_directory_id='ba870000-0000-0000-0000-000000000002'$sql$;
 END IF;
END $$;
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES (
  'ba880000-0000-0000-0000-000000000005',
  'ba850000-0000-0000-0000-000000000007',
  'ba810000-0000-0000-0000-000000000001',
  'ba820000-0000-0000-0000-000000000001',
  'ba830000-0000-0000-0000-000000000001',
  'member',
  'active',
  now() - interval '8 days',
  NULL,
  'ba870000-0000-0000-0000-000000000002'
);

-- An ended period must remain outside the selected week's effective roster.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES
  ('ba880000-0000-0000-0000-000000000002', 'ba850000-0000-0000-0000-000000000002', 'ba810000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000001', 'ba830000-0000-0000-0000-000000000002', 'member', 'ended', now() - interval '30 days', now() - interval '10 days'),
  ('ba880000-0000-0000-0000-000000000003', 'ba850000-0000-0000-0000-000000000003', 'ba810000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000002', 'ba830000-0000-0000-0000-000000000003', 'member', 'active', now() - interval '8 days', NULL),
  ('ba880000-0000-0000-0000-000000000004', 'ba850000-0000-0000-0000-000000000004', 'ba810000-0000-0000-0000-000000000002', 'ba820000-0000-0000-0000-000000000003', 'ba830000-0000-0000-0000-000000000004', 'member', 'active', now() - interval '8 days', NULL);

INSERT INTO public.weekly_joint_groups(
  id, church_id, department_id, week_id, acting_group_id, source_group_id,
  created_by
)
VALUES
  ('ba890000-0000-0000-0000-000000000001', 'ba810000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000001', 'ba840000-0000-0000-0000-000000000001', 'ba830000-0000-0000-0000-000000000001', 'ba830000-0000-0000-0000-000000000002', 'ba860000-0000-0000-0000-000000000001'),
  ('ba890000-0000-0000-0000-000000000002', 'ba810000-0000-0000-0000-000000000001', 'ba820000-0000-0000-0000-000000000002', 'ba840000-0000-0000-0000-000000000001', 'ba830000-0000-0000-0000-000000000006', 'ba830000-0000-0000-0000-000000000003', 'ba860000-0000-0000-0000-000000000001'),
  ('ba890000-0000-0000-0000-000000000003', 'ba810000-0000-0000-0000-000000000002', 'ba820000-0000-0000-0000-000000000003', 'ba840000-0000-0000-0000-000000000002', 'ba830000-0000-0000-0000-000000000005', 'ba830000-0000-0000-0000-000000000004', 'ba860000-0000-0000-0000-000000000003');

SELECT set_config(
  'request.jwt.claims',
  '{"sub":"ba860000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
SET SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;

DO $department$
DECLARE
  v_count integer;
  v_directory_id uuid;
  v_group_member_id uuid;
  v_profile_id uuid;
  v_display_name text;
  v_membership_id uuid;
  v_person_id uuid;
  v_group_id uuid;
  v_department_id uuid;
BEGIN
  SELECT count(*), (array_agg(directory_member_id))[1], (array_agg(group_member_id))[1], (array_agg(profile_id))[1], min(display_name)
    INTO v_count, v_directory_id, v_group_member_id, v_profile_id, v_display_name
  FROM public.get_weekly_joint_group_roster('ba890000-0000-0000-0000-000000000001');
  IF v_count <> 1
     OR v_directory_id <> 'ba870000-0000-0000-0000-000000000001'
     OR v_group_member_id IS NOT NULL
     OR v_profile_id <> 'ba860000-0000-0000-0000-000000000002'
     OR v_display_name <> 'Canonical joint roster person' THEN
    RAISE EXCEPTION 'FAIL: weekly roster did not return canonical people/membership values.';
  END IF;

  SELECT person_id, membership_id, group_id, department_id
    INTO v_person_id, v_membership_id, v_group_id, v_department_id
  FROM public.phase3_resolve_membership_snapshot(
    NULL,
    'ba870000-0000-0000-0000-000000000001',
    'ba830000-0000-0000-0000-000000000002',
    'ba860000-0000-0000-0000-000000000002'
  );
  IF v_person_id <> 'ba850000-0000-0000-0000-000000000001'
     OR v_membership_id IS NULL
     OR v_group_id <> 'ba830000-0000-0000-0000-000000000002'
     OR v_department_id <> 'ba820000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: resolver did not resolve the membership legacy pointer canonically.';
  END IF;

  SELECT person_id, membership_id, group_id, department_id
    INTO v_person_id, v_membership_id, v_group_id, v_department_id
  FROM public.phase3_resolve_membership_snapshot(
    NULL,
    NULL,
    'ba830000-0000-0000-0000-000000000002',
    'ba860000-0000-0000-0000-000000000002'
  );
  IF v_person_id <> 'ba850000-0000-0000-0000-000000000001'
     OR v_membership_id IS NULL
     OR v_group_id <> 'ba830000-0000-0000-0000-000000000002'
     OR v_department_id <> 'ba820000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: resolver profile fallback no longer follows canonical people/membership.';
  END IF;

  SELECT person_id, membership_id, group_id, department_id
    INTO v_person_id, v_membership_id, v_group_id, v_department_id
  FROM public.phase3_resolve_membership_snapshot(
    NULL,
    'ba870000-0000-0000-0000-000000000002',
    NULL,
    NULL
  );
  IF v_person_id IS NOT NULL OR v_membership_id IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: ambiguous legacy pointer selected an arbitrary person or membership.';
  END IF;

  IF EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.memberships'::regclass AND attname='legacy_group_member_id' AND NOT attisdropped) THEN
    SELECT person_id,membership_id INTO v_person_id,v_membership_id
    FROM public.phase3_resolve_membership_snapshot('ba990000-0000-0000-0000-000000000001',NULL,NULL,NULL);
    IF v_person_id IS DISTINCT FROM 'ba850000-0000-0000-0000-000000000001'::uuid OR v_membership_id IS NULL THEN
      RAISE EXCEPTION 'FAIL: installed legacy group pointer input lost its canonical identity';
    END IF;
  END IF;

  SELECT count(*)
    INTO v_count
  FROM public.get_weekly_joint_group_roster('ba890000-0000-0000-0000-000000000002');
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL: department-scoped actor crossed into another department roster.';
  END IF;

  RAISE NOTICE 'PASS: canonical roster read, legacy-pointer resolver, profile fallback, ended-period filter, and department boundary verified.';
END
$department$;

SELECT set_config(
  'request.jwt.claims',
  '{"sub":"ba860000-0000-0000-0000-000000000003","role":"authenticated"}',
  true
);

DO $master$
DECLARE
  v_count integer;
  v_display_name text;
BEGIN
  SELECT count(*), min(display_name)
    INTO v_count, v_display_name
  FROM public.get_weekly_joint_group_roster('ba890000-0000-0000-0000-000000000003');
  IF v_count <> 1 OR v_display_name <> 'Canonical other church person' THEN
    RAISE EXCEPTION 'FAIL: master global roster read was not preserved.';
  END IF;
  RAISE NOTICE 'PASS: master retains the global weekly roster read path.';
END
$master$;

RESET ROLE;
RESET SESSION AUTHORIZATION;
ROLLBACK;
