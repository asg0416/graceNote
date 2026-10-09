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

INSERT INTO public.groups(id, church_id, department_id, name, is_active, active_from)
VALUES
  ('fcb30000-0000-0000-0000-000000000001', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'Synthetic final source group', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)),
  ('fcb30000-0000-0000-0000-000000000002', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'Synthetic final target group', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)),
  ('fcb30000-0000-0000-0000-000000000003', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000002', 'Synthetic final A2 group', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)),
  ('fcb30000-0000-0000-0000-000000000004', 'fcb10000-0000-0000-0000-000000000002', 'fcb20000-0000-0000-0000-000000000003', 'Synthetic final B1 group', true, public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date));

INSERT INTO public.member_directory(id, church_id, department_id, person_id, full_name, phone, group_name, role_in_group, profile_id)
VALUES
  ('fcb60000-0000-0000-0000-000000000001', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'fcb50000-0000-0000-0000-000000000001', 'Synthetic move person', '010-2000-0001', 'Synthetic final source group', 'member', NULL),
  ('fcb60000-0000-0000-0000-000000000002', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'fcb50000-0000-0000-0000-000000000002', 'Synthetic link person', '010-2000-0002', 'Synthetic final source group', 'member', NULL),
  ('fcb60000-0000-0000-0000-000000000003', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000002', 'fcb50000-0000-0000-0000-000000000004', 'Synthetic A2 person', '010-2000-0004', 'Synthetic final A2 group', 'member', NULL),
  ('fcb60000-0000-0000-0000-000000000004', 'fcb10000-0000-0000-0000-000000000002', 'fcb20000-0000-0000-0000-000000000003', 'fcb50000-0000-0000-0000-000000000005', 'Synthetic B1 person', '010-2000-0005', 'Synthetic final B1 group', 'member', NULL),
  ('fcb60000-0000-0000-0000-000000000005', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'fcb50000-0000-0000-0000-000000000003', 'Synthetic group leader person', '010-2000-0003', 'Synthetic final source group', 'leader', 'fcb40000-0000-0000-0000-000000000003'),
  ('fcb60000-0000-0000-0000-000000000006', 'fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001', 'fcb50000-0000-0000-0000-000000000006', 'Synthetic proof person', '010-2000-0006', 'Synthetic final source group', 'member', NULL);

-- Deliberately stale projection: canonical person proof must reject the old name.
UPDATE public.people SET display_name='Synthetic canonical proof changed'
WHERE id='fcb50000-0000-0000-0000-000000000002';
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000001"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.link_member_account('fcb60000-0000-0000-0000-000000000002','fcb40000-0000-0000-0000-000000000005');
  RAISE EXCEPTION 'FAIL: stale directory identity accepted';
 EXCEPTION WHEN check_violation THEN
  IF SQLERRM <> 'Confirm the same name and verified account phone before linking.' THEN RAISE; END IF;
 END;
END $$;
UPDATE public.people SET display_name=(SELECT full_name FROM public.profiles WHERE id='fcb40000-0000-0000-0000-000000000005')
WHERE id='fcb50000-0000-0000-0000-000000000002';

-- Directory fixtures already create canonical memberships through the write trigger.
SET CONSTRAINTS ALL IMMEDIATE;

-- The scoped administrator can access A1 only; the full administrator keeps
-- the same-church all-department behaviour and cannot cross into church B.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000002"}',
  true
);
DO $scope_boundary$
BEGIN
  IF NOT public.can_manage_department('fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001')
     OR public.can_manage_department('fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000002')
     OR public.can_manage_department('fcb10000-0000-0000-0000-000000000002', 'fcb20000-0000-0000-0000-000000000003')
  THEN
    RAISE EXCEPTION 'FAIL: department-scoped authority crossed its boundary.';
  END IF;
END
$scope_boundary$;

SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000001"}',
  true
);
DO $church_boundary$
BEGIN
  IF NOT public.can_manage_department('fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000002')
     OR public.can_manage_department('fcb10000-0000-0000-0000-000000000002', 'fcb20000-0000-0000-0000-000000000003')
  THEN
    RAISE EXCEPTION 'FAIL: church-scoped authority boundary is incorrect.';
  END IF;
END
$church_boundary$;

-- A1 administrator may move and link within A1, and can deactivate its own
-- department's directory row without changing person/account proof rules.
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000002"}',
  true
);
SELECT public.move_member_directory_to_group(
  'fcb60000-0000-0000-0000-000000000001',
  'fcb30000-0000-0000-0000-000000000001',
  'fcb30000-0000-0000-0000-000000000002',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)
);
DO $move_allowed$
BEGIN
  IF (SELECT group_name FROM public.member_directory WHERE id = 'fcb60000-0000-0000-0000-000000000001') <> 'Synthetic final target group' THEN
    RAISE EXCEPTION 'FAIL: scoped administrator could not move its A1 directory row.';
  END IF;
END
$move_allowed$;

DO $$ BEGIN
 BEGIN
  PERFORM public.upsert_member_person_membership(
   p_member_directory_id=>'fcb60000-0000-0000-0000-000000000002',
   p_church_id=>'fcb10000-0000-0000-0000-000000000001',
   p_department_id=>'fcb20000-0000-0000-0000-000000000001',
   p_full_name=>'Synthetic link person',p_phone=>'01020000002',
   p_group_name=>'Synthetic final source group',
   p_profile_id=>'fcb40000-0000-0000-0000-000000000005',
   p_person_id=>'fcb50000-0000-0000-0000-000000000002');
  RAISE EXCEPTION 'FAIL: department staff linked an account through the person writer';
 EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS: person writer preserves full-church account linking scope';
 END;
