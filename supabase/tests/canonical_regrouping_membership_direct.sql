-- Synthetic regression for canonical_regrouping_membership_direct.sql.
-- Run only against the isolated local replay database; the transaction rolls back.

\set ON_ERROR_STOP on
\ir ../candidates/canonical_regrouping_membership_direct.sql

BEGIN;
SET CONSTRAINTS ALL DEFERRED;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

DO $preflight$
DECLARE
  v_core regprocedure;
  v_save4 regprocedure;
  v_save5 regprocedure;
  v_canonical4 regprocedure;
  v_canonical5 regprocedure;
  v_core_definition text;
  v_save4_definition text;
  v_save5_definition text;
BEGIN
  v_core := to_regprocedure('private.save_regrouping_memberships_direct_core(uuid,uuid,jsonb,jsonb,date)');
  v_save4 := to_regprocedure('public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb)');
  v_save5 := to_regprocedure('public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date)');
  v_canonical4 := to_regprocedure('public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb)');
  v_canonical5 := to_regprocedure('public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb,date)');

  IF v_core IS NULL OR v_save4 IS NULL OR v_save5 IS NULL
     OR v_canonical4 IS NULL OR v_canonical5 IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical regrouping overload is missing';
  END IF;

  v_core_definition := pg_get_functiondef(v_core);
  v_save4_definition := pg_get_functiondef(v_save4);
  v_save5_definition := pg_get_functiondef(v_save5);
  IF v_core_definition ~* 'public\\.member_directory'
     OR v_save4_definition ~* 'public\\.member_directory'
     OR v_save5_definition ~* 'public\\.member_directory'
     OR v_core_definition ~* 'upsert_member_person_membership' THEN
    RAISE EXCEPTION 'FAIL: direct writer still depends on the legacy directory table or upsert';
  END IF;

  IF position('membership_id' IN pg_get_functiondef(v_canonical5)) = 0
     OR position('legacy_member_directory_id' IN pg_get_functiondef(v_canonical5)) = 0 THEN
    RAISE EXCEPTION 'FAIL: explicit canonical result contract is missing';
  END IF;

  RAISE NOTICE 'PASS: canonical regrouping direct preflight';
END
$preflight$;

INSERT INTO public.churches (id, name)
VALUES ('eaf10000-0000-0000-0000-000000000001', 'Synthetic canonical season church');
INSERT INTO public.departments (id, church_id, name)
VALUES
  ('eaf20000-0000-0000-0000-000000000001', 'eaf10000-0000-0000-0000-000000000001', 'Synthetic canonical season department'),
  ('eaf20000-0000-0000-0000-000000000002', 'eaf10000-0000-0000-0000-000000000001', 'Synthetic other department');
INSERT INTO public.groups (id, church_id, department_id, name, active_from)
VALUES
  ('eaf30000-0000-0000-0000-000000000001', 'eaf10000-0000-0000-0000-000000000001', 'eaf20000-0000-0000-0000-000000000001', 'Synthetic old group', DATE '2025-01-05'),
  ('eaf30000-0000-0000-0000-000000000002', 'eaf10000-0000-0000-0000-000000000001', 'eaf20000-0000-0000-0000-000000000001', 'Synthetic destination group', DATE '2026-09-13'),
  ('eaf30000-0000-0000-0000-000000000003', 'eaf10000-0000-0000-0000-000000000001', 'eaf20000-0000-0000-0000-000000000001', 'Synthetic duplicate group', DATE '2026-09-13');
INSERT INTO public.people (id, church_id, display_name, normalized_phone, birth_date)
VALUES
  ('eaf40000-0000-0000-0000-000000000001', 'eaf10000-0000-0000-0000-000000000001', 'Canonical person one', '01011112222', DATE '1980-01-02'),
  ('eaf40000-0000-0000-0000-000000000002', 'eaf10000-0000-0000-0000-000000000001', 'Canonical person two', '01033334444', DATE '1981-03-04');
