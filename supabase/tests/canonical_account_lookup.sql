-- Synthetic rollback-only regression for
-- supabase/candidates/canonical_account_lookup.sql.
-- Run on an isolated local clone after the candidate and roll back at the end.
-- No member_directory rows are created: all matching evidence is canonical.
\set ON_ERROR_STOP on

BEGIN;
SET CONSTRAINTS ALL DEFERRED;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

DO $shape$
DECLARE
  v_body text;
  v_regprocedure regprocedure;
  v_row record;
BEGIN
  FOREACH v_regprocedure IN ARRAY ARRAY[
    'public.get_my_matched_church_id()'::regprocedure,
    'private.can_claim_verified_person(uuid,uuid,text,text)'::regprocedure,
    'public.check_admin_existing_login(text,uuid,text)'::regprocedure,
    'private.canonical_current_person_church(uuid)'::regprocedure
  ] LOOP
    v_body := lower(pg_get_functiondef(v_regprocedure));
    IF position('member_directory' IN v_body) > 0 THEN
      RAISE EXCEPTION 'FAIL: canonical account function % still reads member_directory', v_regprocedure;
    END IF;
    SELECT p.prosecdef, p.provolatile
    INTO v_row
    FROM pg_proc AS p
    WHERE p.oid = v_regprocedure;
    IF NOT v_row.prosecdef OR v_row.provolatile <> 's' THEN
      RAISE EXCEPTION 'FAIL: canonical account function % is not stable security definer', v_regprocedure;
    END IF;
  END LOOP;

  SELECT p.prosecdef, p.provolatile
  INTO v_row
  FROM pg_proc AS p
  WHERE p.oid = 'public.submit_admin_request(text,uuid,uuid,text)'::regprocedure;
  IF NOT v_row.prosecdef OR v_row.provolatile <> 'v' THEN
    RAISE EXCEPTION 'FAIL: submit_admin_request must remain a volatile security definer writer';
  END IF;

  IF NOT has_function_privilege('anon', 'public.get_my_matched_church_id()'::regprocedure, 'EXECUTE')
     OR has_function_privilege('anon', 'public.check_admin_existing_login(text,uuid,text)'::regprocedure, 'EXECUTE')
     OR has_function_privilege('anon', 'public.submit_admin_request(text,uuid,uuid,text)'::regprocedure, 'EXECUTE')
     OR has_function_privilege('authenticated', 'private.can_claim_verified_person(uuid,uuid,text,text)'::regprocedure, 'EXECUTE')
     OR has_function_privilege('authenticated', 'private.canonical_current_person_church(uuid)'::regprocedure, 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: canonical account function execution grants are too broad or missing';
  END IF;

  RAISE NOTICE 'PASS: account readers are stable security definers; submit_admin_request is a volatile security-definer writer with least privilege';
END
$shape$;

INSERT INTO public.churches (id, name) VALUES
  ('e2a10000-0000-0000-0000-000000000001', 'Synthetic account lookup church A'),
  ('e2a10000-0000-0000-0000-000000000002', 'Synthetic account lookup church B');

INSERT INTO public.departments (id, church_id, name, is_active, ended_at) VALUES
  ('e2a20000-0000-0000-0000-000000000001', 'e2a10000-0000-0000-0000-000000000001', 'Synthetic account department A', true, NULL),
  ('e2a20000-0000-0000-0000-000000000002', 'e2a10000-0000-0000-0000-000000000002', 'Synthetic account department B', true, NULL);

-- Graduate has only an ended A membership.  Future has an active B membership
-- beginning next month.  Conflict has cache A plus an active B membership,
-- which must fail closed.  Duplicate rows make phone/name matching ambiguous.
INSERT INTO public.people (id, church_id, display_name, normalized_phone) VALUES
  ('e2a30000-0000-0000-0000-000000000001', 'e2a10000-0000-0000-0000-000000000001', 'Synthetic graduate', '01020000001'),
  ('e2a30000-0000-0000-0000-000000000002', 'e2a10000-0000-0000-0000-000000000002', 'Synthetic future member', '01020000002'),
  ('e2a30000-0000-0000-0000-000000000003', 'e2a10000-0000-0000-0000-000000000001', 'Synthetic conflicting church', '01020000003'),
  ('e2a30000-0000-0000-0000-000000000004', 'e2a10000-0000-0000-0000-000000000001', 'Synthetic duplicate', '01020000004'),
  ('e2a30000-0000-0000-0000-000000000005', 'e2a10000-0000-0000-0000-000000000001', 'Synthetic duplicate', '01020000004'),
  ('e2a30000-0000-0000-0000-000000000006', 'e2a10000-0000-0000-0000-000000000002', 'Synthetic ended history', '01020000005'),
  ('e2a30000-0000-0000-0000-000000000007', 'e2a10000-0000-0000-0000-000000000001', 'Synthetic different canonical name', '01020000006'),
  ('e2a30000-0000-0000-0000-000000000008', 'e2a10000-0000-0000-0000-000000000002', 'Synthetic personal placeholder', NULL),
  ('e2a30000-0000-0000-0000-000000000009', 'e2a10000-0000-0000-0000-000000000002', 'Synthetic fresh canonical candidate', '01020000007');

INSERT INTO public.memberships (
  id, person_id, church_id, department_id, role, status, starts_at, ends_at
) VALUES
  (
    'e2a50000-0000-0000-0000-000000000001',
    'e2a30000-0000-0000-0000-000000000001',
    'e2a10000-0000-0000-0000-000000000001',
    'e2a20000-0000-0000-0000-000000000001',
    'member', 'ended', now() - interval '365 days', now() - interval '30 days'
  ),
  (
    'e2a50000-0000-0000-0000-000000000002',
    'e2a30000-0000-0000-0000-000000000002',
    'e2a10000-0000-0000-0000-000000000002',
    'e2a20000-0000-0000-0000-000000000002',
    'member', 'active', now() + interval '30 days', NULL
  ),
  (
    'e2a50000-0000-0000-0000-000000000003',
    'e2a30000-0000-0000-0000-000000000003',
    'e2a10000-0000-0000-0000-000000000002',
    'e2a20000-0000-0000-0000-000000000002',
    'member', 'active', now() + interval '30 days', NULL
  ),
  (
    'e2a50000-0000-0000-0000-000000000004',
    'e2a30000-0000-0000-0000-000000000006',
    'e2a10000-0000-0000-0000-000000000001',
    'e2a20000-0000-0000-0000-000000000001',
    'member', 'ended', now() - interval '365 days', now() - interval '30 days'
  );

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('e2a40000-0000-0000-0000-000000000001', 'synthetic-graduate@example.invalid', '{"full_name":"Synthetic graduate"}'),
  ('e2a40000-0000-0000-0000-000000000002', 'synthetic-future@example.invalid', '{"full_name":"Synthetic future member"}'),
  ('e2a40000-0000-0000-0000-000000000003', 'synthetic-unverified@example.invalid', '{"full_name":"Synthetic unverified"}'),
  ('e2a40000-0000-0000-0000-000000000004', 'synthetic-duplicate@example.invalid', '{"full_name":"Synthetic duplicate"}'),
  ('e2a40000-0000-0000-0000-000000000005', 'synthetic-ended@example.invalid', '{"full_name":"Synthetic ended history"}'),
  ('e2a40000-0000-0000-0000-000000000006', 'synthetic-conflict@example.invalid', '{"full_name":"Synthetic different canonical name"}'),
  ('e2a40000-0000-0000-0000-000000000007', 'synthetic-second-account@example.invalid', '{"full_name":"Synthetic future member"}'),
  ('e2a40000-0000-0000-0000-000000000008', 'synthetic-conflicting-church@example.invalid', '{"full_name":"Synthetic conflicting church"}'),
  ('e2a40000-0000-0000-0000-000000000009', 'synthetic-personal-placeholder@example.invalid', '{"full_name":"Synthetic future member"}');

-- Keep onboarding profiles unlinked.  A null church avoids creating a
-- provisional current affiliation before the lookup under test.
UPDATE public.profiles
SET church_id = NULL,
    department_id = NULL,
    person_id = NULL,
    is_onboarding_complete = false
WHERE id IN (
  'e2a40000-0000-0000-0000-000000000001',
  'e2a40000-0000-0000-0000-000000000002',
  'e2a40000-0000-0000-0000-000000000003',
  'e2a40000-0000-0000-0000-000000000004',
  'e2a40000-0000-0000-0000-000000000005',
  'e2a40000-0000-0000-0000-000000000006',
  'e2a40000-0000-0000-0000-000000000007',
  'e2a40000-0000-0000-0000-000000000008',
  'e2a40000-0000-0000-0000-000000000009'
);

UPDATE public.profiles SET full_name = 'Synthetic graduate', phone = '01020000001'
WHERE id = 'e2a40000-0000-0000-0000-000000000001';
UPDATE public.profiles SET full_name = 'Synthetic future member', phone = '01020000002'
WHERE id = 'e2a40000-0000-0000-0000-000000000002';
UPDATE public.profiles SET full_name = 'Synthetic unverified', phone = '01029999999'
WHERE id = 'e2a40000-0000-0000-0000-000000000003';
UPDATE public.profiles SET full_name = 'Synthetic duplicate', phone = '01020000004'
WHERE id = 'e2a40000-0000-0000-0000-000000000004';
UPDATE public.profiles SET full_name = 'Synthetic ended history', phone = '01020000005'
WHERE id = 'e2a40000-0000-0000-0000-000000000005';
UPDATE public.profiles SET full_name = 'Synthetic different canonical name', phone = '01020000006'
WHERE id = 'e2a40000-0000-0000-0000-000000000006';
UPDATE public.profiles SET full_name = 'Synthetic future member', phone = NULL
WHERE id = 'e2a40000-0000-0000-0000-000000000007';
UPDATE public.profiles SET full_name = 'Synthetic conflicting church', phone = '01020000003'
WHERE id = 'e2a40000-0000-0000-0000-000000000008';
UPDATE public.profiles SET full_name = 'Synthetic future member', phone = NULL,
    church_id = 'e2a10000-0000-0000-0000-000000000002',
    person_id = 'e2a30000-0000-0000-0000-000000000008'
WHERE id = 'e2a40000-0000-0000-0000-000000000009';

-- The fixture supplies both owner IDs through the trusted maintenance path;
-- the personal-devotion trigger otherwise requires an authenticated caller.
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
INSERT INTO public.personal_devotions (
  id, owner_profile_id, person_id, kind, title, body, entry_date
) VALUES (
  'e2a60000-0000-0000-0000-000000000001',
  'e2a40000-0000-0000-0000-000000000009',
  'e2a30000-0000-0000-0000-000000000008',
  'prayer', 'Synthetic private prayer', 'Synthetic private body', current_date
);

INSERT INTO private.verified_phone_claims (user_id, phone, verified_at, expires_at) VALUES
  ('e2a40000-0000-0000-0000-000000000001', '01020000001', now(), now() + interval '10 minutes'),
  ('e2a40000-0000-0000-0000-000000000002', '01020000002', now(), now() + interval '10 minutes'),
  ('e2a40000-0000-0000-0000-000000000004', '01020000004', now(), now() + interval '10 minutes'),
  ('e2a40000-0000-0000-0000-000000000005', '01020000005', now(), now() + interval '10 minutes'),
  ('e2a40000-0000-0000-0000-000000000006', '01020000006', now(), now() + interval '10 minutes'),
  ('e2a40000-0000-0000-0000-000000000007', '01020000002', now(), now() + interval '10 minutes'),
  ('e2a40000-0000-0000-0000-000000000008', '01020000003', now(), now() + interval '10 minutes'),
  ('e2a40000-0000-0000-0000-000000000009', '01020000007', now(), now() + interval '10 minutes');

-- The explicitly linked path is allowed without a live membership.  It is
-- deliberately attached to the ended-history person, whose canonical cache is
-- B, to prove that the old A membership is not treated as current.
UPDATE public.profiles
SET person_id = 'e2a30000-0000-0000-0000-000000000006'
WHERE id = 'e2a40000-0000-0000-0000-000000000005';

SET LOCAL ROLE authenticated;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $graduate_lookup$
BEGIN
  IF public.get_my_matched_church_id() IS DISTINCT FROM 'e2a10000-0000-0000-0000-000000000001'::uuid THEN
    RAISE EXCEPTION 'FAIL: graduated person without active membership cannot resolve cached church';
  END IF;
  RAISE NOTICE 'PASS: graduated no-active first signup resolves its current church cache';
END
$graduate_lookup$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $future_lookup$
BEGIN
  IF public.get_my_matched_church_id() IS DISTINCT FROM 'e2a10000-0000-0000-0000-000000000002'::uuid THEN
    RAISE EXCEPTION 'FAIL: future active membership cannot resolve before starts_at';
  END IF;
  RAISE NOTICE 'PASS: future scheduled active membership is eligible before its start date';
END
$future_lookup$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000005","role":"authenticated"}', true);
DO $explicit_lookup$
BEGIN
  IF public.get_my_matched_church_id() IS DISTINCT FROM 'e2a10000-0000-0000-0000-000000000002'::uuid THEN
    RAISE EXCEPTION 'FAIL: explicit person link used ended historical church instead of cache church';
  END IF;
  RAISE NOTICE 'PASS: explicit linked person keeps current cache while old membership remains historical';
END
$explicit_lookup$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000008","role":"authenticated"}', true);
DO $conflict_lookup$
BEGIN
  IF public.get_my_matched_church_id() IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: conflicting current church cache/membership was accepted';
  END IF;
  RAISE NOTICE 'PASS: cache and active membership church conflict fails closed';
END
$conflict_lookup$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000004","role":"authenticated"}', true);
DO $duplicate_lookup$
BEGIN
  IF public.get_my_matched_church_id() IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: duplicate canonical name/phone selected a person automatically';
  END IF;
  RAISE NOTICE 'PASS: duplicate canonical identity is not selected automatically';
END
$duplicate_lookup$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000003","role":"authenticated"}', true);
DO $unverified_lookup$
BEGIN
  IF public.get_my_matched_church_id() IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: unverified profile received a matched church';
  END IF;
  BEGIN
    PERFORM public.check_admin_existing_login(
      'Synthetic graduate',
      'e2a10000-0000-0000-0000-000000000001',
      '01020000001'
    );
    RAISE EXCEPTION 'FAIL: unverified admin lookup was exposed';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: unverified account lookup remains blocked';
  END;
END
$unverified_lookup$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000006","role":"authenticated"}', true);
DO $conflict_lookup_read$
DECLARE
  v_result record;
BEGIN
  SELECT *
  INTO v_result
  FROM public.check_admin_existing_login(
    'Synthetic requested name',
    'e2a10000-0000-0000-0000-000000000001',
    '01020000006'
  );
  IF NOT v_result.p_exists OR v_result.p_message IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical different-name phone conflict was not reported';
  END IF;
  RAISE NOTICE 'PASS: canonical phone/name conflict is reported without a legacy directory row';
END
$conflict_lookup_read$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000004","role":"authenticated"}', true);
DO $duplicate_lookup_read$
DECLARE
  v_result record;
BEGIN
  SELECT *
  INTO v_result
  FROM public.check_admin_existing_login(
    'Synthetic duplicate',
    'e2a10000-0000-0000-0000-000000000001',
    '01020000004'
  );
  IF NOT v_result.p_exists OR v_result.p_message NOT LIKE '%여러 개%' THEN
    RAISE EXCEPTION 'FAIL: duplicate canonical candidate was not reported as ambiguous';
  END IF;
  RAISE NOTICE 'PASS: account lookup reports duplicate canonical candidates';
END
$duplicate_lookup_read$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000005","role":"authenticated"}', true);
DO $ended_history_read$
DECLARE
  v_result record;
BEGIN
  SELECT *
  INTO v_result
  FROM public.check_admin_existing_login(
    'Synthetic ended history',
    'e2a10000-0000-0000-0000-000000000001',
    '01020000005'
  );
  IF v_result.p_exists THEN
    RAISE EXCEPTION 'FAIL: ended history was treated as a current church account match';
  END IF;
  RAISE NOTICE 'PASS: ended history does not create an old-church account match';
END
$ended_history_read$;

-- Verify that submit independently enforces verified phone ownership and the
-- selected department/church pair, then accepts both graduated and future
-- canonical matches.
SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000003","role":"authenticated"}', true);
DO $unverified_submit$
DECLARE
  v_person_id uuid;
BEGIN
  SELECT person_id INTO v_person_id
  FROM public.profiles
  WHERE id = auth.uid();
  BEGIN
    PERFORM public.submit_admin_request(
      'Synthetic graduate',
      'e2a10000-0000-0000-0000-000000000001',
      'e2a20000-0000-0000-0000-000000000001',
      '01020000001'
    );
    RAISE EXCEPTION 'FAIL: unverified admin request was accepted';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  IF (SELECT person_id FROM public.profiles WHERE id = auth.uid()) IS DISTINCT FROM v_person_id THEN
    RAISE EXCEPTION 'FAIL: rejected unverified request mutated profile identity';
  END IF;
  RAISE NOTICE 'PASS: submit_admin_request independently requires verified phone ownership';
END
$unverified_submit$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $graduate_submit$
BEGIN
  PERFORM public.submit_admin_request(
    'Synthetic graduate',
    'e2a10000-0000-0000-0000-000000000001',
    'e2a20000-0000-0000-0000-000000000001',
    '01020000001'
  );
  RAISE NOTICE 'PASS: graduated no-active person can submit an admin request';
END
$graduate_submit$;

SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $future_submit$
BEGIN
  PERFORM public.submit_admin_request(
    'Synthetic future member',
    'e2a10000-0000-0000-0000-000000000002',
    'e2a20000-0000-0000-0000-000000000002',
    '01020000002'
  );
  RAISE NOTICE 'PASS: future scheduled person can submit before membership starts';
END
$future_submit$;

-- Verify both submitted rows from a trusted fixture context; authenticated RLS
-- intentionally exposes only the current caller's profile row.
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
DO $submit_state$
DECLARE
  v_person_id uuid;
  v_primary_profile_id uuid;
  v_admin_status text;
BEGIN
  SELECT person_id, admin_status
  INTO v_person_id, v_admin_status
  FROM public.profiles
  WHERE id = 'e2a40000-0000-0000-0000-000000000001';
  IF v_person_id IS DISTINCT FROM 'e2a30000-0000-0000-0000-000000000001'::uuid
     OR v_admin_status IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 'FAIL: graduate request did not preserve canonical person/admin state';
  END IF;

  SELECT primary_profile_id
  INTO v_primary_profile_id
  FROM public.people
  WHERE id = 'e2a30000-0000-0000-0000-000000000001';
  IF v_primary_profile_id IS DISTINCT FROM 'e2a40000-0000-0000-0000-000000000001'::uuid THEN
    RAISE EXCEPTION 'FAIL: graduate request did not set canonical primary profile';
  END IF;

  SELECT person_id
  INTO v_person_id
  FROM public.profiles
  WHERE id = 'e2a40000-0000-0000-0000-000000000002';
  IF v_person_id IS DISTINCT FROM 'e2a30000-0000-0000-0000-000000000002'::uuid THEN
    RAISE EXCEPTION 'FAIL: future request did not link canonical person';
  END IF;
  RAISE NOTICE 'PASS: submit preserves canonical person links and pending admin state';
END
$submit_state$;

SET LOCAL ROLE authenticated;

-- The same person cannot be attached to a second account, even if the older
-- profile has no auth.identity row.
SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000007","role":"authenticated"}', true);
DO $duplicate_account_submit$
BEGIN
  BEGIN
    PERFORM public.submit_admin_request(
      'Synthetic future member',
      'e2a10000-0000-0000-0000-000000000002',
      'e2a20000-0000-0000-0000-000000000002',
      '01020000002'
    );
    RAISE EXCEPTION 'FAIL: second profile link to one canonical person was accepted';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    RAISE NOTICE 'PASS: second account link to one canonical person is blocked';
  END;
END
$duplicate_account_submit$;

-- A personal-space placeholder with history must remain attached to its
-- original person until a dedicated, data-preserving transfer is performed.
SELECT set_config('request.jwt.claims', '{"sub":"e2a40000-0000-0000-0000-000000000009","role":"authenticated"}', true);
DO $placeholder_history$
DECLARE
  v_before uuid;
BEGIN
  SELECT person_id INTO v_before
  FROM public.profiles
  WHERE id = auth.uid();
  BEGIN
    PERFORM public.submit_admin_request(
      'Synthetic fresh canonical candidate',
      'e2a10000-0000-0000-0000-000000000002',
      'e2a20000-0000-0000-0000-000000000002',
      '01020000007'
    );
    RAISE EXCEPTION 'FAIL: submit replaced a person with private history';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    NULL;
  END;
  IF (SELECT person_id FROM public.profiles WHERE id = auth.uid()) IS DISTINCT FROM v_before
     OR NOT EXISTS (
       SELECT 1
       FROM public.personal_devotions
       WHERE owner_profile_id = auth.uid()
         AND person_id = v_before
     ) THEN
    RAISE EXCEPTION 'FAIL: placeholder person/private history changed after rejected relink';
  END IF;
  RAISE NOTICE 'PASS: placeholder person with private history fails closed before canonical relink';
END
$placeholder_history$;

DO $department_scope$
BEGIN
  BEGIN
    PERFORM public.submit_admin_request(
      'Synthetic future member',
      'e2a10000-0000-0000-0000-000000000002',
      'e2a20000-0000-0000-0000-000000000001',
      '01020000002'
    );
    RAISE EXCEPTION 'FAIL: department from another church was accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = 'P0001' AND SQLERRM LIKE '%선택한 부서가 교회에 속하지 않습니다.%' THEN
      RAISE NOTICE 'PASS: admin request enforces department/church scope';
    ELSE
      RAISE;
    END IF;
  END;
END
$department_scope$;

RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
