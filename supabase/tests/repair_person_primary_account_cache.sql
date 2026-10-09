-- Run after repair_person_primary_account_cache.sql on an isolated local clone.
-- The synthetic link regression is rolled back. No source data is printed.
\set ON_ERROR_STOP on

BEGIN;

DO $function$
DECLARE
  v_backup_count bigint;
  v_bad_source_person_rows bigint;
  v_bad_source_prayer_rows bigint;
  v_bad_source_attendance_rows bigint;
  v_bad_source_membership_rows bigint;
  v_bad_target_rows bigint;
  v_profile_prayer_case_count bigint;
  v_bad_profile_prayer_rows bigint;
BEGIN
  SELECT count(*)
  INTO v_backup_count
  FROM private.person_primary_account_repair_backup;
  IF v_backup_count = 0 THEN
    RAISE EXCEPTION 'FAIL: repair backup is empty; candidate did not produce a data-driven repair set.';
  END IF;

  SELECT count(*)
  INTO v_bad_source_person_rows
  FROM private.person_primary_account_repair_backup b
  JOIN public.people source ON source.id = b.person_id
  WHERE source.primary_profile_id IS NOT NULL;

  SELECT count(*)
  INTO v_bad_source_prayer_rows
  FROM private.person_primary_account_repair_backup b
  JOIN public.prayer_entries prayer ON prayer.person_id = b.person_id;

  SELECT count(*)
  INTO v_bad_source_attendance_rows
  FROM private.person_primary_account_repair_backup b
  JOIN public.attendance attendance ON attendance.person_id = b.person_id;

  SELECT count(*)
  INTO v_bad_source_membership_rows
  FROM private.person_primary_account_repair_backup b
  JOIN public.memberships membership ON membership.person_id = b.person_id;

  IF v_bad_source_person_rows <> 0
     OR v_bad_source_prayer_rows <> 0
     OR v_bad_source_attendance_rows <> 0
     OR v_bad_source_membership_rows <> 0 THEN
    RAISE EXCEPTION 'FAIL: repaired source still has direct person references.';
  END IF;

  SELECT count(*)
  INTO v_bad_target_rows
  FROM private.person_primary_account_repair_backup b
  JOIN public.profiles account ON account.id = b.old_profile_id
  JOIN public.people canonical ON canonical.id = b.canonical_person_id
  WHERE account.person_id IS DISTINCT FROM b.canonical_person_id
     OR canonical.primary_profile_id IS DISTINCT FROM account.id;
  IF v_bad_target_rows <> 0 THEN
    RAISE EXCEPTION 'FAIL: canonical target/profile mapping changed.';
  END IF;

  -- Four local cases have prayer rows addressed by the account profile. They
  -- must remain on the canonical person after the reverse cache repair. Keep
  -- this data-driven so a fixture with a different number remains fail-closed.
  SELECT count(DISTINCT b.person_id)
  INTO v_profile_prayer_case_count
  FROM private.person_primary_account_repair_backup b
  JOIN public.prayer_entries prayer
    ON prayer.member_id = b.old_profile_id
   AND prayer.person_id = b.canonical_person_id;
  IF v_profile_prayer_case_count = 0 THEN
    RAISE EXCEPTION 'FAIL: no canonical profile-bound prayer case was preserved.';
  END IF;

  SELECT count(*)
  INTO v_bad_profile_prayer_rows
  FROM private.person_primary_account_repair_backup b
  JOIN public.prayer_entries prayer
    ON prayer.member_id = b.old_profile_id
  WHERE prayer.person_id IS DISTINCT FROM b.canonical_person_id;
  IF v_bad_profile_prayer_rows <> 0 THEN
    RAISE EXCEPTION 'FAIL: profile-bound prayer points outside the canonical person.';
  END IF;

  RAISE NOTICE 'PASS: % data-driven source cache rows have zero source person prayer, attendance, membership, and primary references; % profile-bound prayer cases remain canonical.',
    v_backup_count, v_profile_prayer_case_count;
