-- Synthetic regression for canonical_account_erasure_people.sql.
-- Run only after the candidate on an isolated local clone. Every fixture is
-- synthetic and rolled back. No DEV or remote database is touched.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

DO $preflight$
DECLARE
  v_prepare text;
  v_erase text;
  v_erase_without_delete text;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.profiles') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL
     OR to_regclass('public.departments') IS NULL
     OR to_regclass('public.member_directory') IS NULL
     OR to_regclass('private.account_erasure_jobs') IS NULL
     OR to_regprocedure('public.prepare_account_erasure(uuid,uuid,uuid)') IS NULL
     OR to_regprocedure('public.erase_account_database(uuid)') IS NULL THEN
    RAISE EXCEPTION 'FAIL: account-erasure canonical sources, job type, or workers are missing';
  END IF;

  SELECT pg_get_functiondef('public.prepare_account_erasure(uuid,uuid,uuid)'::regprocedure)
    INTO v_prepare;
  SELECT pg_get_functiondef('public.erase_account_database(uuid)'::regprocedure)
    INTO v_erase;
  IF position('public.member_directory' IN lower(coalesce(v_prepare, ''))) > 0
     OR coalesce(v_prepare, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION 'FAIL: prepare worker still directly reads a retired directory/profile source';
  END IF;
  v_erase_without_delete := replace(
    lower(coalesce(v_erase, '')),
    lower('DELETE FROM public.member_directory WHERE id=ANY(job.directory_ids);'),
    ''
  );
  IF position('public.member_directory' IN v_erase_without_delete) > 0
     OR coalesce(v_erase, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION 'FAIL: erase worker still directly reads a retired directory/profile source';
  END IF;
  IF position('DELETE FROM public.member_directory WHERE id=ANY(job.directory_ids);' IN v_erase) = 0 THEN
    RAISE EXCEPTION 'FAIL: member_directory deletion write was removed';
  END IF;
  IF position('array_agg(DISTINCT m.legacy_member_directory_id)' IN coalesce(v_prepare, '')) = 0
     OR position('FILTER (WHERE m.legacy_member_directory_id IS NOT NULL)' IN coalesce(v_prepare, '')) = 0
     OR position('public.memberships m' IN lower(coalesce(v_prepare, ''))) = 0 THEN
    RAISE EXCEPTION 'FAIL: directory_ids no longer use distinct canonical membership pointers';
  END IF;
  IF position('primary_profile_id' IN lower(coalesce(v_erase, ''))) = 0
     OR position('public.person_department_details' IN lower(coalesce(v_erase, ''))) = 0
     OR position('public.departments' IN lower(coalesce(v_erase, ''))) = 0
     OR position('department_transfer_members' IN lower(coalesce(v_erase, ''))) = 0 THEN
    RAISE EXCEPTION 'FAIL: canonical ownership/family/graduation guards changed';
  END IF;
  IF NOT has_function_privilege('service_role', 'public.prepare_account_erasure(uuid,uuid,uuid)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.erase_account_database(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: service-role worker grants changed';
  END IF;
  RAISE NOTICE 'PASS: erasure workers use canonical ownership, membership pointers, pdd/departments, and retain the MD delete/graduation guard.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES
  ('fcd10000-0000-0000-0000-000000000001', 'Synthetic erasure canonical church A'),
  ('fcd10000-0000-0000-0000-000000000002', 'Synthetic erasure canonical church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('fcd20000-0000-0000-0000-000000000001', 'fcd10000-0000-0000-0000-000000000001', 'Synthetic erasure canonical department A1'),
  ('fcd20000-0000-0000-0000-000000000002', 'fcd10000-0000-0000-0000-000000000001', 'Synthetic erasure canonical department A2'),
  ('fcd20000-0000-0000-0000-000000000003', 'fcd10000-0000-0000-0000-000000000002', 'Synthetic erasure canonical department B1');

INSERT INTO public.families(id, church_id, name)
VALUES (
  'fcd30000-0000-0000-0000-000000000001',
  'fcd10000-0000-0000-0000-000000000001',
  'Synthetic retained family'
);

INSERT INTO public.people(id, church_id, display_name, normalized_phone)
VALUES
  ('fcd40000-0000-0000-0000-000000000001', 'fcd10000-0000-0000-0000-000000000001', 'Synthetic erasure target', '01096660001'),
  ('fcd40000-0000-0000-0000-000000000002', 'fcd10000-0000-0000-0000-000000000001', 'Synthetic family detail holder', '01096660002');

INSERT INTO auth.users(id, email, raw_user_meta_data, raw_app_meta_data)
VALUES (
  'fcd50000-0000-0000-0000-000000000001',
  'canonical-erasure-target@example.invalid',
  '{"full_name":"Synthetic erasure target"}',
  '{"groo_erasure_test":true}'
)
ON CONFLICT (id) DO NOTHING;

-- The local auth trigger creates profiles; update the synthetic account so
-- its person/family ownership is canonical before preparation.
UPDATE public.profiles
SET church_id = 'fcd10000-0000-0000-0000-000000000001',
    department_id = 'fcd20000-0000-0000-0000-000000000001',
    family_id = 'fcd30000-0000-0000-0000-000000000001',
    person_id = 'fcd40000-0000-0000-0000-000000000001',
    role = 'member',
    admin_status = 'pending',
    is_master = false,
    is_onboarding_complete = true
WHERE id = 'fcd50000-0000-0000-0000-000000000001';
UPDATE public.people
SET primary_profile_id = 'fcd50000-0000-0000-0000-000000000001'
WHERE id = 'fcd40000-0000-0000-0000-000000000001';

-- A family detail row in the same church but a different department is the
-- canonical family existence proof. It has no legacy member_directory row.
INSERT INTO public.person_department_details(
  person_id, department_id, family_name, spouse_name, children_info, notes
)
VALUES (
  'fcd40000-0000-0000-0000-000000000002',
  'fcd20000-0000-0000-0000-000000000002',
  'Synthetic retained family',
  NULL,
  NULL,
  'pdd-only family reference must retain family row'
);

-- The legacy directory row supplies a pointer only. The current trigger creates
-- one canonical membership for it; the worker must collect that pointer from
-- memberships rather than reading this table for ownership.
INSERT INTO public.member_directory(
  id, church_id, department_id, full_name, group_name, role_in_group,
  profile_id, person_id, is_active, joined_at
)
VALUES (
  'fcd60000-0000-0000-0000-000000000001',
  'fcd10000-0000-0000-0000-000000000001',
  'fcd20000-0000-0000-0000-000000000001',
  'Legacy erasure label',
  NULL,
  'member',
  'fcd50000-0000-0000-0000-000000000001',
  'fcd40000-0000-0000-0000-000000000001',
  true,
  now() - interval '8 days'
);

-- Preserve the hosted DEV partial unique index while testing duplicate history.
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.memberships'::regclass AND attname='legacy_group_member_id' AND NOT attisdropped) THEN
  EXECUTE $sql$UPDATE public.memberships SET legacy_group_member_id='fcd99000-0000-0000-0000-000000000001' WHERE legacy_member_directory_id='fcd60000-0000-0000-0000-000000000001'$sql$;
 END IF;
END $$;

-- A closed duplicate pointer proves array_agg(DISTINCT ...) does not enqueue
-- the same legacy ID twice while preserving historical membership rows.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES (
  'fcd70000-0000-0000-0000-000000000001',
  'fcd40000-0000-0000-0000-000000000001',
  'fcd10000-0000-0000-0000-000000000001',
  'fcd20000-0000-0000-0000-000000000001',
  NULL,
  'member',
  'ended',
  now() - interval '30 days',
  now() - interval '20 days',
  'fcd60000-0000-0000-0000-000000000001'
);

INSERT INTO public.account_deletion_requests(id, user_id, status)
VALUES (
  'fcd80000-0000-0000-0000-000000000001',
  'fcd50000-0000-0000-0000-000000000001',
  'requested'
);
INSERT INTO auth.sessions(id, user_id, created_at, updated_at)
VALUES (
  'fcd90000-0000-0000-0000-000000000001',
  'fcd50000-0000-0000-0000-000000000001',
  now() - interval '1 minute',
  now()
);

SET LOCAL ROLE service_role;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"service_role","sub":"fcd50000-0000-0000-0000-000000000001"}',
  true
);

DO $behavior$
DECLARE
  v_result jsonb;
  v_count integer;
BEGIN
  v_result := public.prepare_account_erasure(
    'fcd80000-0000-0000-0000-000000000001',
    'fcd50000-0000-0000-0000-000000000001',
    'fcd90000-0000-0000-0000-000000000001'
  );
  IF v_result->>'phase' <> 'prepared' THEN
    RAISE EXCEPTION 'FAIL: canonical preparation did not create a prepared job';
  END IF;

  IF jsonb_array_length(v_result->'directory_ids') <> 1
     OR NOT ((v_result->'directory_ids') @> to_jsonb(ARRAY['fcd60000-0000-0000-0000-000000000001'::uuid])) THEN
    RAISE EXCEPTION 'FAIL: directory_ids were not collected distinctly from canonical memberships';
  END IF;

  SELECT count(*) INTO v_count
  FROM public.memberships
  WHERE person_id = 'fcd40000-0000-0000-0000-000000000001'
    AND legacy_member_directory_id = 'fcd60000-0000-0000-0000-000000000001';
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'FAIL: duplicate historical pointer fixture was not preserved';
  END IF;
  RAISE NOTICE 'PASS: preparation uses canonical people/profile ownership and one distinct legacy pointer for two membership history rows.';
END
$behavior$;

-- Revoke the synthetic session before the database erasure worker runs.
-- Keep the service_role JWT claim while returning to the fixture owner for
-- local metadata tables that are intentionally hidden from the service role.
RESET ROLE;
DELETE FROM auth.sessions
WHERE id = 'fcd90000-0000-0000-0000-000000000001';

DO $erase$
DECLARE
  v_result jsonb;
  v_count integer;
BEGIN
  v_result := public.erase_account_database('fcd80000-0000-0000-0000-000000000001');
  IF v_result->>'phase' <> 'database_erased' THEN
    RAISE EXCEPTION 'FAIL: database erasure did not complete';
  END IF;
  IF EXISTS(
    SELECT 1 FROM public.member_directory
    WHERE id = 'fcd60000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: retained member_directory deletion write did not run';
  END IF;
  IF EXISTS(
    SELECT 1 FROM public.memberships
    WHERE person_id = 'fcd40000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: target memberships remain after erasure';
  END IF;
  IF EXISTS(
    SELECT 1 FROM public.people
    WHERE id = 'fcd40000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: target person remains after erasure';
  END IF;
  SELECT count(*) INTO v_count
  FROM public.person_department_details
  WHERE person_id = 'fcd40000-0000-0000-0000-000000000002'
    AND department_id = 'fcd20000-0000-0000-0000-000000000002';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: other department pdd family proof changed';
  END IF;
  IF NOT EXISTS(
    SELECT 1 FROM public.families
    WHERE id = 'fcd30000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: family referenced only by pdd/departments was deleted';
  END IF;
  RAISE NOTICE 'PASS: erase keeps graduation cleanup path, removes canonical target records and legacy pointers, and retains pdd-owned family.';
END
$erase$;

-- The second call remains idempotent after the first successful worker pass.
DO $retry$
DECLARE
  v_result jsonb;
BEGIN
  v_result := public.erase_account_database('fcd80000-0000-0000-0000-000000000001');
  IF v_result->>'phase' <> 'database_erased' THEN
    RAISE EXCEPTION 'FAIL: idempotent erasure retry changed phase';
  END IF;
  RAISE NOTICE 'PASS: erasure retry remains idempotent.';
END
$retry$;

RESET ROLE;
RESET SESSION AUTHORIZATION;
ROLLBACK;
