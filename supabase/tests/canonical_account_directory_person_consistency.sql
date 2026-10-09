-- Run after canonical_account_directory_person_consistency.sql on the
-- isolated local replay database only. Every fixture is synthetic and the
-- enclosing transaction is rolled back.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';

DO $preflight$
DECLARE
  v_definition text;
  v_md_occurrences integer;
  v_trigger_count integer;
  v_all_deferred boolean;
BEGIN
  IF to_regprocedure('public.check_account_directory_person_consistency()') IS NULL
     OR to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical consistency sources or guard is missing.';
  END IF;

  SELECT pg_get_functiondef(
    'public.check_account_directory_person_consistency()'::regprocedure
  ) INTO v_definition;
  v_md_occurrences := (
    length(lower(v_definition))
    - length(replace(lower(v_definition), 'public.member_directory', ''))
  ) / length('public.member_directory');

  IF v_md_occurrences <> 0
     OR v_definition ~* 'public[.]member_profiles|public[.]group_members'
     OR position('public.people' IN lower(v_definition)) = 0
     OR position('public.memberships' IN lower(v_definition)) = 0
     OR position('public.person_department_details' IN lower(v_definition)) = 0
     OR position('legacy_member_directory_id' IN lower(v_definition)) = 0
     OR position('primary_profile_id' IN lower(v_definition)) = 0
     OR position('v_current_person_id' IN lower(v_definition)) = 0
     OR position('OLD.person_id' IN v_definition) = 0
     OR position('RETURN NULL' IN v_definition) = 0
     OR position('Account and directory person links must match.' IN v_definition) = 0
     OR position('Use the explicit account linking workflow.' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'FAIL: guard still has a projection dependency or lost canonical checks.';
  END IF;

  IF NOT has_function_privilege(
       'postgres',
       'public.check_account_directory_person_consistency()',
       'EXECUTE'
     )
     OR NOT has_function_privilege(
       'service_role',
       'public.check_account_directory_person_consistency()',
       'EXECUTE'
     )
     OR has_function_privilege(
       'anon',
       'public.check_account_directory_person_consistency()',
       'EXECUTE'
     )
     OR has_function_privilege(
       'authenticated',
       'public.check_account_directory_person_consistency()',
       'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'FAIL: guard ACL is broader than the captured service-only contract.';
  END IF;

  SELECT count(*), bool_and(t.tgdeferrable AND t.tginitdeferred)
    INTO v_trigger_count, v_all_deferred
  FROM pg_trigger t
  WHERE NOT t.tgisinternal
    AND t.tgname = 'account_directory_person_consistency'
    AND t.tgfoid = 'public.check_account_directory_person_consistency()'::regprocedure
    AND t.tgenabled = 'O';
  IF v_trigger_count <> 2 OR NOT v_all_deferred THEN
    RAISE EXCEPTION 'FAIL: both enabled deferred consistency triggers are required.';
  END IF;
  IF NOT EXISTS (
       SELECT 1 FROM pg_trigger t
       WHERE NOT t.tgisinternal
         AND t.tgrelid = 'public.profiles'::regclass
         AND t.tgname = 'account_directory_person_consistency'
         AND t.tgfoid = 'public.check_account_directory_person_consistency()'::regprocedure
     )
     OR NOT EXISTS (
       SELECT 1 FROM pg_trigger t
       WHERE NOT t.tgisinternal
         AND t.tgrelid = 'public.member_directory'::regclass
         AND t.tgname = 'account_directory_person_consistency'
         AND t.tgfoid = 'public.check_account_directory_person_consistency()'::regprocedure
     ) THEN
    RAISE EXCEPTION 'FAIL: profiles/member_directory trigger call sites changed.';
  END IF;
  RAISE NOTICE 'PASS: guard has canonical-only reads, service-only ACL, and two deferred trigger call sites.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES (
  'cad10000-0000-0000-0000-000000000001',
  'Synthetic consistency church'
);

INSERT INTO public.departments(id, church_id, name)
VALUES (
  'cad20000-0000-0000-0000-000000000001',
  'cad10000-0000-0000-0000-000000000001',
  'Synthetic consistency department'
);

INSERT INTO public.groups(id, church_id, department_id, name, is_active)
VALUES (
  'cad30000-0000-0000-0000-000000000001',
  'cad10000-0000-0000-0000-000000000001',
  'cad20000-0000-0000-0000-000000000001',
  'Synthetic consistency group',
  true
);

-- Let the local auth trigger create both profile rows first. The first
-- profile is deliberately created with a NULL person_id and linked below in
-- the same transaction.
INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  (
    'cad40000-0000-0000-0000-000000000001',
    'canonical-consistency-current@example.invalid',
    '{"full_name":"Synthetic consistency current"}'
  ),
  (
    'cad40000-0000-0000-0000-000000000002',
    'canonical-consistency-history@example.invalid',
    '{"full_name":"Synthetic consistency history"}'
  );

-- The first profile is deliberately created by the auth trigger with a NULL
-- person_id, then linked in the same transaction. Its people reverse link is
-- already canonical, so a queued INSERT image must not fail the final check.
INSERT INTO public.people(
  id, church_id, display_name, normalized_phone, primary_profile_id
)
VALUES
  (
    'cad50000-0000-0000-0000-000000000001',
    'cad10000-0000-0000-0000-000000000001',
    'Synthetic consistency current',
    '01070000001',
    'cad40000-0000-0000-0000-000000000001'
  ),
  (
    'cad50000-0000-0000-0000-000000000002',
    'cad10000-0000-0000-0000-000000000001',
    'Synthetic consistency history',
    '01070000002',
    NULL
  ),
  (
    'cad50000-0000-0000-0000-000000000003',
    'cad10000-0000-0000-0000-000000000001',
    'Synthetic consistency target',
    '01070000003',
    NULL
  );

SET LOCAL ROLE service_role;

UPDATE public.profiles
SET church_id = 'cad10000-0000-0000-0000-000000000001',
    full_name = 'Synthetic consistency current',
    phone = '010-7000-0001',
    person_id = 'cad50000-0000-0000-0000-000000000001',
    is_onboarding_complete = true
WHERE id = 'cad40000-0000-0000-0000-000000000001';

INSERT INTO public.person_department_details(person_id, department_id)
VALUES (
  'cad50000-0000-0000-0000-000000000002',
  'cad20000-0000-0000-0000-000000000001'
);

-- Keep the old person durable while the profile-detachment guard is tested;
-- the lifecycle history is intentionally represented canonically.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, role, status, starts_at, ends_at
)
VALUES (
  'cad70000-0000-0000-0000-000000000001',
  'cad50000-0000-0000-0000-000000000002',
  'cad10000-0000-0000-0000-000000000001',
  'cad20000-0000-0000-0000-000000000001',
  'member',
  'ended',
  TIMESTAMPTZ '2026-01-01 00:00:00+09',
  TIMESTAMPTZ '2026-02-01 00:00:00+09'
),
(
  'cad70000-0000-0000-0000-000000000002',
  'cad50000-0000-0000-0000-000000000003',
  'cad10000-0000-0000-0000-000000000001',
  'cad20000-0000-0000-0000-000000000001',
  'member',
  'ended',
  TIMESTAMPTZ '2026-01-01 00:00:00+09',
  TIMESTAMPTZ '2026-02-01 00:00:00+09'
);

