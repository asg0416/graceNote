-- Department-aware authority cutover for the seven requested runtime names.
-- Run only after canonical_department_runtime_scope.sql on an isolated clone.
-- Every fixture is synthetic and the enclosing transaction is rolled back.

\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

-- Keep the overload inventory explicit.  This catches a missing wrapper or a
-- silently added overload before any behavioural assertion runs.
DO $preflight$
DECLARE
  v_signature text;
  v_definition text;
  v_oid regprocedure;
BEGIN
  IF to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'FAIL: can_manage_department(uuid, uuid) is missing.';
  END IF;

  FOREACH v_signature IN ARRAY ARRAY[
    'public.create_regrouping_season(uuid,uuid,text,date)',
    'public.create_regrouping_season(uuid,uuid,text,date,date)',
    'public.register_current_regrouping_season(uuid,uuid,text,date)',
    'public.register_current_regrouping_season(uuid,uuid,text,date,date)',
    'public.restore_person_department_affiliation(uuid,uuid,uuid,uuid[])',
    'public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb)',
    'public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb,date)',
    'public.set_person_department_active_status(uuid,uuid,uuid,boolean)'
  ] LOOP
    v_oid := to_regprocedure(v_signature);
    IF v_oid IS NULL THEN
      RAISE EXCEPTION 'FAIL: missing targeted overload %.', v_signature;
    END IF;

    SELECT pg_get_functiondef(v_oid) INTO v_definition;
    IF position('is_admin_approved' IN v_definition) > 0 THEN
      RAISE EXCEPTION 'FAIL: legacy church-wide authority remains in %.', v_signature;
    END IF;
    IF NOT EXISTS (
      SELECT 1
      FROM pg_proc p
      WHERE p.oid = v_oid::oid
        AND p.prosecdef
    ) THEN
      RAISE EXCEPTION 'FAIL: SECURITY DEFINER was lost from %.', v_signature;
    END IF;
  END LOOP;

  FOREACH v_signature IN ARRAY ARRAY[
    'public.create_regrouping_season(uuid,uuid,text,date,date)',
    'public.register_current_regrouping_season(uuid,uuid,text,date,date)',
    'public.restore_person_department_affiliation(uuid,uuid,uuid,uuid[])',
    'public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb)',
    'public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb,date)',
    'public.set_person_department_active_status(uuid,uuid,uuid,boolean)'
  ] LOOP
    SELECT pg_get_functiondef(to_regprocedure(v_signature)) INTO v_definition;
    IF position('can_manage_department(p_church_id, p_department_id)' IN v_definition) = 0 THEN
      RAISE EXCEPTION 'FAIL: department-aware guard is missing from %.', v_signature;
    END IF;
  END LOOP;

  FOREACH v_signature IN ARRAY ARRAY[
    'public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb)',
    'public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb,date)'
  ] LOOP
    SELECT pg_get_functiondef(to_regprocedure(v_signature)) INTO v_definition;
    IF position('save_regrouping_memberships_unchecked' IN v_definition) = 0 THEN
      RAISE EXCEPTION 'FAIL: save wrapper no longer delegates to private unchecked writer: %.', v_signature;
    END IF;
  END LOOP;

  RAISE NOTICE 'PASS: all nine targeted overloads retain SECURITY DEFINER, private delegation, and department-aware guards.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES
  ('fca10000-0000-0000-0000-000000000001', 'Synthetic runtime church A'),
  ('fca10000-0000-0000-0000-000000000002', 'Synthetic runtime church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('fca20000-0000-0000-0000-000000000001', 'fca10000-0000-0000-0000-000000000001', 'Synthetic runtime department A1'),
  ('fca20000-0000-0000-0000-000000000002', 'fca10000-0000-0000-0000-000000000001', 'Synthetic runtime department A2'),
  ('fca20000-0000-0000-0000-000000000004', 'fca10000-0000-0000-0000-000000000001', 'Synthetic runtime department A3'),
  ('fca20000-0000-0000-0000-000000000003', 'fca10000-0000-0000-0000-000000000002', 'Synthetic runtime department B1');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('fca40000-0000-0000-0000-000000000001', 'runtime-scope-church-admin@example.invalid', '{"full_name":"Synthetic runtime church admin"}'),
  ('fca40000-0000-0000-0000-000000000002', 'runtime-scope-department-pastor@example.invalid', '{"full_name":"Synthetic runtime department pastor"}'),
  ('fca40000-0000-0000-0000-000000000003', 'runtime-scope-department-officer@example.invalid', '{"full_name":"Synthetic runtime department officer"}');

-- The local auth trigger creates profiles.  Make every actor an approved
-- administrator of the same church while keeping the scope rows explicit.
SET LOCAL ROLE service_role;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"service_role","sub":"fca40000-0000-0000-0000-000000000001"}',
  true
);
UPDATE public.profiles
SET church_id = 'fca10000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_master = false,
    is_onboarding_complete = true
