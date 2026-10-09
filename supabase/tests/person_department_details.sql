-- Synthetic, rollback-only verification for the person_department_details
-- candidate. Run after the candidate has been applied to an isolated clone.

\set ON_ERROR_STOP on

BEGIN;

GRANT USAGE ON SCHEMA public, auth TO anon, authenticated;

DO $shape$
DECLARE
  v_pk_name text;
  v_fk_people boolean;
  v_fk_departments boolean;
  v_metadata record;
BEGIN
  IF to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION 'FAIL: person_department_details table is missing';
  END IF;

  SELECT conname
  INTO v_pk_name
  FROM pg_constraint
  WHERE conrelid = 'public.person_department_details'::regclass
    AND contype = 'p';
  IF v_pk_name IS DISTINCT FROM 'person_department_details_pkey' THEN
    RAISE EXCEPTION 'FAIL: unexpected person_department_details primary key';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.person_department_details'::regclass
      AND conname = 'person_department_details_person_id_fkey'
      AND confrelid = 'public.people'::regclass
  ) INTO v_fk_people;
  SELECT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.person_department_details'::regclass
      AND conname = 'person_department_details_department_id_fkey'
      AND confrelid = 'public.departments'::regclass
  ) INTO v_fk_departments;
  IF NOT v_fk_people OR NOT v_fk_departments THEN
    RAISE EXCEPTION 'FAIL: canonical detail foreign keys are incomplete';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'person_department_details'
      AND column_name IN (
        'church_id',
        'starts_at',
        'ends_at',
        'role',
        'status',
        'display_name',
        'full_name',
        'phone',
        'normalized_phone',
        'profile_id',
        'group_id',
        'group_name'
      )
  ) THEN
    RAISE EXCEPTION 'FAIL: person_department_details copied an organization or identity projection';
  END IF;

  IF (
    SELECT count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'person_department_details'
  ) <> 7
  OR EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'person_department_details'
      AND column_name NOT IN (
        'person_id',
        'department_id',
        'family_name',
        'spouse_name',
        'children_info',
        'notes',
        'created_at'
      )
  ) THEN
    RAISE EXCEPTION 'FAIL: person_department_details has an unexpected column set';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'birth_date'
      AND data_type = 'date'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'wedding_anniversary'
      AND data_type = 'date'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'avatar_url'
      AND data_type = 'text'
  ) THEN
    RAISE EXCEPTION 'FAIL: people basic columns are incomplete';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'person_department_details'
      AND policyname = 'person_department_details_read'
      AND cmd = 'SELECT'
  ) THEN
    RAISE EXCEPTION 'FAIL: detail read policy is missing';
  END IF;

  IF has_table_privilege('anon', 'public.person_department_details', 'SELECT')
     OR has_table_privilege('anon', 'public.person_department_details', 'INSERT')
     OR has_table_privilege('authenticated', 'public.person_department_details', 'INSERT')
     OR has_table_privilege('authenticated', 'public.person_department_details', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.person_department_details', 'DELETE') THEN
    RAISE EXCEPTION 'FAIL: client detail table privilege is too broad';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM private.person_department_details_migration_meta
    WHERE migration_key = 'groo.person_department_details.v1'
      AND missing_person_count = 0
      AND invalid_department_count = 0
      AND person_birth_conflict_count = 0
      AND person_wedding_conflict_count = 0
      AND person_avatar_conflict_count = 0
      AND department_detail_conflict_count = 0
  ) THEN
    RAISE EXCEPTION 'FAIL: migration aggregate metadata did not record a clean preflight';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM private.member_directory_person_details_backup
  ) THEN
    RAISE EXCEPTION 'FAIL: private source backup is empty';
  END IF;

  SELECT *
  INTO v_metadata
  FROM private.person_department_details_migration_meta
  WHERE migration_key = 'groo.person_department_details.v1';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FAIL: migration aggregate metadata is missing';
  END IF;
  IF v_metadata.source_row_count <> v_metadata.source_key_count + v_metadata.duplicate_extra_row_count THEN
    RAISE EXCEPTION 'FAIL: migration aggregate counts do not reconcile';
  END IF;
  IF (SELECT count(*) FROM public.person_department_details) <> v_metadata.source_key_count
     OR (SELECT count(*) FROM private.member_directory_person_details_backup) <> v_metadata.source_row_count THEN
    RAISE EXCEPTION 'FAIL: canonical detail or private backup count does not match metadata';
  END IF;

  RAISE NOTICE 'PASS: canonical detail shape, aggregate metadata, private backup, and client write grants';
END
$shape$;

-- Fixtures are synthetic and are never committed. Use a service claim while
-- seeding because authenticated clients intentionally have no write grants.
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

INSERT INTO public.churches (id, name) VALUES
  ('fda10000-0000-0000-0000-000000000001', 'Synthetic detail church A'),
  ('fda10000-0000-0000-0000-000000000002', 'Synthetic detail church B');

