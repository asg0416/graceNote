\set ON_ERROR_STOP on
\ir ../candidates/canonical_regrouping_membership_people.sql
BEGIN;
SET CONSTRAINTS ALL DEFERRED;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

INSERT INTO public.churches (id, name) VALUES
  ('eab10000-0000-0000-0000-000000000001', 'Synthetic canonical regroup people church');
INSERT INTO public.departments (id, church_id, name) VALUES
  ('eab20000-0000-0000-0000-000000000001', 'eab10000-0000-0000-0000-000000000001', 'Synthetic canonical regroup department');
INSERT INTO public.groups (id, church_id, department_id, name) VALUES
  ('eab30000-0000-0000-0000-000000000001', 'eab10000-0000-0000-0000-000000000001', 'eab20000-0000-0000-0000-000000000001', 'Synthetic canonical old group'),
  ('eab30000-0000-0000-0000-000000000002', 'eab10000-0000-0000-0000-000000000001', 'eab20000-0000-0000-0000-000000000001', 'Synthetic canonical new group');
INSERT INTO public.people (id, church_id, display_name, normalized_phone) VALUES
  ('eab40000-0000-0000-0000-000000000001', 'eab10000-0000-0000-0000-000000000001', 'Synthetic canonical person one', '01011112222'),
  ('eab40000-0000-0000-0000-000000000002', 'eab10000-0000-0000-0000-000000000001', 'Synthetic canonical person two', '01033334444'),
  ('eab40000-0000-0000-0000-000000000003', 'eab10000-0000-0000-0000-000000000001', 'Synthetic canonical person three', '01055556666');
INSERT INTO public.person_department_details (person_id, department_id, family_name, spouse_name, children_info, notes) VALUES
  ('eab40000-0000-0000-0000-000000000001', 'eab20000-0000-0000-0000-000000000001', 'Canonical family one', 'Canonical spouse one', NULL, 'Canonical note one');
INSERT INTO public.member_directory (
  id, church_id, department_id, full_name, phone, group_name, role_in_group,
  person_id, is_linked, is_active, joined_at
) VALUES
  ('eab50000-0000-0000-0000-000000000001', 'eab10000-0000-0000-0000-000000000001', 'eab20000-0000-0000-0000-000000000001', 'Legacy alias one', '01099990001', 'Synthetic canonical old group', 'member', 'eab40000-0000-0000-0000-000000000001', false, true, TIMESTAMPTZ '2025-01-01 00:00:00+09'),
  ('eab50000-0000-0000-0000-000000000002', 'eab10000-0000-0000-0000-000000000001', 'eab20000-0000-0000-0000-000000000001', 'Legacy alias two', '01099990002', 'Synthetic canonical old group', 'member', 'eab40000-0000-0000-0000-000000000002', false, true, TIMESTAMPTZ '2025-01-01 00:00:00+09');
-- Projection insert triggers may seed aliases; restore the canonical people
-- values before exercising the writer so wrong assignment aliases cannot win.
UPDATE public.people SET display_name = 'Synthetic canonical person one', normalized_phone = '01011112222'
WHERE id = 'eab40000-0000-0000-0000-000000000001';
UPDATE public.people SET display_name = 'Synthetic canonical person two', normalized_phone = '01033334444'
WHERE id = 'eab40000-0000-0000-0000-000000000002';
INSERT INTO public.memberships (
  id, person_id, church_id, department_id, group_id, role, status, starts_at, ends_at, legacy_member_directory_id
) VALUES (
  'eab60000-0000-0000-0000-000000000003', 'eab40000-0000-0000-0000-000000000003', 'eab10000-0000-0000-0000-000000000001', 'eab20000-0000-0000-0000-000000000001', 'eab30000-0000-0000-0000-000000000001', 'member', 'active', TIMESTAMPTZ '2025-01-01 00:00:00+09', NULL, NULL);
INSERT INTO public.memberships (
  id, person_id, church_id, department_id, group_id, role, status, starts_at, ends_at, legacy_member_directory_id
) VALUES (
  'eab60000-0000-0000-0000-000000000010', 'eab40000-0000-0000-0000-000000000001', 'eab10000-0000-0000-0000-000000000001', 'eab20000-0000-0000-0000-000000000001', 'eab30000-0000-0000-0000-000000000001', 'member', 'ended', TIMESTAMPTZ '2020-01-01 00:00:00+09', TIMESTAMPTZ '2020-12-31 23:59:59+09', NULL);