INSERT INTO public.person_department_details (
  person_id, department_id, family_name, spouse_name, children_info, notes
)
VALUES (
  'eaf40000-0000-0000-0000-000000000001',
  'eaf20000-0000-0000-0000-000000000001',
  'Canonical family', 'Canonical spouse', 'Canonical children', 'Canonical note'
);
INSERT INTO public.memberships (
  id, person_id, church_id, department_id, group_id, role, status, starts_at, ends_at
)
VALUES
  (
    'eaf50000-0000-0000-0000-000000000001',
    'eaf40000-0000-0000-0000-000000000001',
    'eaf10000-0000-0000-0000-000000000001',
    'eaf20000-0000-0000-0000-000000000001',
    'eaf30000-0000-0000-0000-000000000001',
    'member', 'active',
    TIMESTAMPTZ '2025-01-05 00:00:00+09', NULL
  ),
  (
    'eaf50000-0000-0000-0000-000000000002',
    'eaf40000-0000-0000-0000-000000000002',
    'eaf10000-0000-0000-0000-000000000001',
    'eaf20000-0000-0000-0000-000000000001',
    'eaf30000-0000-0000-0000-000000000001',
    'member', 'active',
    TIMESTAMPTZ '2025-01-05 00:00:00+09', NULL
  );

DO $move$
DECLARE
  v_target_id uuid;
  v_source_starts timestamptz;
  v_source_ends timestamptz;
  v_source_status text;
  v_target_starts timestamptz;
  v_detail record;
  v_person record;
  v_legacy_result uuid;
  v_effective_is_future boolean;
BEGIN
  v_effective_is_future := TIMESTAMPTZ '2026-09-13 00:00:00+09' > now();
  SELECT result.membership_id, result.legacy_member_directory_id
  INTO v_target_id, v_legacy_result
  FROM public.save_regrouping_memberships_canonical(
    'eaf10000-0000-0000-0000-000000000001',
    'eaf20000-0000-0000-0000-000000000001',
    jsonb_build_array(jsonb_build_object(
      'id', 'eaf30000-0000-0000-0000-000000000002',
      'name', 'Synthetic destination group',
      'plan_status', 'active',
      'starts_week_date', '2026-09-13'
    )),
    jsonb_build_array(jsonb_build_object(
      'id', 'opaque-ui-row',
      'source_membership_id', 'eaf50000-0000-0000-0000-000000000001',
      'person_id', 'eaf40000-0000-0000-0000-000000000001',
      'group_id', 'eaf30000-0000-0000-0000-000000000002',
      'role_in_group', 'leader',
      'full_name', 'Wrong payload name',
      'phone', '01099998888',
      'family_name', 'Wrong payload family',
      'spouse_name', 'Wrong payload spouse',
      'children_info', 'Wrong payload children',
      'notes', 'Wrong payload note',
      'starts_week_date', '2026-09-13'
    )),
    DATE '2026-09-13'
  ) AS result;

  IF v_target_id IS NULL OR v_legacy_result IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: canonical result or nullable legacy contract is wrong';
  END IF;

  SELECT m.starts_at, m.ends_at, m.status
  INTO v_source_starts, v_source_ends, v_source_status
  FROM public.memberships AS m
  WHERE m.id = 'eaf50000-0000-0000-0000-000000000001';
  SELECT m.starts_at
  INTO v_target_starts
  FROM public.memberships AS m
  WHERE m.id = v_target_id;

  IF v_source_starts <> TIMESTAMPTZ '2025-01-05 00:00:00+09'
     OR v_source_ends <> TIMESTAMPTZ '2026-09-12 23:59:59.999999+09'
     OR v_source_status <> (CASE WHEN v_effective_is_future THEN 'active' ELSE 'ended' END)
     OR v_target_starts <> TIMESTAMPTZ '2026-09-13 00:00:00+09' THEN
    RAISE EXCEPTION 'FAIL: source history or target effective period was changed incorrectly';
  END IF;

  SELECT p.display_name, p.normalized_phone, p.birth_date,
         d.family_name, d.spouse_name, d.children_info, d.notes
  INTO v_person
  FROM public.people AS p
  LEFT JOIN public.person_department_details AS d
    ON d.person_id = p.id
   AND d.department_id = 'eaf20000-0000-0000-0000-000000000001'
  WHERE p.id = 'eaf40000-0000-0000-0000-000000000001';
  IF v_person.display_name <> 'Canonical person one'
     OR v_person.normalized_phone <> '01011112222'
     OR v_person.birth_date <> DATE '1980-01-02'
     OR v_person.family_name <> 'Canonical family'
     OR v_person.spouse_name <> 'Canonical spouse'
     OR v_person.children_info <> 'Canonical children'
     OR v_person.notes <> 'Canonical note' THEN
    RAISE EXCEPTION 'FAIL: canonical people or PDD values were overwritten';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.groups AS g
    WHERE g.id = 'eaf30000-0000-0000-0000-000000000001'
      AND g.is_active IS NOT DISTINCT FROM v_effective_is_future
  ) THEN
    RAISE EXCEPTION 'FAIL: omitted old group future/current active state is wrong';
  END IF;
  RAISE NOTICE 'PASS: direct move preserves person/PDD and source history';