END
$function$;

-- Build the initial-account exclusion fixture inside this test. The account
-- intentionally has no church context and no phone, so the current profile
-- assignment trigger leaves person_id NULL; the people row still reverse
-- points at that profile and must remain untouched by the repair policy.
INSERT INTO public.churches(id, name)
VALUES ('fa200000-0000-0000-0000-000000000001', 'Synthetic initial church');
INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES (
  'fc200000-0000-0000-0000-000000000001',
  'repair-initial@example.invalid',
  '{"full_name":"Synthetic initial account"}'
);
INSERT INTO public.profiles(id, church_id, full_name, phone, person_id)
VALUES (
  'fc200000-0000-0000-0000-000000000001',
  NULL,
  'Synthetic initial account',
  NULL,
  NULL
)
ON CONFLICT (id) DO UPDATE
SET church_id = EXCLUDED.church_id,
    full_name = EXCLUDED.full_name,
    phone = EXCLUDED.phone,
    person_id = EXCLUDED.person_id;
INSERT INTO public.people(
  id, church_id, display_name, normalized_phone, primary_profile_id
)
VALUES (
  'fd200000-0000-0000-0000-000000000001',
  'fa200000-0000-0000-0000-000000000001',
  'Synthetic initial account',
  NULL,
  'fc200000-0000-0000-0000-000000000001'
);

DO $function$
DECLARE
  v_initial_null_count bigint;
  v_repaired_null_count bigint;
BEGIN
  SELECT count(*)
  INTO v_initial_null_count
  FROM public.people source
  JOIN public.profiles account ON account.id = source.primary_profile_id
  WHERE source.id = 'fd200000-0000-0000-0000-000000000001'
    AND account.id = 'fc200000-0000-0000-0000-000000000001'
    AND account.person_id IS NULL;

  IF v_initial_null_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: synthetic initial profile.person_id NULL exclusion fixture was changed.';
  END IF;

  SELECT count(*)
  INTO v_repaired_null_count
  FROM private.person_primary_account_repair_backup b
  JOIN public.profiles account ON account.id = b.old_profile_id
  WHERE account.id = 'fc200000-0000-0000-0000-000000000001';
  IF v_repaired_null_count <> 0 THEN
    RAISE EXCEPTION 'FAIL: a profile.person_id NULL row was included in the repair.';
  END IF;

  RAISE NOTICE 'PASS: synthetic initial profile.person_id NULL cache case stayed outside the repair set.';
END
$function$;

DO $function$
DECLARE
  v_constraint_count bigint;
  v_deferrable boolean;
  v_deferred boolean;
  v_rls boolean;
BEGIN
  SELECT count(*), bool_or(condeferrable), bool_or(condeferred)
  INTO v_constraint_count, v_deferrable, v_deferred
  FROM pg_constraint
  WHERE conrelid = 'public.people'::regclass
    AND conname = 'people_primary_profile_id_unique'
    AND contype = 'u';
  IF v_constraint_count <> 1 OR NOT coalesce(v_deferrable, false) OR NOT coalesce(v_deferred, false) THEN
    RAISE EXCEPTION 'FAIL: people primary profile uniqueness is not deferrable initially deferred.';
  END IF;

  SELECT relrowsecurity
  INTO v_rls
  FROM pg_class
  WHERE oid = 'private.person_primary_account_repair_backup'::regclass;
  IF NOT coalesce(v_rls, false) THEN
    RAISE EXCEPTION 'FAIL: private repair backup RLS is not enabled.';
  END IF;

  IF has_table_privilege('anon', 'private.person_primary_account_repair_backup', 'SELECT')
     OR has_table_privilege('authenticated', 'private.person_primary_account_repair_backup', 'SELECT')
     OR has_table_privilege('service_role', 'private.person_primary_account_repair_backup', 'SELECT') THEN
    RAISE EXCEPTION 'FAIL: repair backup table is readable by a client/service role.';
  END IF;

  RAISE NOTICE 'PASS: deferred primary profile uniqueness and private backup access boundary are installed.';