DO $preflight$
DECLARE v4 text; v5 text;
BEGIN
  v4 := pg_get_functiondef('public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb)'::regprocedure);
  v5 := pg_get_functiondef('public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date)'::regprocedure);
  IF v4 ~* '(from|join)[[:space:]]+public\\.member_directory'
     OR v5 ~* '(from|join)[[:space:]]+public\\.member_directory'
     OR v4 ~* 'md\\.(full_name|phone|group_name)'
     OR v5 ~* 'md\\.(full_name|phone|group_name)' THEN
    RAISE EXCEPTION 'FAIL: regrouping writers still read member_directory identity fields';
  END IF;
  IF position('source_membership_id' IN v4) = 0
     OR position('source_member_directory_id' IN v4) = 0
     OR position('source_membership_id' IN v5) = 0
     OR position('source_member_directory_id' IN v5) = 0 THEN
    RAISE EXCEPTION 'FAIL: canonical source pointer contract is missing';
  END IF;
  RAISE NOTICE 'PASS: regrouping writers use canonical source pointer contract';
END
$preflight$;

CREATE TEMP TABLE regroup_people_before ON COMMIT DROP AS
SELECT id, person_id, group_id, role, status, starts_at, ends_at
FROM public.memberships
WHERE id IN ('eab60000-0000-0000-0000-000000000003', 'eab60000-0000-0000-0000-000000000010');

SELECT * FROM public.save_regrouping_memberships_unchecked(
  'eab10000-0000-0000-0000-000000000001',
  'eab20000-0000-0000-0000-000000000001',
  '[{"id":"eab30000-0000-0000-0000-000000000002","name":"Synthetic canonical new group"}]'::jsonb,
  '[
    {"id":"client-directory-source","source_member_directory_id":"eab50000-0000-0000-0000-000000000001","full_name":"Wrong source alias","phone":"01000000001","group_id":"eab30000-0000-0000-0000-000000000002","role_in_group":"leader"},
    {"id":"client-membership-source","source_membership_id":"eab60000-0000-0000-0000-000000000003","full_name":"Wrong membership alias","phone":"01000000002","group_id":"eab30000-0000-0000-0000-000000000002","role_in_group":"member"},
    {"id":"client-canonical-only","person_id":"eab40000-0000-0000-0000-000000000002","full_name":"Wrong canonical alias","phone":"01000000003","group_id":"eab30000-0000-0000-0000-000000000002","role_in_group":"member"}
  ]'::jsonb
);

DO $four_assertions$
DECLARE v_source_membership_id uuid; v_p3_membership_count integer; v_p2_directory_count integer;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.member_directory
    WHERE id = 'eab50000-0000-0000-0000-000000000001'
      AND person_id = 'eab40000-0000-0000-0000-000000000001'
      AND group_name = 'Synthetic canonical new group'
      AND role_in_group = 'leader'
      AND is_active
  ) THEN
    RAISE EXCEPTION 'FAIL: source directory pointer did not resolve through canonical person';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.member_directory
    WHERE person_id = 'eab40000-0000-0000-0000-000000000003'
      AND group_name = 'Synthetic canonical new group'
      AND full_name = 'Synthetic canonical person three'
      AND phone = '01055556666'
      AND is_active
  ) THEN
    RAISE EXCEPTION 'FAIL: source membership-only assignment did not use people';
  END IF;
  SELECT count(*) INTO v_p2_directory_count
  FROM public.member_directory
  WHERE person_id = 'eab40000-0000-0000-0000-000000000002'
    AND group_name = 'Synthetic canonical new group'
    AND full_name = 'Synthetic canonical person two'
    AND phone = '01033334444'
    AND is_active;
  IF v_p2_directory_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: canonical-only assignment did not use canonical person basics';
  END IF;
  SELECT count(*) INTO v_p3_membership_count
  FROM public.memberships
  WHERE person_id = 'eab40000-0000-0000-0000-000000000003'
    AND group_id = 'eab30000-0000-0000-0000-000000000002'
    AND status = 'active';
  IF v_p3_membership_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: source membership-only assignment did not create one target membership';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.member_directory
    WHERE person_id IN ('eab40000-0000-0000-0000-000000000002','eab40000-0000-0000-0000-000000000003')
      AND is_active
      AND (full_name LIKE 'Wrong %' OR phone LIKE '010000000%')
  ) THEN
    RAISE EXCEPTION 'FAIL: assignment alias leaked over canonical person fields';
  END IF;
  IF EXISTS (
    (SELECT * FROM regroup_people_before WHERE id = 'eab60000-0000-0000-0000-000000000010')
    EXCEPT
    SELECT id, person_id, group_id, role, status, starts_at, ends_at
    FROM public.memberships WHERE id = 'eab60000-0000-0000-0000-000000000010'
  ) OR EXISTS (
    SELECT id, person_id, group_id, role, status, starts_at, ends_at
    FROM public.memberships WHERE id = 'eab60000-0000-0000-0000-000000000010'
    EXCEPT
    SELECT * FROM regroup_people_before WHERE id = 'eab60000-0000-0000-0000-000000000010'
  ) THEN
    RAISE EXCEPTION 'FAIL: historical membership was modified';
  END IF;
  RAISE NOTICE 'PASS: 4-arg canonical-only, source membership, and source directory assignments';