END
$move$;

DO $future_same_group_role$
DECLARE
  v_new_membership_id uuid;
  v_old_role text;
  v_old_status text;
  v_old_ends_at timestamptz;
  v_new_role text;
  v_new_starts_at timestamptz;
  v_effective_is_future boolean;
BEGIN
  v_effective_is_future := TIMESTAMPTZ '2026-10-04 00:00:00+09' > now();
  INSERT INTO public.people (id, church_id, display_name, normalized_phone)
  VALUES (
    'eaf40000-0000-0000-0000-000000000004',
    'eaf10000-0000-0000-0000-000000000001',
    'Canonical same-group role person',
    '01077778888'
  );
  INSERT INTO public.memberships (
    id, person_id, church_id, department_id, group_id, role, status, starts_at
  ) VALUES (
    'eaf50000-0000-0000-0000-000000000004',
    'eaf40000-0000-0000-0000-000000000004',
    'eaf10000-0000-0000-0000-000000000001',
    'eaf20000-0000-0000-0000-000000000001',
    'eaf30000-0000-0000-0000-000000000001',
    'member',
    'active',
    TIMESTAMPTZ '2025-01-05 00:00:00+09'
  );
  SELECT result.membership_id
  INTO v_new_membership_id
  FROM public.save_regrouping_memberships_canonical(
    'eaf10000-0000-0000-0000-000000000001',
    'eaf20000-0000-0000-0000-000000000001',
    jsonb_build_array(jsonb_build_object(
      'id', 'eaf30000-0000-0000-0000-000000000001',
      'name', 'Synthetic old group',
      'plan_status', 'active',
      'starts_week_date', '2026-09-13'
    )),
    jsonb_build_array(jsonb_build_object(
      'source_membership_id', 'eaf50000-0000-0000-0000-000000000004',
      'person_id', 'eaf40000-0000-0000-0000-000000000004',
      'group_id', 'eaf30000-0000-0000-0000-000000000001',
      'role_in_group', 'leader',
      'starts_week_date', '2026-10-04'
    )),
    DATE '2026-10-04'
  ) AS result;

  SELECT m.role, m.status, m.ends_at
  INTO v_old_role, v_old_status, v_old_ends_at
  FROM public.memberships AS m
  WHERE m.id = 'eaf50000-0000-0000-0000-000000000004';
  SELECT m.role, m.starts_at
  INTO v_new_role, v_new_starts_at
  FROM public.memberships AS m
  WHERE m.id = v_new_membership_id;

  IF v_new_membership_id IS NULL
     OR v_old_role <> 'member'
     OR v_old_status <> (CASE WHEN v_effective_is_future THEN 'active' ELSE 'ended' END)
     OR v_old_ends_at <> TIMESTAMPTZ '2026-10-03 23:59:59.999999+09'
     OR v_new_role <> 'leader'
     OR v_new_starts_at <> TIMESTAMPTZ '2026-10-04 00:00:00+09' THEN
    RAISE EXCEPTION 'FAIL: future same-group role change did not preserve the old period';
  END IF;
  RAISE NOTICE 'PASS: future same-group role change creates a new period';
END
$future_same_group_role$;

DO $new_person$
DECLARE
  v_new_person_id uuid;
  v_new_membership_id uuid;
  v_new_detail record;