INSERT INTO public.departments (id, church_id, name) VALUES
  ('fda20000-0000-0000-0000-000000000001', 'fda10000-0000-0000-0000-000000000001', 'Synthetic detail department A'),
  ('fda20000-0000-0000-0000-000000000002', 'fda10000-0000-0000-0000-000000000001', 'Synthetic detail department B'),
  ('fda20000-0000-0000-0000-000000000003', 'fda10000-0000-0000-0000-000000000002', 'Synthetic detail department C');

INSERT INTO public.people (id, church_id, display_name) VALUES
  ('fda30000-0000-0000-0000-000000000001', 'fda10000-0000-0000-0000-000000000001', 'Synthetic detail self'),
  ('fda30000-0000-0000-0000-000000000002', 'fda10000-0000-0000-0000-000000000001', 'Synthetic detail same department'),
  ('fda30000-0000-0000-0000-000000000003', 'fda10000-0000-0000-0000-000000000001', 'Synthetic detail other department'),
  ('fda30000-0000-0000-0000-000000000004', 'fda10000-0000-0000-0000-000000000002', 'Synthetic detail other church'),
  ('fda30000-0000-0000-0000-000000000005', 'fda10000-0000-0000-0000-000000000001', 'Synthetic detail department leader'),
  ('fda30000-0000-0000-0000-000000000006', 'fda10000-0000-0000-0000-000000000002', 'Synthetic detail other church admin');

INSERT INTO public.person_department_details (
  person_id, department_id, family_name, spouse_name, children_info, notes
) VALUES
  ('fda30000-0000-0000-0000-000000000001', 'fda20000-0000-0000-0000-000000000001', 'Self family', NULL, NULL, 'Self private detail'),
  ('fda30000-0000-0000-0000-000000000002', 'fda20000-0000-0000-0000-000000000001', 'Leader-visible family', NULL, NULL, 'Department A detail'),
  ('fda30000-0000-0000-0000-000000000003', 'fda20000-0000-0000-0000-000000000002', 'Other department family', NULL, NULL, 'Department B detail'),
  ('fda30000-0000-0000-0000-000000000004', 'fda20000-0000-0000-0000-000000000003', 'Other church family', NULL, NULL, 'Church B detail');

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('fda40000-0000-0000-0000-000000000001', 'detail-self@example.invalid', '{"full_name":"Synthetic detail self"}'),
  ('fda40000-0000-0000-0000-000000000002', 'detail-leader@example.invalid', '{"full_name":"Synthetic detail leader"}'),
  ('fda40000-0000-0000-0000-000000000003', 'detail-member@example.invalid', '{"full_name":"Synthetic detail member"}'),
  ('fda40000-0000-0000-0000-000000000004', 'detail-admin@example.invalid', '{"full_name":"Synthetic detail admin"}'),
  ('fda40000-0000-0000-0000-000000000005', 'detail-master@example.invalid', '{"full_name":"Synthetic detail master"}'),
  ('fda40000-0000-0000-0000-000000000006', 'detail-other-church-admin@example.invalid', '{"full_name":"Synthetic detail other church admin"}');

UPDATE public.profiles
SET
  church_id = 'fda10000-0000-0000-0000-000000000001',
  department_id = 'fda20000-0000-0000-0000-000000000001',
  person_id = 'fda30000-0000-0000-0000-000000000001',
  is_onboarding_complete = true
WHERE id = 'fda40000-0000-0000-0000-000000000001';

UPDATE public.profiles
SET
  church_id = 'fda10000-0000-0000-0000-000000000001',
  department_id = 'fda20000-0000-0000-0000-000000000001',
  person_id = 'fda30000-0000-0000-0000-000000000005',
  is_onboarding_complete = true
WHERE id = 'fda40000-0000-0000-0000-000000000002';

UPDATE public.profiles
SET
  church_id = 'fda10000-0000-0000-0000-000000000001',
  department_id = 'fda20000-0000-0000-0000-000000000001',
  person_id = 'fda30000-0000-0000-0000-000000000002',
  is_onboarding_complete = true
WHERE id = 'fda40000-0000-0000-0000-000000000003';

UPDATE public.profiles
SET
  church_id = 'fda10000-0000-0000-0000-000000000001',
  department_id = 'fda20000-0000-0000-0000-000000000001',
  role = 'admin',
  admin_status = 'approved',
  is_onboarding_complete = true
WHERE id = 'fda40000-0000-0000-0000-000000000004';

UPDATE public.profiles
SET
  church_id = 'fda10000-0000-0000-0000-000000000002',
  department_id = 'fda20000-0000-0000-0000-000000000003',
  is_master = true,
  is_onboarding_complete = true
WHERE id = 'fda40000-0000-0000-0000-000000000005';

UPDATE public.profiles
SET
  church_id = 'fda10000-0000-0000-0000-000000000002',
  department_id = 'fda20000-0000-0000-0000-000000000003',
  person_id = 'fda30000-0000-0000-0000-000000000006',
  role = 'admin',
  admin_status = 'approved',
  is_onboarding_complete = true