END
$four_assertions$;

-- The source membership pointer remains canonical even when the assignment
-- deliberately supplies a false display alias. Resolve the current target ID
-- from memberships rather than depending on projection text.
CREATE TEMP TABLE regroup_five_expected_membership ON COMMIT DROP AS
SELECT id
FROM public.memberships
WHERE legacy_member_directory_id = 'eab50000-0000-0000-0000-000000000001'
  AND person_id = 'eab40000-0000-0000-0000-000000000001'
  AND group_id = 'eab30000-0000-0000-0000-000000000002'
  AND status = 'active'
ORDER BY created_at DESC, id
LIMIT 1;
DO $five_call$
DECLARE
  v_source_membership_id uuid;
BEGIN
  SELECT id INTO v_source_membership_id FROM regroup_five_expected_membership;
  IF v_source_membership_id IS NULL THEN
    RAISE EXCEPTION 'FAIL: synthetic active canonical source membership was not created';
  END IF;
  PERFORM 1
  FROM public.save_regrouping_memberships_unchecked(
    'eab10000-0000-0000-0000-000000000001',
    'eab20000-0000-0000-0000-000000000001',
    '[{"id":"eab30000-0000-0000-0000-000000000002","name":"Synthetic canonical new group","starts_week_date":"2027-03-01"}]'::jsonb,
    jsonb_build_array(jsonb_build_object(
      'id', 'client-effective-source',
      'source_membership_id', v_source_membership_id::text,
      'full_name', 'Still wrong alias',
      'phone', '01000000004',
      'group_id', 'eab30000-0000-0000-0000-000000000002',
      'role_in_group', 'member',
      'starts_week_date', '2027-03-01'
    )),
    DATE '2027-03-01'
  );
END
$five_call$;

DO $five_assertions$
DECLARE v_source_membership_id uuid;
BEGIN
  SELECT id INTO v_source_membership_id FROM regroup_five_expected_membership;
  IF NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_source_membership_id
      AND starts_at::date = DATE '2027-03-01'
      AND person_id = 'eab40000-0000-0000-0000-000000000001'
      AND group_id = 'eab30000-0000-0000-0000-000000000002'
      AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'FAIL: 5-arg source membership did not update canonical target period';
  END IF;
  IF EXISTS (
    (SELECT * FROM regroup_people_before WHERE id = 'eab60000-0000-0000-0000-000000000010')
    EXCEPT
    SELECT id, person_id, group_id, role, status, starts_at, ends_at
    FROM public.memberships WHERE id = 'eab60000-0000-0000-0000-000000000010'
  ) OR EXISTS (
    SELECT id, person_id, group_id, role, status, starts_at, ends_at
    FROM public.memberships WHERE id = 'eab60000-0000-0000-0000-000000000010'
    EXCEPT
    SELECT * FROM regroup_people_before WHERE id = 'eab60000-0000-0000-0000-000000000010'
  ) THEN
    RAISE EXCEPTION 'FAIL: 5-arg update changed historical period';
  END IF;
  RAISE NOTICE 'PASS: 5-arg canonical source pointer preserves membership identity and history';
END
$five_assertions$;

SAVEPOINT wrong_source;
DO $wrong_source$
BEGIN
  BEGIN
    PERFORM public.save_regrouping_memberships_unchecked(
      'eab10000-0000-0000-0000-000000000001',
      'eab20000-0000-0000-0000-000000000001',
      '[{"id":"eab30000-0000-0000-0000-000000000002","name":"Synthetic canonical new group"}]'::jsonb,
      '[{"id":"client-wrong-source","source_membership_id":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","person_id":"eab40000-0000-0000-0000-000000000002","full_name":"Synthetic canonical person two","phone":"01033334444","group_id":"eab30000-0000-0000-0000-000000000002"}]'::jsonb
    );
    RAISE EXCEPTION 'FAIL: cross-church/missing source membership was accepted';
  EXCEPTION WHEN OTHERS THEN
    IF position('Canonical source membership' IN SQLERRM) = 0 THEN
      RAISE;
    END IF;
  END;
END
$wrong_source$;
ROLLBACK TO SAVEPOINT wrong_source;
DO $wrong_source_notice$
BEGIN
  RAISE NOTICE 'PASS: invalid canonical source membership is rejected without name/phone fallback';
END
$wrong_source_notice$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