END $$;
DO $$ BEGIN
 BEGIN
  PERFORM public.link_member_account('fcb60000-0000-0000-0000-000000000002','fcb40000-0000-0000-0000-000000000005');
  RAISE EXCEPTION 'FAIL: department staff changed account identity';
 EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS: manual account identity linking requires full church scope';
 END;
END $$;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000001"}',true);
SELECT public.link_member_account(
  'fcb60000-0000-0000-0000-000000000002',
  'fcb40000-0000-0000-0000-000000000005'
);
DO $link_allowed$
BEGIN
  IF (SELECT profile_id FROM public.member_directory WHERE id = 'fcb60000-0000-0000-0000-000000000002')
       IS DISTINCT FROM 'fcb40000-0000-0000-0000-000000000005'::uuid
     OR (SELECT is_linked FROM public.member_directory WHERE id = 'fcb60000-0000-0000-0000-000000000002') IS DISTINCT FROM true
     OR (SELECT person_id FROM public.profiles WHERE id = 'fcb40000-0000-0000-0000-000000000005')
       IS DISTINCT FROM 'fcb50000-0000-0000-0000-000000000002'::uuid
  THEN
    RAISE EXCEPTION 'FAIL: scoped administrator could not link the matching account and person.';
  END IF;
END
$link_allowed$;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000002"}',true);


SELECT public.set_member_directory_active_status('fcb60000-0000-0000-0000-000000000001', false);
DO $active_allowed$
BEGIN
  IF (SELECT is_active FROM public.member_directory WHERE id = 'fcb60000-0000-0000-0000-000000000001') IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'FAIL: scoped administrator could not deactivate its A1 directory row.';
  END IF;
END
$active_allowed$;

-- The same account cannot use the newly linked identity to bypass a name or
-- verified-phone mismatch, even while it has A1 administrator scope.
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000001"}',true);
DO $proof_rejection$
BEGIN
  BEGIN
    PERFORM public.link_member_account(
      'fcb60000-0000-0000-0000-000000000006',
      'fcb40000-0000-0000-0000-000000000005'
    );
    RAISE EXCEPTION 'FAIL: mismatched account proof was accepted.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'Confirm the same name and verified account phone before linking.' THEN RAISE; END IF;
  END;
  RAISE NOTICE 'PASS: account-person name and verified-phone proof remains enforced.';
END
$proof_rejection$;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000002"}',true);


-- A1 authority must be denied for A2 and B1 in all three wrappers.  Guards
-- run before group/name or person validation, so these calls isolate scope.
DO $cross_scope_rejection$
BEGIN
  BEGIN
    PERFORM public.move_member_directory_to_group(
      'fcb60000-0000-0000-0000-000000000003',
      NULL,
      'fcb30000-0000-0000-0000-000000000003',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date)
    );
    RAISE EXCEPTION 'FAIL: move crossed the department scope.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'not allowed to move member directory group.' THEN RAISE; END IF;
  END;

  BEGIN
    PERFORM public.set_member_directory_active_status('fcb60000-0000-0000-0000-000000000003', false);
    RAISE EXCEPTION 'FAIL: activation crossed the department scope.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'Member management permission required.' THEN RAISE; END IF;
  END;

  BEGIN
    PERFORM public.link_member_account(
      'fcb60000-0000-0000-0000-000000000003',
      'fcb40000-0000-0000-0000-000000000005'
    );
    RAISE EXCEPTION 'FAIL: account linking crossed the department scope.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'Approved church administrator required.' THEN RAISE; END IF;
  END;

  RAISE NOTICE 'PASS: A1 administrator cannot mutate A2 through move, activation, or account linking.';
END
$cross_scope_rejection$;

SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000001"}',
  true
);
DO $cross_church_rejection$
BEGIN
  BEGIN
    PERFORM public.set_member_directory_active_status('fcb60000-0000-0000-0000-000000000004', false);
    RAISE EXCEPTION 'FAIL: full church administrator crossed the church boundary.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'Member management permission required.' THEN RAISE; END IF;
  END;
  RAISE NOTICE 'PASS: full church administrator cannot mutate church B.';
END
$cross_church_rejection$;

-- A group leader without an administrator scope retains the existing
-- check_group_leader_permission fallback for the leader's own group.
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"fcb40000-0000-0000-0000-000000000003"}',
  true
);
DO $leader_fallback$
BEGIN
  IF public.can_manage_department('fcb10000-0000-0000-0000-000000000001', 'fcb20000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'FAIL: group leader unexpectedly received administrator scope.';
  END IF;
  IF NOT public.check_group_leader_permission(
    'fcb10000-0000-0000-0000-000000000001',
    'fcb20000-0000-0000-0000-000000000001',
    'Synthetic final source group'
  ) THEN
    RAISE EXCEPTION 'FAIL: group leader fallback permission disappeared.';
  END IF;
  PERFORM public.set_member_directory_active_status('fcb60000-0000-0000-0000-000000000005', false);
  IF (SELECT is_active FROM public.member_directory WHERE id = 'fcb60000-0000-0000-0000-000000000005') IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'FAIL: group leader could not manage its own group directory.';
  END IF;
  RAISE NOTICE 'PASS: existing group-leader directory management path remains allowed.';
END
$leader_fallback$;

RESET ROLE;
ROLLBACK;