WHERE id = 'fda40000-0000-0000-0000-000000000006';

INSERT INTO public.memberships (
  person_id, church_id, department_id, role, status, starts_at
) VALUES
  ('fda30000-0000-0000-0000-000000000005', 'fda10000-0000-0000-0000-000000000001', 'fda20000-0000-0000-0000-000000000001', 'leader', 'active', now() - interval '1 minute'),
  ('fda30000-0000-0000-0000-000000000002', 'fda10000-0000-0000-0000-000000000001', 'fda20000-0000-0000-0000-000000000001', 'member', 'active', now() - interval '1 minute'),
  ('fda30000-0000-0000-0000-000000000003', 'fda10000-0000-0000-0000-000000000001', 'fda20000-0000-0000-0000-000000000002', 'member', 'active', now() - interval '1 minute'),
  ('fda30000-0000-0000-0000-000000000004', 'fda10000-0000-0000-0000-000000000002', 'fda20000-0000-0000-0000-000000000003', 'member', 'active', now() - interval '1 minute');

-- The account acting as the ordinary member is the owner of one detail row.
SET LOCAL ROLE authenticated;

SELECT set_config('request.jwt.claims', '{"sub":"fda40000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $self$
BEGIN
  IF (SELECT count(*) FROM public.person_department_details) <> 1
     OR NOT EXISTS (
       SELECT 1
       FROM public.person_department_details
       WHERE person_id = 'fda30000-0000-0000-0000-000000000001'
     ) THEN
    RAISE EXCEPTION 'FAIL: person can read only own department detail';
  END IF;
  RAISE NOTICE 'PASS: person can read own detail';
END
$self$;

SELECT set_config('request.jwt.claims', '{"sub":"fda40000-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $leader$
BEGIN
  IF (SELECT count(*) FROM public.person_department_details) <> 2
     OR EXISTS (
       SELECT 1
       FROM public.person_department_details
       WHERE department_id <> 'fda20000-0000-0000-0000-000000000001'
     ) THEN
    RAISE EXCEPTION 'FAIL: current department leader scope is incorrect';
  END IF;
  RAISE NOTICE 'PASS: current department leader reads department details only';
END
$leader$;

SELECT set_config('request.jwt.claims', '{"sub":"fda40000-0000-0000-0000-000000000003","role":"authenticated"}', true);
DO $member$
BEGIN
  IF (SELECT count(*) FROM public.person_department_details) <> 1
     OR EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id <> 'fda30000-0000-0000-0000-000000000002'
  ) THEN
    RAISE EXCEPTION 'FAIL: ordinary member read another person detail';
  END IF;
  BEGIN
    INSERT INTO public.person_department_details (
      person_id,
      department_id,
      notes
    ) VALUES (
      'fda30000-0000-0000-0000-000000000002',
      'fda20000-0000-0000-0000-000000000001',
      'forbidden direct write'
    );
    RAISE EXCEPTION 'FAIL: ordinary member wrote canonical detail directly';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: ordinary member direct detail write blocked';
  END;
  RAISE NOTICE 'PASS: ordinary member cannot read peer details';
END
$member$;

SELECT set_config('request.jwt.claims', '{"sub":"fda40000-0000-0000-0000-000000000004","role":"authenticated"}', true);
DO $admin$
BEGIN
  IF (SELECT count(*) FROM public.person_department_details) <> 3
     OR EXISTS (
       SELECT 1
       FROM public.person_department_details
       WHERE department_id = 'fda20000-0000-0000-0000-000000000003'
     ) THEN
    RAISE EXCEPTION 'FAIL: approved admin church scope is incorrect';
  END IF;
  RAISE NOTICE 'PASS: approved admin reads same-church department details only';
END
$admin$;

SELECT set_config('request.jwt.claims', '{"sub":"fda40000-0000-0000-0000-000000000006","role":"authenticated"}', true);
DO $other_church_admin$
BEGIN
  IF (SELECT count(*) FROM public.person_department_details) <> 1
     OR EXISTS (
       SELECT 1
       FROM public.person_department_details
       WHERE department_id <> 'fda20000-0000-0000-0000-000000000003'
     ) THEN
    RAISE EXCEPTION 'FAIL: approved admin can read another church detail';
  END IF;
  RAISE NOTICE 'PASS: approved admin is limited to the department church';
END
$other_church_admin$;

SELECT set_config('request.jwt.claims', '{"sub":"fda40000-0000-0000-0000-000000000005","role":"authenticated"}', true);
DO $master$
BEGIN
  IF (SELECT count(*) FROM public.person_department_details WHERE department_id IN ('fda20000-0000-0000-0000-000000000001','fda20000-0000-0000-0000-000000000002','fda20000-0000-0000-0000-000000000003')) <> 4 THEN
    RAISE EXCEPTION 'FAIL: master cannot read all detail rows';
  END IF;
  RAISE NOTICE 'PASS: master reads all detail rows';
END
$master$;

RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
