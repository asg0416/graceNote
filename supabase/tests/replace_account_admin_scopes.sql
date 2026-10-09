-- Isolated regression test for replace_account_admin_scopes.sql.
-- Run after account_admin_scopes.sql and its tests/candidate have been
-- installed. Every synthetic row is inside one transaction and is rolled
-- back at the end; no production data is changed.

\set ON_ERROR_STOP on
BEGIN;

GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

INSERT INTO public.churches(id, name)
VALUES
  ('fa910000-0000-0000-0000-000000000001', 'Synthetic atomic scope church A'),
  ('fa910000-0000-0000-0000-000000000002', 'Synthetic atomic scope church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('fb910000-0000-0000-0000-000000000001', 'fa910000-0000-0000-0000-000000000001', 'Synthetic atomic department A1'),
  ('fb910000-0000-0000-0000-000000000002', 'fa910000-0000-0000-0000-000000000001', 'Synthetic atomic department A2'),
  ('fb910000-0000-0000-0000-000000000003', 'fa910000-0000-0000-0000-000000000002', 'Synthetic atomic department B1');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('fc910000-0000-0000-0000-000000000001', 'atomic-scope-actor@example.invalid', '{"full_name":"Synthetic atomic scope actor"}'),
  ('fc910000-0000-0000-0000-000000000002', 'atomic-scope-target@example.invalid', '{"full_name":"Synthetic atomic scope target"}'),
  ('fc910000-0000-0000-0000-000000000003', 'atomic-scope-empty@example.invalid', '{"full_name":"Synthetic atomic scope empty"}'),
  ('fc910000-0000-0000-0000-000000000004', 'atomic-scope-cross@example.invalid', '{"full_name":"Synthetic atomic scope cross"}')
ON CONFLICT (id) DO NOTHING;

-- The local auth trigger creates profiles for these accounts. Reuse those
-- rows instead of inserting duplicate profiles in the fixture.
UPDATE public.profiles
SET church_id = 'fa910000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_master = false
WHERE id IN (
  'fc910000-0000-0000-0000-000000000001',
  'fc910000-0000-0000-0000-000000000002',
  'fc910000-0000-0000-0000-000000000003'
);

UPDATE public.profiles
SET church_id = 'fa910000-0000-0000-0000-000000000002',
    role = 'admin',
    admin_status = 'approved',
    is_master = false
WHERE id = 'fc910000-0000-0000-0000-000000000004';

DO $fixture_verify$
BEGIN
  IF (SELECT count(*) FROM public.profiles WHERE id IN (
    'fc910000-0000-0000-0000-000000000001',
    'fc910000-0000-0000-0000-000000000002',
    'fc910000-0000-0000-0000-000000000003',
    'fc910000-0000-0000-0000-000000000004'
  )) <> 4 THEN
    RAISE EXCEPTION 'FAIL: synthetic atomic-scope profiles were not created by the local auth setup.';
  END IF;
END
$fixture_verify$;

-- Use the trusted path for initial scope rows. The replacement calls below
-- exercise authenticated actor authorization separately.
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"sub":"fc910000-0000-0000-0000-000000000001","role":"service_role"}', true);
DO $fixture_scopes$
BEGIN
  PERFORM public.grant_account_admin_scope(
    'fc910000-0000-0000-0000-000000000001',
    'fa910000-0000-0000-0000-000000000001',
    'church_admin',
    NULL
  );
  PERFORM public.grant_account_admin_scope(
    'fc910000-0000-0000-0000-000000000002',
    'fa910000-0000-0000-0000-000000000001',
    'church_admin',
    NULL
  );
  PERFORM public.grant_account_admin_scope(
    'fc910000-0000-0000-0000-000000000002',
    'fa910000-0000-0000-0000-000000000001',
    'department_officer',
    'fb910000-0000-0000-0000-000000000001'
  );
  PERFORM public.grant_account_admin_scope(
    'fc910000-0000-0000-0000-000000000003',
    'fa910000-0000-0000-0000-000000000001',
    'church_admin',
    NULL
  );
  PERFORM public.grant_account_admin_scope(
    'fc910000-0000-0000-0000-000000000004',
    'fa910000-0000-0000-0000-000000000002',
    'church_admin',
    NULL
  );
END
$fixture_scopes$;
RESET ROLE;

-- A full church administrator can replace another approved account with
-- multiple department scopes. The previous church-wide scope is revoked in
-- the same transaction and the function returns the complete active set.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fc910000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $success$
DECLARE
  v_returned bigint;
  v_active bigint;