END
$function$;

-- This is the exact person candidate set used by prepare_account_erasure. A
-- repaired profile now contributes one canonical person instead of the stale
-- reverse-cache person plus the canonical profile person.
DO $function$
DECLARE
  v_bad_erasure_sets bigint;
BEGIN
  WITH per_backup AS (
    SELECT
      b.person_id,
      (
        SELECT count(*)
        FROM (
          SELECT source.id
          FROM public.people source
          WHERE source.primary_profile_id = b.old_profile_id
          UNION
          SELECT account.person_id
          FROM public.profiles account
          WHERE account.id = b.old_profile_id
            AND account.person_id IS NOT NULL
          UNION
          SELECT directory.person_id
          FROM public.member_directory directory
          WHERE directory.profile_id = b.old_profile_id
            AND directory.person_id IS NOT NULL
        ) erasure_people
      ) AS erasure_person_count
    FROM private.person_primary_account_repair_backup b
  )
  SELECT count(*)
  INTO v_bad_erasure_sets
  FROM per_backup
  WHERE erasure_person_count <> 1;

  IF v_bad_erasure_sets <> 0 THEN
    RAISE EXCEPTION 'FAIL: prepare_account_erasure still sees duplicate person candidates.';
  END IF;

  RAISE NOTICE 'PASS: prepare_account_erasure candidate set resolves to one canonical person for every repaired row.';
END
$function$;

-- Verify that authenticated/anonymous clients cannot read the private backup.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $function$
BEGIN
  BEGIN
    PERFORM count(*) FROM private.person_primary_account_repair_backup;
    RAISE EXCEPTION 'FAIL: authenticated role can read private repair backup.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated role cannot read private repair backup.';
  END;
END
$function$;
RESET ROLE;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
DO $function$
BEGIN
  BEGIN
    PERFORM count(*) FROM private.person_primary_account_repair_backup;
    RAISE EXCEPTION 'FAIL: anon role can read private repair backup.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon role cannot read private repair backup.';
  END;
END
$function$;
RESET ROLE;

-- Normal account-link regression: a new account's empty provisional person is
-- replaced by the explicit directory person, while the unique reverse pointer
-- remains valid after the deferred constraint is checked.
GRANT USAGE ON SCHEMA public, auth TO authenticated, service_role;
INSERT INTO public.churches(id, name)
VALUES ('fa100000-0000-0000-0000-000000000001', 'Synthetic repair church');
INSERT INTO public.departments(id, church_id, name)
VALUES ('fb100000-0000-0000-0000-000000000001', 'fa100000-0000-0000-0000-000000000001', 'Synthetic repair department');
INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('fc100000-0000-0000-0000-000000000001', 'repair-admin@example.invalid', '{"full_name":"Synthetic repair admin"}'),
  ('fc100000-0000-0000-0000-000000000002', 'repair-member@example.invalid', '{"full_name":"Synthetic repair member"}');
UPDATE public.profiles
SET church_id = 'fa100000-0000-0000-0000-000000000001',
    department_id = 'fb100000-0000-0000-0000-000000000001',
    full_name = 'Synthetic repair admin',
    phone = '01077770000',
    role = 'admin',
    admin_status = 'approved',
    is_onboarding_complete = true
WHERE id = 'fc100000-0000-0000-0000-000000000001';
INSERT INTO public.people(id, church_id, display_name, normalized_phone)
VALUES ('fd100000-0000-0000-0000-000000000001', 'fa100000-0000-0000-0000-000000000001', 'Synthetic repair member', '01077770001');
UPDATE public.profiles
SET church_id = 'fa100000-0000-0000-0000-000000000001',
    department_id = 'fb100000-0000-0000-0000-000000000001',
    full_name = 'Synthetic repair member',
    phone = '01077770001',
    is_onboarding_complete = true
