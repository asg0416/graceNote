-- Run only against an isolated local clone. Every fixture is synthetic and
-- the enclosing transaction is rolled back. The test deliberately does not
-- create a legacy directory row for the writer's target person.

\set ON_ERROR_STOP on

BEGIN;

DO $preflight$
DECLARE
  v_signature text :=
    'public.upsert_canonical_person_membership(uuid,uuid,uuid,uuid,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean,timestamptz,timestamptz,boolean,boolean,boolean)';
  v_definition text;
BEGIN
  IF to_regprocedure(v_signature) IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical person membership writer is missing.';
  END IF;
  SELECT pg_get_functiondef(v_signature::regprocedure) INTO v_definition;
  IF position('member_directory' IN lower(v_definition)) > 0
     OR position('member_profiles' IN lower(v_definition)) > 0
     OR position('group_members' IN lower(v_definition)) > 0 THEN
    RAISE EXCEPTION 'FAIL: canonical writer still references a legacy projection.';
  END IF;
  IF position('sync_membership_to_current_season' IN v_definition) = 0
     OR position('person_department_details' IN v_definition) = 0
     OR position('phase2_upsert_person' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'FAIL: canonical person/detail/season steps are incomplete.';
  END IF;
  IF position('p_update_person_basics' IN v_definition) = 0
     OR position('p_update_department_details' IN v_definition) = 0
     OR position('p_unassign_group' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'FAIL: nullable edit and explicit group-clear contracts are missing.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_proc
    WHERE oid = v_signature::regprocedure::oid
      AND prosecdef
  ) THEN
    RAISE EXCEPTION 'FAIL: authenticated canonical writer lost its guarded definer boundary.';
  END IF;
  IF has_function_privilege('anon', v_signature, 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: anonymous callers can execute canonical writer.';
  END IF;
  IF NOT has_function_privilege('authenticated', v_signature, 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: authenticated caller cannot execute canonical writer.';
  END IF;
END
$preflight$;

GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

INSERT INTO public.churches (id, name)
VALUES
  ('fa100000-0000-4000-8000-000000000001', 'Synthetic canonical writer church');

INSERT INTO public.departments (id, church_id, name)
VALUES
  ('fa200000-0000-4000-8000-000000000001', 'fa100000-0000-4000-8000-000000000001', 'Synthetic writer department A'),
  ('fa200000-0000-4000-8000-000000000002', 'fa100000-0000-4000-8000-000000000001', 'Synthetic writer department B');

INSERT INTO public.groups (id, church_id, department_id, name, is_active)
VALUES
  ('fa300000-0000-4000-8000-000000000001', 'fa100000-0000-4000-8000-000000000001', 'fa200000-0000-4000-8000-000000000001', 'Synthetic writer group A', true),
  ('fa300000-0000-4000-8000-000000000002', 'fa100000-0000-4000-8000-000000000001', 'fa200000-0000-4000-8000-000000000001', 'Synthetic writer group B', true),
  ('fa300000-0000-4000-8000-000000000003', 'fa100000-0000-4000-8000-000000000001', 'fa200000-0000-4000-8000-000000000002', 'Synthetic writer group C', true);

INSERT INTO public.people (
  id, church_id, display_name, normalized_phone, birth_date,
  wedding_anniversary, avatar_url
)
VALUES
  (
    'fa400000-0000-4000-8000-000000000001',
    'fa100000-0000-4000-8000-000000000001',
    'Synthetic writer person',
    '01090900001',
    DATE '1980-01-02',
    DATE '2010-03-04',
    'https://example.invalid/writer-before.png'
  ),
  (
    'fa400000-0000-4000-8000-000000000002',
    'fa100000-0000-4000-8000-000000000001',
    'Synthetic writer account placeholder',
    '01090900003',
    NULL,
    NULL,
    NULL
  );

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES
  ('fa500000-0000-4000-8000-000000000001', 'canonical-writer-church-admin@example.invalid', '{"full_name":"Synthetic writer church admin"}'),
  ('fa500000-0000-4000-8000-000000000002', 'canonical-writer-department-admin@example.invalid', '{"full_name":"Synthetic writer department admin"}'),
  ('fa500000-0000-4000-8000-000000000003', 'canonical-writer-target-account@example.invalid', '{"full_name":"Synthetic writer target account"}');

SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

UPDATE public.profiles
SET church_id = 'fa100000-0000-4000-8000-000000000001',
    department_id = NULL,
    role = 'admin',
    admin_status = 'approved',
    is_onboarding_complete = true
WHERE id = 'fa500000-0000-4000-8000-000000000001';

UPDATE public.profiles
SET church_id = 'fa100000-0000-4000-8000-000000000001',
    department_id = 'fa200000-0000-4000-8000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    full_name = 'Synthetic writer person edited',
    -- Keep this account's profile phone unique. The historical self-claim
    -- guard is exercised before name/phone proof, so it need not impersonate
    -- the target's verified phone.
    phone = '010-9090-0004',
    is_onboarding_complete = true
WHERE id = 'fa500000-0000-4000-8000-000000000002';

UPDATE public.profiles
SET church_id = 'fa100000-0000-4000-8000-000000000001',
    department_id = 'fa200000-0000-4000-8000-000000000001',
    person_id = 'fa400000-0000-4000-8000-000000000002',
    role = 'member',
    admin_status = 'none',
    full_name = 'Synthetic writer person edited',
    phone = '010-9090-0002',
    is_onboarding_complete = true
WHERE id = 'fa500000-0000-4000-8000-000000000003';

-- The account starts on an empty canonical placeholder. Release only its
-- reverse cache so the full-scope link can claim the target person without
-- creating two primary-profile rows. The writer updates the profile/person
-- backlink only in that explicit, full-scope account-link path.
UPDATE public.people
SET primary_profile_id = NULL
WHERE id = 'fa400000-0000-4000-8000-000000000002';

INSERT INTO public.account_admin_scopes (account_id, church_id, department_id, scope_role)
VALUES
  ('fa500000-0000-4000-8000-000000000001', 'fa100000-0000-4000-8000-000000000001', NULL, 'church_admin'),
  ('fa500000-0000-4000-8000-000000000002', 'fa100000-0000-4000-8000-000000000001', 'fa200000-0000-4000-8000-000000000001', 'department_pastor');

-- An existing membership/detail in another department is the isolation
-- sentinel. The target writer must never copy or update this row.
INSERT INTO public.memberships (
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES (
  'fa600000-0000-4000-8000-000000000001',
  'fa400000-0000-4000-8000-000000000001',
  'fa100000-0000-4000-8000-000000000001',
  'fa200000-0000-4000-8000-000000000002',
  'fa300000-0000-4000-8000-000000000003',
  'member',
  'ended',
  TIMESTAMPTZ '2025-01-05 00:00:00+09',
  TIMESTAMPTZ '2026-02-01 00:00:00+09'
);

INSERT INTO public.person_department_details (
  person_id, department_id, family_name, spouse_name, children_info, notes
)
VALUES (
  'fa400000-0000-4000-8000-000000000001',
  'fa200000-0000-4000-8000-000000000002',
  'Department B family',
  'Department B spouse',
  'Department B children',
  'Department B private note'
);

SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"fa500000-0000-4000-8000-000000000002"}', true);
SET LOCAL ROLE authenticated;

DO $create$
DECLARE
  v_saved record;
  v_directory_count bigint;
BEGIN
  IF to_regclass('public.member_directory') IS NOT NULL THEN
    SELECT count(*) INTO v_directory_count FROM public.member_directory
    WHERE church_id = 'fa100000-0000-4000-8000-000000000001';
  END IF;

  SELECT * INTO v_saved
  FROM public.upsert_canonical_person_membership(
    p_church_id => 'fa100000-0000-4000-8000-000000000001',
    p_department_id => 'fa200000-0000-4000-8000-000000000001',
    p_group_id => 'fa300000-0000-4000-8000-000000000001',
    p_full_name => 'Synthetic writer person created',
    p_phone => '010-9090-0001',
    p_role => 'member',
    p_family_name => 'Department A family',
    p_spouse_name => 'Department A spouse',
    p_children_info => 'Department A children',
    p_birth_date => DATE '1981-02-03',
    p_wedding_anniversary => DATE '2011-04-05',
    p_notes => 'Department A private note',
    p_avatar_url => 'https://example.invalid/writer-created.png',
    p_person_id => 'fa400000-0000-4000-8000-000000000001',
    p_is_active => true,
    p_starts_at => TIMESTAMPTZ '2026-01-04 00:00:00+09',
    p_update_person_basics => true
  );

  IF v_saved.membership_id IS NULL
     OR v_saved.person_id IS DISTINCT FROM 'fa400000-0000-4000-8000-000000000001'::uuid
     OR v_saved.group_id IS DISTINCT FROM 'fa300000-0000-4000-8000-000000000001'::uuid
     OR v_saved.department_id IS DISTINCT FROM 'fa200000-0000-4000-8000-000000000001'::uuid
     OR v_saved.display_name <> 'Synthetic writer person created'
     OR v_saved.family_name <> 'Department A family' THEN
    RAISE EXCEPTION 'FAIL: canonical creation returned incomplete data.';
  END IF;
  IF (SELECT count(*) FROM public.memberships
      WHERE id = v_saved.membership_id
        AND legacy_member_directory_id IS NULL) <> 1 THEN
    RAISE EXCEPTION 'FAIL: canonical creation populated a legacy membership pointer.';
  END IF;
  IF to_regclass('public.member_directory') IS NOT NULL THEN
  IF (SELECT count(*) FROM public.member_directory
      WHERE church_id = 'fa100000-0000-4000-8000-000000000001') <> v_directory_count THEN
    RAISE EXCEPTION 'FAIL: canonical creation wrote a member_directory projection.';
  END IF;
  END IF;
  IF (SELECT birth_date FROM public.people
      WHERE id = 'fa400000-0000-4000-8000-000000000001') <> DATE '1981-02-03'
     OR (SELECT wedding_anniversary FROM public.people
         WHERE id = 'fa400000-0000-4000-8000-000000000001') <> DATE '2011-04-05' THEN
    RAISE EXCEPTION 'FAIL: person-wide basics were not stored canonically.';
  END IF;
  RAISE NOTICE 'PASS: canonical creation writes one person, membership, and target department detail.';
END
$create$;

DO $second_group$
DECLARE
  v_saved record;
BEGIN
  -- The same person receives a second active membership in a different group
  -- in the same department. This must not reuse the first group row.
  SELECT * INTO v_saved
  FROM public.upsert_canonical_person_membership(
    p_church_id => 'fa100000-0000-4000-8000-000000000001',
    p_department_id => 'fa200000-0000-4000-8000-000000000001',
    p_group_id => 'fa300000-0000-4000-8000-000000000002',
    p_full_name => 'Synthetic writer person second group',
    p_phone => '01090900001',
    p_role => 'member',
    p_family_name => 'Department A family second save',
    p_spouse_name => 'Department A spouse second save',
    p_children_info => 'Department A children second save',
    p_notes => 'Department A second note',
    p_person_id => 'fa400000-0000-4000-8000-000000000001',
    p_is_active => true
  );

  IF v_saved.membership_id IS NULL
     OR v_saved.group_id IS DISTINCT FROM 'fa300000-0000-4000-8000-000000000002'::uuid THEN
    RAISE EXCEPTION 'FAIL: second canonical group membership was not created.';
  END IF;
  IF (SELECT count(*) FROM public.memberships
      WHERE person_id = 'fa400000-0000-4000-8000-000000000001'
        AND department_id = 'fa200000-0000-4000-8000-000000000001'
        AND status = 'active'
        AND group_id IN (
          'fa300000-0000-4000-8000-000000000001'::uuid,
          'fa300000-0000-4000-8000-000000000002'::uuid
        )) <> 2 THEN
    RAISE EXCEPTION 'FAIL: same-person multiple-group membership support is missing.';
  END IF;
END
$second_group$;

DO $period_edit$
DECLARE
  v_first record;
  v_updated record;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_birth_date date;
  v_wedding_anniversary date;
  v_avatar_url text;
  v_family_name text;
  v_notes text;
BEGIN
  SELECT m.id, m.starts_at, m.ends_at
  INTO v_first
  FROM public.memberships AS m
  WHERE m.person_id = 'fa400000-0000-4000-8000-000000000001'
    AND m.group_id = 'fa300000-0000-4000-8000-000000000001'
  LIMIT 1;
  v_starts_at := v_first.starts_at;
  v_ends_at := v_first.ends_at;
  SELECT p.birth_date, p.wedding_anniversary, p.avatar_url
  INTO v_birth_date, v_wedding_anniversary, v_avatar_url
  FROM public.people AS p
  WHERE p.id = 'fa400000-0000-4000-8000-000000000001';
  SELECT detail.family_name, detail.notes
  INTO v_family_name, v_notes
  FROM public.person_department_details AS detail
  WHERE detail.person_id = 'fa400000-0000-4000-8000-000000000001'
    AND detail.department_id = 'fa200000-0000-4000-8000-000000000001';

  -- Identity/detail edit omits period parameters. The original period must
  -- remain byte-for-byte the same while the selected department row changes.
  SELECT * INTO v_updated
  FROM public.upsert_canonical_person_membership(
    p_membership_id => v_first.id,
    p_church_id => 'fa100000-0000-4000-8000-000000000001',
    p_department_id => 'fa200000-0000-4000-8000-000000000001',
    p_group_id => 'fa300000-0000-4000-8000-000000000001',
    p_full_name => 'Synthetic writer person edited',
    p_phone => '01090900002',
    p_role => 'member',
    p_family_name => 'Department A edited family',
    p_spouse_name => 'Department A edited spouse',
    p_children_info => 'Department A edited children',
    p_birth_date => DATE '1982-03-04',
    p_wedding_anniversary => DATE '2012-05-06',
    p_notes => 'Department A edited note',
    p_avatar_url => 'https://example.invalid/writer-edited.png',
    p_person_id => 'fa400000-0000-4000-8000-000000000001',
    p_is_active => true
  );

  IF v_updated.membership_id IS DISTINCT FROM v_first.id
     OR v_updated.starts_at IS DISTINCT FROM v_starts_at
     OR v_updated.ends_at IS DISTINCT FROM v_ends_at THEN
    RAISE EXCEPTION 'FAIL: identity/detail edit changed the membership period.';
  END IF;
  IF v_updated.birth_date IS DISTINCT FROM v_birth_date
     OR v_updated.wedding_anniversary IS DISTINCT FROM v_wedding_anniversary
     OR v_updated.avatar_url IS DISTINCT FROM v_avatar_url
     OR v_updated.family_name IS DISTINCT FROM v_family_name
     OR v_updated.notes IS DISTINCT FROM v_notes THEN
    RAISE EXCEPTION 'FAIL: omitted nullable person/detail fields were not preserved.';
  END IF;
  IF (SELECT count(*) FROM public.memberships
      WHERE person_id = 'fa400000-0000-4000-8000-000000000001'
        AND department_id = 'fa200000-0000-4000-8000-000000000001'
        AND group_id = 'fa300000-0000-4000-8000-000000000001'
        AND starts_at = v_starts_at
      AND ends_at IS NOT DISTINCT FROM v_ends_at) <> 1 THEN
    RAISE EXCEPTION 'FAIL: canonical period was not preserved in storage.';
  END IF;

  -- A role-only edit omits every nullable field. It must not clear the
  -- person-wide or department-local values supplied by the earlier write.
  SELECT * INTO v_updated
  FROM public.upsert_canonical_person_membership(
    p_membership_id => v_first.id,
    p_role => 'assistant',
    p_person_id => 'fa400000-0000-4000-8000-000000000001'
  );
  IF v_updated.role IS DISTINCT FROM 'assistant'
     OR v_updated.birth_date IS DISTINCT FROM v_birth_date
     OR v_updated.wedding_anniversary IS DISTINCT FROM v_wedding_anniversary
     OR v_updated.avatar_url IS DISTINCT FROM v_avatar_url
     OR v_updated.family_name IS DISTINCT FROM v_family_name
     OR v_updated.notes IS DISTINCT FROM v_notes THEN
    RAISE EXCEPTION 'FAIL: role-only edit cleared omitted canonical values.';
  END IF;
  RAISE NOTICE 'PASS: edits preserve nullable values and membership periods when flags are omitted.';
END
$period_edit$;

DO $affiliation_guard$
DECLARE
  v_first_id uuid;
  v_original_group_id uuid;
  v_original_starts_at timestamptz;
  v_original_ends_at timestamptz;
  v_message text;
BEGIN
  SELECT m.id, m.group_id, m.starts_at, m.ends_at
  INTO v_first_id, v_original_group_id, v_original_starts_at, v_original_ends_at
  FROM public.memberships AS m
  WHERE m.person_id = 'fa400000-0000-4000-8000-000000000001'
    AND m.group_id = 'fa300000-0000-4000-8000-000000000001'
  LIMIT 1;

  -- An existing membership cannot be moved through the generic writer.
  BEGIN
    PERFORM public.upsert_canonical_person_membership(
      p_membership_id => v_first_id,
      p_group_id => 'fa300000-0000-4000-8000-000000000002',
      p_person_id => 'fa400000-0000-4000-8000-000000000001',
      p_role => 'member'
    );
    RAISE EXCEPTION 'FAIL: existing membership group was changed by generic upsert.';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF position('dedicated workflow' IN v_message) = 0 THEN
      RAISE EXCEPTION 'FAIL: unexpected group-change rejection: %', v_message;
    END IF;
  END;

  -- An explicit unassign is also a move for an already-assigned row.
  BEGIN
    PERFORM public.upsert_canonical_person_membership(
      p_membership_id => v_first_id,
      p_unassign_group => true,
      p_person_id => 'fa400000-0000-4000-8000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: existing group was cleared by generic upsert.';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF position('dedicated move workflow' IN v_message) = 0 THEN
      RAISE EXCEPTION 'FAIL: unexpected group-clear rejection: %', v_message;
    END IF;
  END;

  -- Period edits are independently protected even when the group is kept.
  BEGIN
    PERFORM public.upsert_canonical_person_membership(
      p_membership_id => v_first_id,
      p_starts_at => v_original_starts_at + INTERVAL '1 day',
      p_person_id => 'fa400000-0000-4000-8000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: existing membership start was changed by generic upsert.';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF position('dedicated workflow' IN v_message) = 0 THEN
      RAISE EXCEPTION 'FAIL: unexpected period-change rejection: %', v_message;
    END IF;
  END;

  IF (SELECT m.group_id FROM public.memberships AS m WHERE m.id = v_first_id)
       IS DISTINCT FROM v_original_group_id
     OR (SELECT m.starts_at FROM public.memberships AS m WHERE m.id = v_first_id)
       IS DISTINCT FROM v_original_starts_at
     OR (SELECT m.ends_at FROM public.memberships AS m WHERE m.id = v_first_id)
       IS DISTINCT FROM v_original_ends_at THEN
    RAISE EXCEPTION 'FAIL: rejected affiliation/period update changed the original row.';
  END IF;
  RAISE NOTICE 'PASS: generic upsert rejects existing affiliation, unassign, and period changes.';
END
$affiliation_guard$;

DO $period_guard$
DECLARE
  v_message text;
BEGIN
  -- An active row may not be created with a past end. Lifecycle/restore RPCs
  -- own that transition so a partial identity save cannot revive old history.
  BEGIN
    PERFORM public.upsert_canonical_person_membership(
      p_church_id => 'fa100000-0000-4000-8000-000000000001',
      p_department_id => 'fa200000-0000-4000-8000-000000000001',
      p_group_id => 'fa300000-0000-4000-8000-000000000001',
      p_full_name => 'Synthetic writer person edited',
      p_phone => '01090900002',
      p_person_id => 'fa400000-0000-4000-8000-000000000001',
      p_is_active => true,
      p_ends_at => clock_timestamp() - INTERVAL '1 minute'
    );
    RAISE EXCEPTION 'FAIL: active membership accepted an expired end.';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF position('restore workflow' IN v_message) = 0 THEN
      RAISE EXCEPTION 'FAIL: unexpected expired-period rejection: %', v_message;
    END IF;
  END;
  RAISE NOTICE 'PASS: active membership cannot receive an expired end date.';
END
$period_guard$;

DO $explicit_nulls$
DECLARE
  v_updated record;
BEGIN
  -- Explicit update flags make NULL a deliberate deletion rather than an
  -- accidental consequence of a partial edit payload.
  SELECT * INTO v_updated
  FROM public.upsert_canonical_person_membership(
    p_membership_id => (
      SELECT m.id
      FROM public.memberships AS m
      WHERE m.person_id = 'fa400000-0000-4000-8000-000000000001'
        AND m.group_id = 'fa300000-0000-4000-8000-000000000001'
      LIMIT 1
    ),
    p_role => 'assistant',
    p_person_id => 'fa400000-0000-4000-8000-000000000001',
    p_update_person_basics => true,
    p_update_department_details => true
  );
  IF v_updated.birth_date IS NOT NULL
     OR v_updated.wedding_anniversary IS NOT NULL
     OR v_updated.avatar_url IS NOT NULL
     OR v_updated.family_name IS NOT NULL
     OR v_updated.spouse_name IS NOT NULL
     OR v_updated.children_info IS NOT NULL
     OR v_updated.notes IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: explicit nullable update did not clear canonical values.';
  END IF;
  RAISE NOTICE 'PASS: explicit update flags permit intentional NULL clearing.';
END
$explicit_nulls$;

DO $account_boundary$
DECLARE
  v_first_id uuid;
  v_message text;
BEGIN
  SELECT m.id INTO v_first_id
  FROM public.memberships AS m
  WHERE m.person_id = 'fa400000-0000-4000-8000-000000000001'
    AND m.group_id = 'fa300000-0000-4000-8000-000000000001'
  LIMIT 1;

  -- Department scope cannot attach a different account to the person.
  BEGIN
    PERFORM public.upsert_canonical_person_membership(
      p_membership_id => v_first_id,
      p_church_id => 'fa100000-0000-4000-8000-000000000001',
      p_department_id => 'fa200000-0000-4000-8000-000000000001',
      p_group_id => 'fa300000-0000-4000-8000-000000000001',
      p_full_name => 'Synthetic writer person edited',
      p_phone => '01090900002',
      p_family_name => 'Department A edited family',
      p_spouse_name => 'Department A edited spouse',
      p_children_info => 'Department A edited children',
      p_birth_date => DATE '1982-03-04',
      p_wedding_anniversary => DATE '2012-05-06',
      p_notes => 'Department A edited note',
      p_avatar_url => 'https://example.invalid/writer-edited.png',
      p_person_id => 'fa400000-0000-4000-8000-000000000001',
      p_profile_id => 'fa500000-0000-4000-8000-000000000003',
      p_is_active => true
    );
    RAISE EXCEPTION 'FAIL: department administrator linked an account.';
  EXCEPTION WHEN insufficient_privilege THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF position('Full church scope' IN v_message) = 0 THEN
      RAISE EXCEPTION 'FAIL: unexpected account-link rejection: %', v_message;
    END IF;
    RAISE NOTICE 'PASS: department administrator cannot attach another account.';
  END;

  -- Even a local administrator's own profile cannot self-claim a person
  -- whose same-church history includes a department outside its scope.
  BEGIN
    PERFORM public.upsert_canonical_person_membership(
      p_membership_id => v_first_id,
      p_church_id => 'fa100000-0000-4000-8000-000000000001',
      p_department_id => 'fa200000-0000-4000-8000-000000000001',
      p_group_id => 'fa300000-0000-4000-8000-000000000001',
      p_full_name => 'Synthetic writer person edited',
      p_phone => '01090900002',
      p_person_id => 'fa400000-0000-4000-8000-000000000001',
      p_profile_id => 'fa500000-0000-4000-8000-000000000002',
      p_is_active => true
    );
    RAISE EXCEPTION 'FAIL: department administrator self-claimed cross-department history.';
  EXCEPTION WHEN insufficient_privilege THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF position('Verified self-claim' IN v_message) = 0 THEN
      RAISE EXCEPTION 'FAIL: unexpected historical account-link rejection: %', v_message;
    END IF;
    RAISE NOTICE 'PASS: department administrator cannot self-claim unmanaged history.';
  END;

  -- A church-wide administrator may perform the same explicit account link.
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"fa500000-0000-4000-8000-000000000001"}', true);
  PERFORM public.upsert_canonical_person_membership(
    p_membership_id => v_first_id,
    p_church_id => 'fa100000-0000-4000-8000-000000000001',
    p_department_id => 'fa200000-0000-4000-8000-000000000001',
    p_group_id => 'fa300000-0000-4000-8000-000000000001',
    p_full_name => 'Synthetic writer person edited',
    p_phone => '01090900002',
    p_family_name => 'Department A edited family',
    p_spouse_name => 'Department A edited spouse',
    p_children_info => 'Department A edited children',
    p_birth_date => DATE '1982-03-04',
    p_wedding_anniversary => DATE '2012-05-06',
    p_notes => 'Department A edited note',
    p_avatar_url => 'https://example.invalid/writer-edited.png',
    p_person_id => 'fa400000-0000-4000-8000-000000000001',
    p_profile_id => 'fa500000-0000-4000-8000-000000000003',
    p_is_active => true
  );
  IF (SELECT primary_profile_id FROM public.people
      WHERE id = 'fa400000-0000-4000-8000-000000000001')
       IS DISTINCT FROM 'fa500000-0000-4000-8000-000000000003'::uuid
     OR (SELECT person_id FROM public.profiles
         WHERE id = 'fa500000-0000-4000-8000-000000000003')
       IS DISTINCT FROM 'fa400000-0000-4000-8000-000000000001'::uuid THEN
    RAISE EXCEPTION 'FAIL: full-scope account link did not establish both canonical backlinks.';
  END IF;
  RAISE NOTICE 'PASS: church-wide account linking keeps full-scope proof and canonical backlinks.';
END
$account_boundary$;

DO $ended_history_guard$
DECLARE
  v_ended_id uuid := 'fa600000-0000-4000-8000-000000000001';
  v_original_role text;
  v_original_starts_at timestamptz;
  v_original_ends_at timestamptz;
  v_message text;
  v_updated record;
BEGIN
  SELECT m.role, m.starts_at, m.ends_at
  INTO v_original_role, v_original_starts_at, v_original_ends_at
  FROM public.memberships AS m
  WHERE m.id = v_ended_id;

  -- Basic person data may still be corrected on an ended row when no actual
  -- state, role, affiliation, or period transition is requested.
  SELECT * INTO v_updated
  FROM public.upsert_canonical_person_membership(
    p_membership_id => v_ended_id,
    p_person_id => 'fa400000-0000-4000-8000-000000000001',
    p_update_person_basics => true,
    p_avatar_url => 'https://example.invalid/writer-ended-edit.png',
    p_update_department_details => false
  );
  IF v_updated.status IS DISTINCT FROM 'ended'
     OR v_updated.role IS DISTINCT FROM v_original_role
     OR v_updated.starts_at IS DISTINCT FROM v_original_starts_at
     OR v_updated.ends_at IS DISTINCT FROM v_original_ends_at THEN
    RAISE EXCEPTION 'FAIL: ended-row basic edit changed historical membership state.';
  END IF;

  -- A real role transition on the ended row remains lifecycle-protected.
  BEGIN
    PERFORM public.upsert_canonical_person_membership(
      p_membership_id => v_ended_id,
      p_person_id => 'fa400000-0000-4000-8000-000000000001',
      p_role => 'assistant'
    );
    RAISE EXCEPTION 'FAIL: ended membership role changed through generic upsert.';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF position('Ended membership' IN v_message) = 0 THEN
      RAISE EXCEPTION 'FAIL: unexpected ended-role rejection: %', v_message;
    END IF;
  END;

  IF (SELECT m.role FROM public.memberships AS m WHERE m.id = v_ended_id)
       IS DISTINCT FROM v_original_role
     OR (SELECT m.starts_at FROM public.memberships AS m WHERE m.id = v_ended_id)
       IS DISTINCT FROM v_original_starts_at
     OR (SELECT m.ends_at FROM public.memberships AS m WHERE m.id = v_ended_id)
       IS DISTINCT FROM v_original_ends_at THEN
    RAISE EXCEPTION 'FAIL: rejected ended-row role edit changed historical state.';
  END IF;
  RAISE NOTICE 'PASS: ended-row basic edit is allowed while role/state changes remain blocked.';
END
$ended_history_guard$;

-- Inspect cross-department sentinels with the service role. The department
-- administrator above is intentionally unable to read the other department's
-- private detail row directly, so this assertion is kept outside that RLS
-- context.
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

DO $final_assertions$
BEGIN
  IF to_regclass('public.member_directory') IS NOT NULL THEN
  IF (SELECT count(*) FROM public.member_directory
      WHERE church_id = 'fa100000-0000-4000-8000-000000000001') <> 0 THEN
    RAISE EXCEPTION 'FAIL: canonical writer created a legacy directory row.';
  END IF;
  END IF;
  IF (SELECT count(*) FROM public.memberships
      WHERE person_id = 'fa400000-0000-4000-8000-000000000001'
        AND legacy_member_directory_id IS NOT NULL) <> 0 THEN
    RAISE EXCEPTION 'FAIL: canonical writer populated a legacy membership pointer.';
  END IF;
  IF (SELECT family_name FROM public.person_department_details
      WHERE person_id = 'fa400000-0000-4000-8000-000000000001'
        AND department_id = 'fa200000-0000-4000-8000-000000000002')
       <> 'Department B family'
     OR (SELECT notes FROM public.person_department_details
         WHERE person_id = 'fa400000-0000-4000-8000-000000000001'
           AND department_id = 'fa200000-0000-4000-8000-000000000002')
       <> 'Department B private note' THEN
    RAISE EXCEPTION 'FAIL: canonical department detail isolation was broken.';
  END IF;
  RAISE NOTICE 'PASS: canonical-only writer preserves multiple groups, periods, account scope, and department details.';
END
$final_assertions$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