BEGIN
  PERFORM public.save_regrouping_memberships_canonical(
    'eaf10000-0000-0000-0000-000000000001',
    'eaf20000-0000-0000-0000-000000000001',
    jsonb_build_array(jsonb_build_object(
      'id', 'eaf30000-0000-0000-0000-000000000002',
      'name', 'Synthetic destination group',
      'plan_status', 'active',
      'starts_week_date', '2026-09-13'
    )),
    jsonb_build_array(
      jsonb_build_object(
        'source_membership_id', 'eaf50000-0000-0000-0000-000000000001',
        'person_id', 'eaf40000-0000-0000-0000-000000000001',
        'group_id', 'eaf30000-0000-0000-0000-000000000002',
        'role_in_group', 'leader'
      ),
      jsonb_build_object(
        'group_id', 'eaf30000-0000-0000-0000-000000000002',
        'role_in_group', 'member',
        'full_name', 'New canonical person',
        'phone', '01055556666',
        'family_name', 'New family',
        'spouse_name', 'New spouse',
        'children_info', 'New children',
        'notes', 'New note',
        'birth_date', '1990-05-06'
      )
    ),
    DATE '2026-09-13'
  );

  SELECT m.id, m.person_id
  INTO v_new_membership_id, v_new_person_id
  FROM public.memberships AS m
  WHERE m.group_id = 'eaf30000-0000-0000-0000-000000000002'
    AND m.person_id <> 'eaf40000-0000-0000-0000-000000000001'
    AND m.starts_at = TIMESTAMPTZ '2026-09-13 00:00:00+09'
  ORDER BY m.created_at DESC, m.id DESC
  LIMIT 1;

  SELECT d.family_name, d.spouse_name, d.children_info, d.notes
  INTO v_new_detail
  FROM public.person_department_details AS d
  WHERE d.person_id = v_new_person_id
    AND d.department_id = 'eaf20000-0000-0000-0000-000000000001';

  IF v_new_membership_id IS NULL OR v_new_person_id IS NULL
     OR v_new_detail.family_name <> 'New family'
     OR v_new_detail.spouse_name <> 'New spouse'
     OR v_new_detail.children_info <> 'New children'
     OR v_new_detail.notes <> 'New note' THEN
    RAISE EXCEPTION 'FAIL: new canonical person or PDD seed was not materialized';
  END IF;
  RAISE NOTICE 'PASS: new person and destination PDD are canonical';
END
$new_person$;

DO $duplicate$
DECLARE
  v_before integer;
  v_after integer;
BEGIN
  SELECT count(*) INTO v_before FROM public.memberships
  WHERE church_id = 'eaf10000-0000-0000-0000-000000000001'
    AND department_id = 'eaf20000-0000-0000-0000-000000000001';
  BEGIN
    PERFORM public.save_regrouping_memberships_canonical(
      'eaf10000-0000-0000-0000-000000000001',
      'eaf20000-0000-0000-0000-000000000001',
      jsonb_build_array(jsonb_build_object(
        'id', 'eaf30000-0000-0000-0000-000000000002',
        'name', 'Synthetic destination group'
      )),
      jsonb_build_array(
        jsonb_build_object('person_id', 'eaf40000-0000-0000-0000-000000000001', 'group_id', 'eaf30000-0000-0000-0000-000000000002'),
        jsonb_build_object('person_id', 'eaf40000-0000-0000-0000-000000000001', 'group_id', 'eaf30000-0000-0000-0000-000000000002')
      ),
      DATE '2026-09-13'
    );
    RAISE EXCEPTION 'duplicate assignment unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF position('중복' IN SQLERRM) = 0 AND SQLSTATE <> '23514' THEN
      RAISE;
    END IF;
  END;
  SELECT count(*) INTO v_after FROM public.memberships
  WHERE church_id = 'eaf10000-0000-0000-0000-000000000001'
    AND department_id = 'eaf20000-0000-0000-0000-000000000001';
  IF v_after <> v_before THEN
    RAISE EXCEPTION 'FAIL: duplicate request partially changed memberships';
  END IF;
  RAISE NOTICE 'PASS: duplicate board is atomic and fail-closed';
END
$duplicate$;

DO $future$
DECLARE
  v_target_id uuid;
  v_source_id uuid;
  v_target_starts timestamptz;
  v_source_ends timestamptz;
  v_source_status text;
  v_source_group_active boolean;
  v_target_ends timestamptz;
  v_target_group_active boolean;