BEGIN
  SELECT count(*)
  INTO v_returned
  FROM public.replace_account_admin_scopes(
    'fc910000-0000-0000-0000-000000000002',
    'fa910000-0000-0000-0000-000000000001',
    jsonb_build_array(
      jsonb_build_object('scope_role', 'department_officer', 'department_id', 'fb910000-0000-0000-0000-000000000001'::text),
      jsonb_build_object('scope_role', 'department_pastor', 'department_id', 'fb910000-0000-0000-0000-000000000002'::text)
    )
  );

  SELECT count(*)
  INTO v_active
  FROM public.account_admin_scopes
  WHERE account_id = 'fc910000-0000-0000-0000-000000000002'
    AND church_id = 'fa910000-0000-0000-0000-000000000001'
    AND status = 'active';

  IF v_returned <> 2 OR v_active <> 2 THEN
    RAISE EXCEPTION 'FAIL: successful replacement did not return and retain exactly two active department scopes (returned %, active %).', v_returned, v_active;
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.account_admin_scopes
    WHERE account_id = 'fc910000-0000-0000-0000-000000000002'
      AND scope_role = 'church_admin'
      AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'FAIL: replacement left the old church-wide scope active.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.account_admin_scopes
    WHERE account_id = 'fc910000-0000-0000-0000-000000000002'
      AND scope_role = 'department_officer'
      AND department_id = 'fb910000-0000-0000-0000-000000000001'
      AND status = 'active'
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.account_admin_scopes
    WHERE account_id = 'fc910000-0000-0000-0000-000000000002'
      AND scope_role = 'department_pastor'
      AND department_id = 'fb910000-0000-0000-0000-000000000002'
      AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'FAIL: desired department scope set was not applied.';
  END IF;
  RAISE NOTICE 'PASS: replacement atomically applies a multi-department set and returns its active rows.';
END
$success$;

-- An empty desired set is valid and removes an account's explicit scopes.
DO $empty_scope$
DECLARE
  v_returned bigint;
  v_active bigint;
BEGIN
  SELECT count(*)
  INTO v_returned
  FROM public.replace_account_admin_scopes(
    'fc910000-0000-0000-0000-000000000003',
    'fa910000-0000-0000-0000-000000000001',
    '[]'::jsonb
  );
  SELECT count(*) INTO v_active
  FROM public.account_admin_scopes
  WHERE account_id = 'fc910000-0000-0000-0000-000000000003'
    AND status = 'active';
  IF v_returned <> 0 OR v_active <> 0 THEN
    RAISE EXCEPTION 'FAIL: empty desired scope set did not clear explicit scopes.';
  END IF;
  RAISE NOTICE 'PASS: scope zero is allowed without automatic promotion.';
END
$empty_scope$;

-- Every validation error occurs before the first grant, so the target's
-- successful state remains unchanged.
DO $validation$
DECLARE
  v_active_before bigint;
  v_active_after bigint;
BEGIN
  SELECT count(*) INTO v_active_before
  FROM public.account_admin_scopes
  WHERE account_id = 'fc910000-0000-0000-0000-000000000002'
    AND status = 'active';

  BEGIN
    PERFORM public.replace_account_admin_scopes(
      'fc910000-0000-0000-0000-000000000002',
      'fa910000-0000-0000-0000-000000000001',
      jsonb_build_array(
        jsonb_build_object('scope_role', 'church_admin', 'department_id', NULL),
        jsonb_build_object('scope_role', 'department_officer', 'department_id', 'fb910000-0000-0000-0000-000000000001'::text)
      )
    );
    RAISE EXCEPTION 'FAIL: mixed church-wide and department scopes were accepted.';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: church-wide and department scopes cannot be mixed.';
  END;

  BEGIN
    PERFORM public.replace_account_admin_scopes(
      'fc910000-0000-0000-0000-000000000002',
      'fa910000-0000-0000-0000-000000000001',
      jsonb_build_array(
        jsonb_build_object('scope_role', 'department_officer', 'department_id', 'fb910000-0000-0000-0000-000000000001'::text),
        jsonb_build_object('scope_role', 'department_pastor', 'department_id', 'fb910000-0000-0000-0000-000000000001'::text)
      )
    );
    RAISE EXCEPTION 'FAIL: one department received duplicate administrator roles.';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: duplicate department roles are rejected.';
  END;

  BEGIN
    PERFORM public.replace_account_admin_scopes(
      'fc910000-0000-0000-0000-000000000002',
      'fa910000-0000-0000-0000-000000000001',
      jsonb_build_array(
        jsonb_build_object('scope_role', 'department_officer', 'department_id', 'fb910000-0000-0000-0000-000000000001'::text),
        jsonb_build_object('scope_role', 'department_officer', 'department_id', 'fb910000-0000-0000-0000-000000000001'::text)
      )
    );
    RAISE EXCEPTION 'FAIL: duplicate desired scope entries were accepted.';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: duplicate desired scope entries are rejected.';
  END;

  BEGIN
    PERFORM public.replace_account_admin_scopes(
      'fc910000-0000-0000-0000-000000000002',
      'fa910000-0000-0000-0000-000000000001',
      jsonb_build_array(
        jsonb_build_object('scope_role', 'department_pastor', 'department_id', 'fb910000-0000-0000-0000-000000000003'::text)
      )
    );
    RAISE EXCEPTION 'FAIL: cross-church department was accepted.';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: cross-church department was rejected.';
  END;

  BEGIN
    PERFORM public.replace_account_admin_scopes(
      'fc910000-0000-0000-0000-000000000004',
      'fa910000-0000-0000-0000-000000000001',
      '[]'::jsonb
    );
    RAISE EXCEPTION 'FAIL: cross-church target account was accepted.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: cross-church target account was rejected.';
  END;

  BEGIN
    PERFORM public.replace_account_admin_scopes(
      'fc910000-0000-0000-0000-000000000002',
      'fa910000-0000-0000-0000-000000000001',
      '{}'::jsonb
    );
    RAISE EXCEPTION 'FAIL: non-array scope input was accepted.';
  EXCEPTION WHEN invalid_parameter_value THEN
    RAISE NOTICE 'PASS: non-array scope input was rejected.';
  END;

  SELECT count(*) INTO v_active_after
  FROM public.account_admin_scopes
  WHERE account_id = 'fc910000-0000-0000-0000-000000000002'
    AND status = 'active';
  IF v_active_after <> v_active_before THEN
    RAISE EXCEPTION 'FAIL: a rejected desired scope set changed the target state (before %, after %).', v_active_before, v_active_after;
  END IF;