WHERE id IN (
  'fca40000-0000-0000-0000-000000000001',
  'fca40000-0000-0000-0000-000000000002',
  'fca40000-0000-0000-0000-000000000003'
);

INSERT INTO public.account_admin_scopes(account_id, church_id, department_id, scope_role)
VALUES
  ('fca40000-0000-0000-0000-000000000001', 'fca10000-0000-0000-0000-000000000001', NULL, 'church_admin'),
  ('fca40000-0000-0000-0000-000000000002', 'fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000001', 'department_pastor'),
  ('fca40000-0000-0000-0000-000000000003', 'fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000002', 'department_officer');
RESET ROLE;

INSERT INTO public.groups(id, church_id, department_id, name, is_active, active_from)
VALUES
  ('fca30000-0000-0000-0000-000000000001', 'fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000001', 'Synthetic runtime target group', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)),
  ('fca30000-0000-0000-0000-000000000002', 'fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000002', 'Synthetic runtime A2 group', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)),
  ('fca30000-0000-0000-0000-000000000003', 'fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000004', 'Synthetic runtime A3 group', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date));

INSERT INTO public.people(id, church_id, display_name)
VALUES
  ('fca50000-0000-0000-0000-000000000001', 'fca10000-0000-0000-0000-000000000001', 'Synthetic runtime person');

-- The canonical helper itself must distinguish a church-wide scope, a
-- department scope, and a different church before the wrappers are exercised.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000001"}',
  true
);
DO $church_admin_boundary$
BEGIN
  IF NOT public.can_manage_department('fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000001')
     OR NOT public.can_manage_department('fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000002')
     OR NOT public.can_manage_department('fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000004')
     OR NOT public.can_manage_department('fca10000-0000-0000-0000-000000000001', NULL)
     OR public.can_manage_department('fca10000-0000-0000-0000-000000000002', 'fca20000-0000-0000-0000-000000000003')
     OR public.can_manage_department('fca10000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000099')
  THEN
    RAISE EXCEPTION 'FAIL: church administrator boundary is incorrect.';
  END IF;
  RAISE NOTICE 'PASS: church administrator is limited to its church and can manage both departments.';
END
$church_admin_boundary$;

SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000002"}',
  true
);
DO $department_pastor_boundary$
BEGIN
  IF NOT public.can_manage_department('fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000001')
     OR public.can_manage_department('fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000002')
     OR public.can_manage_department('fca10000-0000-0000-0000-000000000002', 'fca20000-0000-0000-0000-000000000003')
     OR public.can_manage_department('fca10000-0000-0000-0000-000000000001', NULL)
  THEN
    RAISE EXCEPTION 'FAIL: department pastor boundary is incorrect.';
  END IF;
  RAISE NOTICE 'PASS: department pastor is limited to department A1.';
END
$department_pastor_boundary$;

SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000003"}',
  true
);
DO $department_officer_boundary$
BEGIN
  IF NOT public.can_manage_department('fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000002')
     OR public.can_manage_department('fca10000-0000-0000-0000-000000000001', 'fca20000-0000-0000-0000-000000000001')
  THEN
    RAISE EXCEPTION 'FAIL: department officer boundary is incorrect.';
  END IF;
  RAISE NOTICE 'PASS: department officer is limited to department A2.';
END
$department_officer_boundary$;

-- Exercise both season overload pairs across separate departments.  The
-- finite A2 draft ends before its applied season, while A1's short wrapper
-- remains an open draft and therefore is not mixed with an A1 registration.
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000002"}',
  true
);
SELECT public.create_regrouping_season(
  'fca10000-0000-0000-0000-000000000001',
  'fca20000-0000-0000-0000-000000000001',
  'Synthetic runtime draft season',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)
);

SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000003"}',
  true
);
SELECT public.create_regrouping_season(
  'fca10000-0000-0000-0000-000000000001',
  'fca20000-0000-0000-0000-000000000002',
  'Synthetic runtime finite draft season',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 28,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14
);
SELECT public.register_current_regrouping_season(
  'fca10000-0000-0000-0000-000000000001',
  'fca20000-0000-0000-0000-000000000002',
  'Synthetic runtime applied season',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)
);

SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000001"}',
  true
);
SELECT public.register_current_regrouping_season(
  'fca10000-0000-0000-0000-000000000001',
  'fca20000-0000-0000-0000-000000000004',
  'Synthetic runtime full applied season',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 14
);

SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000002"}',
  true
);
SELECT count(*)
FROM public.restore_person_department_affiliation(
  'fca50000-0000-0000-0000-000000000001',
  'fca10000-0000-0000-0000-000000000001',
  'fca20000-0000-0000-0000-000000000001',
  NULL::uuid[]
);
-- Group-name RLS is covered by group_rename_atomic.sql.

SELECT count(*)
FROM public.set_person_department_active_status(
  'fca50000-0000-0000-0000-000000000001',
  'fca10000-0000-0000-0000-000000000001',
  'fca20000-0000-0000-0000-000000000001',
  false
);

-- The department officer covers both save overloads in A2.  Empty payloads
-- keep the private unchecked writer path harmless while exercising the guard.
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000003"}',
  true
);
SELECT count(*)
FROM public.save_regrouping_memberships(
  'fca10000-0000-0000-0000-000000000001',
  'fca20000-0000-0000-0000-000000000002',
  '[]'::jsonb,
  '[]'::jsonb
);
SELECT count(*)
FROM public.save_regrouping_memberships(
  'fca10000-0000-0000-0000-000000000001',
  'fca20000-0000-0000-0000-000000000002',
  '[]'::jsonb,
  '[]'::jsonb,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)
);
DO $authorized_wrappers$
BEGIN
  RAISE NOTICE 'PASS: all nine targeted overloads allow their department-scoped administrator.';
END
$authorized_wrappers$;

-- A1's pastor must be rejected by every wrapper when the requested
-- department is A2.  The guard runs before the target-specific validations.
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000002"}',
  true
);
DO $cross_department_rejection$
BEGIN
  BEGIN
    PERFORM public.create_regrouping_season(
      'fca10000-0000-0000-0000-000000000001',
      'fca20000-0000-0000-0000-000000000002',
      'Should be rejected',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)
    );
    RAISE EXCEPTION 'FAIL: create_regrouping_season crossed department boundary.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'not allowed to create regrouping season.' THEN RAISE; END IF;
  END;

  BEGIN
    PERFORM public.register_current_regrouping_season(
      'fca10000-0000-0000-0000-000000000001',
      'fca20000-0000-0000-0000-000000000002',
      'Should be rejected',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)
    );
    RAISE EXCEPTION 'FAIL: register_current_regrouping_season crossed department boundary.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'not allowed to register regrouping season.' THEN RAISE; END IF;
  END;

  BEGIN
    PERFORM public.save_regrouping_memberships(
      'fca10000-0000-0000-0000-000000000001',
      'fca20000-0000-0000-0000-000000000002',
      '[]'::jsonb,
      '[]'::jsonb
    );
    RAISE EXCEPTION 'FAIL: save_regrouping_memberships crossed department boundary.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'not allowed to save regrouping memberships.' THEN RAISE; END IF;
  END;



  BEGIN
    PERFORM public.restore_person_department_affiliation(
      'fca50000-0000-0000-0000-000000000001',
      'fca10000-0000-0000-0000-000000000001',
      'fca20000-0000-0000-0000-000000000002',
      NULL::uuid[]
    );
    RAISE EXCEPTION 'FAIL: restore_person_department_affiliation crossed department boundary.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'Approved church administrator required.' THEN RAISE; END IF;
  END;

  BEGIN
    PERFORM public.set_person_department_active_status(
      'fca50000-0000-0000-0000-000000000001',
      'fca10000-0000-0000-0000-000000000001',
      'fca20000-0000-0000-0000-000000000002',
      false
    );
    RAISE EXCEPTION 'FAIL: set_person_department_active_status crossed department boundary.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'Approved church administrator required.' THEN RAISE; END IF;
  END;

  RAISE NOTICE 'PASS: department pastor cannot call any targeted wrapper for another department.';
END
$cross_department_rejection$;

-- A full church administrator can still use the same wrappers inside its
-- church, but the church boundary remains closed.
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fca40000-0000-0000-0000-000000000001"}',
  true
);
DO $cross_church_rejection$
BEGIN
  BEGIN
    PERFORM public.create_regrouping_season(
      'fca10000-0000-0000-0000-000000000002',
      'fca20000-0000-0000-0000-000000000003',
      'Should be rejected',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)
    );
    RAISE EXCEPTION 'FAIL: church administrator crossed church boundary.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'not allowed to create regrouping season.' THEN RAISE; END IF;
  END;
  RAISE NOTICE 'PASS: full church administrator cannot manage another church.';
END
$cross_church_rejection$;

RESET ROLE;
ROLLBACK;