WHERE id = 'fc100000-0000-0000-0000-000000000002';
INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, phone, is_active
)
VALUES (
  'fe100000-0000-0000-0000-000000000001',
  'fa100000-0000-0000-0000-000000000001',
  'fb100000-0000-0000-0000-000000000001',
  'fd100000-0000-0000-0000-000000000001',
  'Synthetic repair member',
  '01077770001',
  true
);
CREATE TEMP TABLE repair_link_before ON COMMIT DROP AS
SELECT person_id AS provisional_person_id
FROM public.profiles
WHERE id = 'fc100000-0000-0000-0000-000000000002';

-- Keep a second empty source person pointing at the account. The relink
-- cleanup must clear only this stale reverse cache and retain the person row;
-- the existing empty-person delete path is exercised by the provisional row.
INSERT INTO public.people(
  id, church_id, display_name, normalized_phone, primary_profile_id
)
VALUES (
  'ff100000-0000-0000-0000-000000000001',
  'fa100000-0000-0000-0000-000000000001',
  'Synthetic stale cache',
  '01077770002',
  'fc100000-0000-0000-0000-000000000002'
);

-- A source person with a direct membership reference must keep its pointer;
-- clear it explicitly below so the deferred uniqueness assertion can still
-- complete this synthetic transaction.
INSERT INTO public.people(
  id, church_id, display_name, normalized_phone, primary_profile_id
)
VALUES (
  'ff100000-0000-0000-0000-000000000002',
  'fa100000-0000-0000-0000-000000000001',
  'Synthetic referenced cache',
  '01077770003',
  'fc100000-0000-0000-0000-000000000002'
);
INSERT INTO public.memberships(id, person_id, church_id, status)
VALUES (
  'f7100000-0000-0000-0000-000000000001',
  'ff100000-0000-0000-0000-000000000002',
  'fa100000-0000-0000-0000-000000000001',
  'inactive'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fc100000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $function$
BEGIN
  PERFORM public.link_member_account(
    'fe100000-0000-0000-0000-000000000001',
    'fc100000-0000-0000-0000-000000000002'
  );
END
$function$;
RESET ROLE;

DO $function$
BEGIN
  IF (SELECT person_id FROM public.profiles WHERE id = 'fc100000-0000-0000-0000-000000000002')
       IS DISTINCT FROM 'fd100000-0000-0000-0000-000000000001'::uuid
     OR (SELECT profile_id FROM public.member_directory WHERE id = 'fe100000-0000-0000-0000-000000000001')
       IS DISTINCT FROM 'fc100000-0000-0000-0000-000000000002'::uuid
     OR (SELECT primary_profile_id FROM public.people WHERE id = 'fd100000-0000-0000-0000-000000000001')
       IS DISTINCT FROM 'fc100000-0000-0000-0000-000000000002'::uuid THEN
    RAISE EXCEPTION 'FAIL: normal link_member_account canonical links did not persist.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.people person
    JOIN repair_link_before old ON old.provisional_person_id = person.id
  ) THEN
    RAISE EXCEPTION 'FAIL: normal link_member_account retained its empty provisional person.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.people stale
    WHERE stale.id = 'ff100000-0000-0000-0000-000000000001'
      AND stale.primary_profile_id IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: cleanup did not clear the stale reverse cache while retaining its source person.';
  END IF;

  IF (SELECT primary_profile_id FROM public.people WHERE id = 'ff100000-0000-0000-0000-000000000002')
       IS DISTINCT FROM 'fc100000-0000-0000-0000-000000000002'::uuid THEN
    RAISE EXCEPTION 'FAIL: cleanup cleared a reverse cache with a direct person reference.';
  END IF;

  UPDATE public.people
  SET primary_profile_id = NULL
  WHERE id = 'ff100000-0000-0000-0000-000000000002';

  RAISE NOTICE 'PASS: normal link_member_account retained one canonical person, cleared only the unreferenced stale reverse cache, and deleted only its empty provisional person.';
END
$function$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