UPDATE public.profiles
SET church_id = 'cad10000-0000-0000-0000-000000000001',
    full_name = 'Synthetic consistency history',
    phone = '010-7000-0002',
    person_id = 'cad50000-0000-0000-0000-000000000002',
    is_onboarding_complete = true
WHERE id = 'cad40000-0000-0000-0000-000000000002';

-- Flush profile INSERT/UPDATE events. In particular, this proves that a
-- canonical primary_profile_id survives the NULL -> person_id sequence.
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

DO $history_fixture$
BEGIN
  IF NOT EXISTS (
       SELECT 1
       FROM public.profiles
       WHERE id = 'cad40000-0000-0000-0000-000000000002'
         AND person_id = 'cad50000-0000-0000-0000-000000000002'
     )
     OR NOT EXISTS (
       SELECT 1
       FROM public.person_department_details
       WHERE person_id = 'cad50000-0000-0000-0000-000000000002'
         AND department_id = 'cad20000-0000-0000-0000-000000000001'
     ) THEN
    RAISE EXCEPTION 'FAIL: canonical profile history fixture was not established.';
  END IF;
END
$history_fixture$;

SAVEPOINT profile_history_guard;
UPDATE public.profiles
SET person_id = 'cad50000-0000-0000-0000-000000000003'
WHERE id = 'cad40000-0000-0000-0000-000000000002';

