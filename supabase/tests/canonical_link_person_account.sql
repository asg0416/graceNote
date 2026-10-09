-- Department-aware authority cutover for the final member-directory RPCs.
-- Run only after canonical_last_department_scope.sql on an isolated clone.
-- Every fixture is synthetic and the enclosing transaction is rolled back.

\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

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
    'public.move_member_directory_to_group(uuid,uuid,uuid,date)',
    'public.set_member_directory_active_status(uuid,boolean)',
    'public.link_member_account(uuid,uuid)'
  ] LOOP
    v_oid := to_regprocedure(v_signature);
    IF v_oid IS NULL THEN
      RAISE EXCEPTION 'FAIL: missing targeted RPC %.', v_signature;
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

  SELECT pg_get_functiondef(
    'public.link_member_account(uuid,uuid)'::regprocedure
  ) INTO v_definition;
  IF position(
       'can_manage_department(directory.church_id,NULL)'
       IN v_definition
     ) = 0
     OR position('can_claim_verified_person' IN v_definition) = 0
     OR position('profile_person_has_history' IN v_definition) = 0
  THEN
    RAISE EXCEPTION 'FAIL: link caller/person proof or department guard changed.';
  END IF;

  SELECT pg_get_functiondef(
    'public.move_member_directory_to_group(uuid,uuid,uuid,date)'::regprocedure
  ) INTO v_definition;
  IF position(
       'can_manage_department(v_member.church_id, v_member.department_id)'
       IN v_definition
     ) = 0
     OR position('move_member_directory_to_group_unchecked' IN v_definition) = 0
  THEN
    RAISE EXCEPTION 'FAIL: move guard or unchecked delegation changed.';
  END IF;

  SELECT pg_get_functiondef(
    'public.set_member_directory_active_status(uuid,boolean)'::regprocedure
  ) INTO v_definition;
  IF position(
       'can_manage_department(v_existing.church_id,v_existing.department_id)'
       IN v_definition
     ) = 0
     OR position('check_group_leader_permission' IN v_definition) = 0
  THEN
    RAISE EXCEPTION 'FAIL: set guard or group-leader fallback changed.';
  END IF;

  RAISE NOTICE 'PASS: all three targeted RPCs retain SECURITY DEFINER, person proof, unchecked delegation, and group-leader fallback.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES
  ('fcb10000-0000-0000-0000-000000000001', 'Synthetic final scope church A'),
  ('fcb10000-0000-0000-0000-000000000002', 'Synthetic final scope church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('fcb20000-0000-0000-0000-000000000001', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic final scope department A1'),
  ('fcb20000-0000-0000-0000-000000000002', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic final scope department A2'),
  ('fcb20000-0000-0000-0000-000000000003', 'fcb10000-0000-0000-0000-000000000002', 'Synthetic final scope department B1');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('fcb40000-0000-0000-0000-000000000001', 'final-scope-church-admin@example.invalid', '{"full_name":"Synthetic final church admin"}'),
  ('fcb40000-0000-0000-0000-000000000002', 'final-scope-department-admin@example.invalid', '{"full_name":"Synthetic final department admin"}'),
  ('fcb40000-0000-0000-0000-000000000003', 'final-scope-group-leader@example.invalid', '{"full_name":"Synthetic final group leader"}'),
  ('fcb40000-0000-0000-0000-000000000004', 'final-scope-ordinary-member@example.invalid', '{"full_name":"Synthetic final ordinary member"}'),
  ('fcb40000-0000-0000-0000-000000000005', 'final-scope-link-account@example.invalid', '{"full_name":"Synthetic final link person"}');

-- People are inserted before the profile person link so deferred identity
-- consistency checks also exercise the canonical person relationship.
INSERT INTO public.people(id, church_id, display_name, normalized_phone, primary_profile_id)
VALUES
  ('fcb50000-0000-0000-0000-000000000001', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic move person', '01020000001', NULL),
  ('fcb50000-0000-0000-0000-000000000002', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic link person', '01020000002', NULL),
  ('fcb50000-0000-0000-0000-000000000003', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic group leader person', '01020000003', 'fcb40000-0000-0000-0000-000000000003'),
  ('fcb50000-0000-0000-0000-000000000004', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic A2 person', '01020000004', NULL),
  ('fcb50000-0000-0000-0000-000000000005', 'fcb10000-0000-0000-0000-000000000002', 'Synthetic B1 person', '01020000005', NULL),
  ('fcb50000-0000-0000-0000-000000000006', 'fcb10000-0000-0000-0000-000000000001', 'Synthetic proof person', '01020000006', NULL);

SET LOCAL ROLE service_role;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"service_role","sub":"fcb40000-0000-0000-0000-000000000001"}',
  true
);
UPDATE public.profiles
SET church_id = 'fcb10000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_master = false,
    is_onboarding_complete = true,
    department_id = NULL
WHERE id = 'fcb40000-0000-0000-0000-000000000001';

UPDATE public.profiles
SET church_id = 'fcb10000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_master = false,
    is_onboarding_complete = true,
    department_id = 'fcb20000-0000-0000-0000-000000000001'
WHERE id = 'fcb40000-0000-0000-0000-000000000002';

UPDATE public.profiles
SET church_id = 'fcb10000-0000-0000-0000-000000000001',
    role = 'member',
    admin_status = 'none',
    is_master = false,
    is_onboarding_complete = true,
    department_id = 'fcb20000-0000-0000-0000-000000000001',
    person_id = 'fcb50000-0000-0000-0000-000000000003'
WHERE id = 'fcb40000-0000-0000-0000-000000000003';

UPDATE public.profiles
SET church_id = 'fcb10000-0000-0000-0000-000000000001',
    role = 'member',
    admin_status = 'none',
    is_master = false,
    is_onboarding_complete = true,
    department_id = 'fcb20000-0000-0000-0000-000000000001'
WHERE id = 'fcb40000-0000-0000-0000-000000000004';

UPDATE public.profiles
SET church_id = 'fcb10000-0000-0000-0000-000000000001',
    role = 'member',
    admin_status = 'none',
    is_master = false,
    is_onboarding_complete = true,
    department_id = 'fcb20000-0000-0000-0000-000000000001',
    full_name = 'Synthetic link person',
    phone = '010-2000-0002'
WHERE id = 'fcb40000-0000-0000-0000-000000000005';

INSERT INTO public.account_admin_scopes(account_id, church_id, department_id, scope_role)
VALUES
  ('fcb40000-0000-0000-0000-000000000001', 'fcb10000-0000-0000-0000-000000000001', NULL, 'church_admin'),
  ('fcb40000-0000-0000-0000-000000000002', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'department_pastor');
RESET ROLE;

-- This test intentionally creates no legacy directory rows.
SET CONSTRAINTS ALL IMMEDIATE;

-- The scoped administrator can access A1 only; the full administrator keeps
-- the same-church all-department behaviour and cannot cross into church B.

DELETE FROM public.member_directory WHERE id='fcb60000-0000-0000-0000-000000000002';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000002"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.link_person_account('fcb50000-0000-0000-0000-000000000002','fcb40000-0000-0000-0000-000000000005');
  RAISE EXCEPTION 'FAIL department staff linked canonical account';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END $$;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000001"}',true);
SELECT public.link_person_account('fcb50000-0000-0000-0000-000000000002','fcb40000-0000-0000-0000-000000000005');
SELECT public.link_person_account('fcb50000-0000-0000-0000-000000000002','fcb40000-0000-0000-0000-000000000005');
DO $$ BEGIN
 BEGIN
  PERFORM public.link_person_account('fcb50000-0000-0000-0000-000000000006','fcb40000-0000-0000-0000-000000000005');
  RAISE EXCEPTION 'FAIL mismatched person proof accepted';
 EXCEPTION WHEN check_violation THEN
  IF SQLERRM <> 'Confirm the same name and verified account phone before linking.' THEN RAISE; END IF;
 END;
 BEGIN
  PERFORM public.link_person_account('fcb50000-0000-0000-0000-000000000005','fcb40000-0000-0000-0000-000000000005');
  RAISE EXCEPTION 'FAIL administrator crossed church boundary';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT person_id FROM public.profiles WHERE id='fcb40000-0000-0000-0000-000000000005') IS DISTINCT FROM 'fcb50000-0000-0000-0000-000000000002'::uuid THEN RAISE EXCEPTION 'FAIL canonical account link'; END IF;
 IF (SELECT primary_profile_id FROM public.people WHERE id='fcb50000-0000-0000-0000-000000000002') IS DISTINCT FROM 'fcb40000-0000-0000-0000-000000000005'::uuid THEN RAISE EXCEPTION 'FAIL canonical backlink'; END IF;
 IF EXISTS(SELECT 1 FROM public.member_directory WHERE person_id='fcb50000-0000-0000-0000-000000000002') THEN RAISE EXCEPTION 'FAIL canonical link created legacy row'; END IF;
 IF has_function_privilege('anon','public.link_person_account(uuid,uuid)','EXECUTE') THEN RAISE EXCEPTION 'FAIL anonymous account link exposed'; END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