BEGIN
  SELECT m.id
  INTO v_source_id
  FROM public.memberships AS m
  WHERE m.person_id = 'eaf40000-0000-0000-0000-000000000001'
    AND m.group_id = 'eaf30000-0000-0000-0000-000000000002'
    AND m.status = 'active';

  SELECT result.membership_id
  INTO v_target_id
  FROM public.save_regrouping_memberships_canonical(
    'eaf10000-0000-0000-0000-000000000001',
    'eaf20000-0000-0000-0000-000000000001',
    jsonb_build_array(jsonb_build_object(
      'id', 'eaf30000-0000-0000-0000-000000000003',
      'name', 'Synthetic duplicate group',
      'plan_status', 'ended',
      'starts_week_date', '2026-10-04',
      'ends_week_date', '2026-11-01'
    )),
    jsonb_build_array(jsonb_build_object(
      'source_membership_id', v_source_id,
      'person_id', 'eaf40000-0000-0000-0000-000000000001',
      'group_id', 'eaf30000-0000-0000-0000-000000000003',
      'starts_week_date', '2026-10-04'
    )),
    DATE '2026-10-04'
  ) AS result;
  SELECT m.starts_at INTO v_target_starts FROM public.memberships AS m WHERE m.id = v_target_id;
  SELECT m.ends_at, m.status INTO v_source_ends, v_source_status FROM public.memberships AS m WHERE m.id = v_source_id;
  SELECT m.ends_at INTO v_target_ends FROM public.memberships AS m WHERE m.id = v_target_id;
  SELECT g.is_active INTO v_source_group_active FROM public.groups AS g WHERE g.id = 'eaf30000-0000-0000-0000-000000000002';
  SELECT g.is_active INTO v_target_group_active FROM public.groups AS g WHERE g.id = 'eaf30000-0000-0000-0000-000000000003';
  IF v_target_starts <> TIMESTAMPTZ '2026-10-04 00:00:00+09'
     OR v_source_ends <> TIMESTAMPTZ '2026-10-03 23:59:59.999999+09'
     OR v_source_status <> 'active'
     OR v_source_group_active IS DISTINCT FROM true
     OR v_target_ends <> TIMESTAMPTZ '2026-11-07 23:59:59.999999+09'
     OR v_target_group_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'FAIL: future effective date currentizes or rewrites the wrong period';
  END IF;
  RAISE NOTICE 'PASS: future effective date stays scheduled';
END
$future$;

DO $cross_church$
DECLARE
  v_other_church uuid := 'eaf10000-0000-0000-0000-000000000002';
  v_other_department uuid := 'eaf20000-0000-0000-0000-000000000003';
  v_other_group uuid := 'eaf30000-0000-0000-0000-000000000004';
  v_other_person uuid := 'eaf40000-0000-0000-0000-000000000003';
  v_other_membership uuid := 'eaf50000-0000-0000-0000-000000000003';
BEGIN
  INSERT INTO public.churches (id, name) VALUES (v_other_church, 'Synthetic other church');
  INSERT INTO public.departments (id, church_id, name) VALUES (v_other_department, v_other_church, 'Synthetic other church department');
  INSERT INTO public.groups (id, church_id, department_id, name) VALUES (v_other_group, v_other_church, v_other_department, 'Synthetic other church group');
  INSERT INTO public.people (id, church_id, display_name) VALUES (v_other_person, v_other_church, 'Other church person');
  INSERT INTO public.memberships (id, person_id, church_id, department_id, group_id, starts_at)
  VALUES (v_other_membership, v_other_person, v_other_church, v_other_department, v_other_group, TIMESTAMPTZ '2025-01-05 00:00:00+09');

  BEGIN
    PERFORM public.save_regrouping_memberships_canonical(
      'eaf10000-0000-0000-0000-000000000001',
      'eaf20000-0000-0000-0000-000000000001',
      jsonb_build_array(jsonb_build_object('id', 'eaf30000-0000-0000-0000-000000000002', 'name', 'Synthetic destination group')),
      jsonb_build_array(jsonb_build_object('source_membership_id', v_other_membership, 'group_id', 'eaf30000-0000-0000-0000-000000000002')),
      DATE '2026-09-13'
    );
    RAISE EXCEPTION 'cross-church source unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE <> '23514' THEN
      RAISE;
    END IF;
  END;
  RAISE NOTICE 'PASS: cross-church source is rejected';
END
$cross_church$;

DO $legacy_result$
DECLARE
  v_legacy uuid;
BEGIN
  SELECT result.member_directory_id
  INTO v_legacy
  FROM public.save_regrouping_memberships_unchecked(
    'eaf10000-0000-0000-0000-000000000001',
    'eaf20000-0000-0000-0000-000000000001',
    jsonb_build_array(jsonb_build_object('id', 'eaf30000-0000-0000-0000-000000000003', 'name', 'Synthetic duplicate group')),
    jsonb_build_array(jsonb_build_object('person_id', 'eaf40000-0000-0000-0000-000000000002', 'group_id', 'eaf30000-0000-0000-0000-000000000003')),
    DATE '2026-10-04'
  ) AS result;
  IF v_legacy IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: compatibility result fabricated a legacy ID';
  END IF;
  RAISE NOTICE 'PASS: old compatibility result keeps nullable legacy pointer';
END
$legacy_result$;

ROLLBACK;