DO $history_fixture_update$
BEGIN
  IF NOT EXISTS (
       SELECT 1
       FROM public.profiles
       WHERE id = 'cad40000-0000-0000-0000-000000000002'
         AND person_id = 'cad50000-0000-0000-0000-000000000003'
     ) THEN
    RAISE EXCEPTION 'FAIL: profile history fixture update was rewritten before the deferred guard.';
  END IF;
END
$history_fixture_update$;

DO $history_guard$
BEGIN
  BEGIN
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION 'FAIL: profile detached a person with canonical detail history.';
  EXCEPTION WHEN check_violation THEN
    IF SQLERRM <> 'Account and directory person links must match.' THEN
      RAISE;
    END IF;
    RAISE NOTICE 'PASS: canonical department detail history blocks unsafe profile detachment.';
  END;
END
$history_guard$;

-- Roll back the expected violation and its deferred trigger event before the
-- independent directory-pointer assertion.
ROLLBACK TO SAVEPOINT profile_history_guard;
RELEASE SAVEPOINT profile_history_guard;
SET CONSTRAINTS ALL DEFERRED;

-- A directory insert is synchronised to a canonical membership by the
-- existing projection writer. The consistency guard must accept that valid
-- pointer before rejecting a deliberately stale canonical membership.
INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, phone, group_name,
  role_in_group, profile_id, is_linked, is_active, joined_at
)
VALUES (
  'cad60000-0000-0000-0000-000000000001',
  'cad10000-0000-0000-0000-000000000001',
  'cad20000-0000-0000-0000-000000000001',
  'cad50000-0000-0000-0000-000000000001',
  'Synthetic consistency current',
  '01070000001',
  'Synthetic consistency group',
  'member',
  NULL,
  false,
  true,
  now()
);

SET CONSTRAINTS account_directory_person_consistency IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

CREATE TEMP TABLE consistency_membership ON COMMIT DROP AS
SELECT id
FROM public.memberships
WHERE legacy_member_directory_id = 'cad60000-0000-0000-0000-000000000001';

DO $membership_fixture$
BEGIN
  IF (SELECT count(*) FROM consistency_membership) <> 1 THEN
    RAISE EXCEPTION 'FAIL: directory fixture did not create one canonical membership pointer.';
  END IF;
END
$membership_fixture$;

-- Queue a directory trigger while its canonical pointer is valid, then make
-- only the membership stale. No projection write is changed by this test.
UPDATE public.member_directory
SET is_linked = is_linked
WHERE id = 'cad60000-0000-0000-0000-000000000001';
UPDATE public.memberships
SET person_id = 'cad50000-0000-0000-0000-000000000003'
WHERE id IN (SELECT id FROM consistency_membership);

DO $directory_guard$
BEGIN
  BEGIN
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION 'FAIL: stale canonical membership pointer was accepted.';
  EXCEPTION WHEN check_violation THEN
    IF SQLERRM <> 'Use the explicit account linking workflow.' THEN
      RAISE;
    END IF;
    RAISE NOTICE 'PASS: legacy directory pointer cannot name a different canonical person.';
  END;
END
$directory_guard$;

ROLLBACK;