END
$validation$;

-- If the target is also the actor, removing the last full scope must fail
-- after the tentative grant and roll that grant back with the revoke.
DO $atomic_failure$
DECLARE
  v_active bigint;
BEGIN
  BEGIN
    PERFORM public.replace_account_admin_scopes(
      'fc910000-0000-0000-0000-000000000001',
      'fa910000-0000-0000-0000-000000000001',
      jsonb_build_array(
        jsonb_build_object('scope_role', 'department_pastor', 'department_id', 'fb910000-0000-0000-0000-000000000002'::text)
      )
    );
    RAISE EXCEPTION 'FAIL: actor removed its last full church scope.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: last full scope guard rejected the replacement.';
  END;

  SELECT count(*) INTO v_active
  FROM public.account_admin_scopes
  WHERE account_id = 'fc910000-0000-0000-0000-000000000001'
    AND church_id = 'fa910000-0000-0000-0000-000000000001'
    AND status = 'active';
  IF v_active <> 1
     OR NOT EXISTS (
       SELECT 1
       FROM public.account_admin_scopes
       WHERE account_id = 'fc910000-0000-0000-0000-000000000001'
         AND scope_role = 'church_admin'
         AND department_id IS NULL
         AND status = 'active'
     )
     OR EXISTS (
       SELECT 1
       FROM public.account_admin_scopes
       WHERE account_id = 'fc910000-0000-0000-0000-000000000001'
         AND scope_role = 'department_pastor'
         AND department_id = 'fb910000-0000-0000-0000-000000000002'
         AND status = 'active'
     ) THEN
    RAISE EXCEPTION 'FAIL: failed replacement partially changed the actor scope set.';
  END IF;
  RAISE NOTICE 'PASS: a later revoke error rolled back the earlier grant.';
END
$atomic_failure$;
RESET ROLE;

-- The trusted service role may replace a scope set for a different church.
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"sub":"fc910000-0000-0000-0000-000000000001","role":"service_role"}', true);
DO $service_path$
DECLARE
  v_active bigint;
BEGIN
  PERFORM public.replace_account_admin_scopes(
    'fc910000-0000-0000-0000-000000000004',
    'fa910000-0000-0000-0000-000000000002',
    '[]'::jsonb
  );
  SELECT count(*) INTO v_active
  FROM public.account_admin_scopes
  WHERE account_id = 'fc910000-0000-0000-0000-000000000004'
    AND church_id = 'fa910000-0000-0000-0000-000000000002'
    AND status = 'active';
  IF v_active <> 0 THEN
    RAISE EXCEPTION 'FAIL: service role replacement did not clear the target scope set.';
  END IF;
  RAISE NOTICE 'PASS: service role can use the guarded replacement path.';
END
$service_path$;
RESET ROLE;

DO $metadata$
DECLARE
  v_trigger_exists boolean;
BEGIN
  IF has_function_privilege('anon', 'public.replace_account_admin_scopes(uuid,uuid,jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.replace_account_admin_scopes(uuid,uuid,jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.replace_account_admin_scopes(uuid,uuid,jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: replacement RPC privileges do not match the authenticated/service boundary.';
  END IF;
  SELECT EXISTS (
    SELECT 1
    FROM pg_trigger
    WHERE tgrelid = 'public.account_admin_scopes'::regclass
      AND tgname = 'account_admin_scopes_erasure_guard'
      AND NOT tgisinternal
  ) INTO v_trigger_exists;
  IF NOT v_trigger_exists THEN
    RAISE EXCEPTION 'FAIL: account scope erasure guard trigger is missing.';
  END IF;
  IF to_regprocedure('public.replace_account_admin_scopes(uuid,uuid,jsonb)') IS NULL THEN
    RAISE EXCEPTION 'FAIL: replacement RPC metadata is missing.';
  END IF;
  RAISE NOTICE 'PASS: replacement RPC metadata and erasure guard are present.';
END
$metadata$;

ROLLBACK;
