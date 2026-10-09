-- Synthetic, rollback-only verification for canonical_person_details_writer.sql.
-- Run after person_department_details.sql and the writer candidate on an
-- isolated local clone. No fixture contains real personal data.

\set ON_ERROR_STOP on

BEGIN;
SET CONSTRAINTS ALL DEFERRED;

DO $preflight$
DECLARE
  v_writer regprocedure;
  v_definition text;
BEGIN
  v_writer := to_regprocedure(
    'public.upsert_member_person_membership(uuid,uuid,uuid,text,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean)'
  );
  IF v_writer IS NULL THEN
    RAISE EXCEPTION 'FAIL: upsert_member_person_membership is missing';
  END IF;

  v_definition := lower(pg_get_functiondef(v_writer));
  IF position('person_department_details' IN v_definition) = 0
     OR position('on conflict (person_id, department_id)' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'FAIL: writer does not persist canonical department details';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.person_department_details'::regclass
      AND conname = 'person_department_details_pkey'
      AND contype = 'p'
  ) THEN
    RAISE EXCEPTION 'FAIL: person_department_details key is missing';
  END IF;

  RAISE NOTICE 'PASS: canonical details writer preflight';
END
$preflight$;

-- Service claims are used only for synthetic fixture setup and RPC execution.
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

INSERT INTO public.churches (id, name) VALUES
  ('fdb10000-0000-0000-0000-000000000001', 'Synthetic writer church');

INSERT INTO public.departments (id, church_id, name) VALUES
  ('fdb20000-0000-0000-0000-000000000001', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic writer department A'),
  ('fdb20000-0000-0000-0000-000000000002', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic writer department B');

INSERT INTO public.groups (id, church_id, department_id, name) VALUES
  ('fdb30000-0000-0000-0000-000000000001', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'Writer A'),
  ('fdb30000-0000-0000-0000-000000000002', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000002', 'Writer B');

INSERT INTO public.people (
  id,
  church_id,
  display_name,
  birth_date,
  wedding_anniversary,
  avatar_url
) VALUES (
  'fdb40000-0000-0000-0000-000000000001',
  'fdb10000-0000-0000-0000-000000000001',
  'Synthetic source person',
  DATE '1970-01-01',
  DATE '1990-01-01',
  'https://example.invalid/source.png'
);

INSERT INTO public.member_directory (
  id,
  church_id,
  department_id,
  full_name,
  group_name,
  role_in_group,
  family_name,
  spouse_name,
  children_info,
  notes,
  person_id,
  is_active
) VALUES
  (
    'fdb50000-0000-0000-0000-000000000001',
    'fdb10000-0000-0000-0000-000000000001',
    'fdb20000-0000-0000-0000-000000000001',
    'Synthetic source person A',
    'Writer A',
    'member',
    'Projection family A',
    'Projection spouse A',
    'Projection children A',
    'Projection note A',
    'fdb40000-0000-0000-0000-000000000001',
    true
  ),
  (
    'fdb50000-0000-0000-0000-000000000002',
    'fdb10000-0000-0000-0000-000000000001',
    'fdb20000-0000-0000-0000-000000000002',
    'Synthetic source person B',
    'Writer B',
    'member',
    'Projection family B',
    'Projection spouse B',
    'Projection children B',
    'Projection note B',
    'fdb40000-0000-0000-0000-000000000001',
    true
  );

DO $fixture_memberships$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.memberships AS membership
    WHERE membership.person_id = 'fdb40000-0000-0000-0000-000000000001'
      AND membership.department_id = 'fdb20000-0000-0000-0000-000000000001'
      AND membership.group_id = 'fdb30000-0000-0000-0000-000000000001'
      AND membership.legacy_member_directory_id = 'fdb50000-0000-0000-0000-000000000001'
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.memberships AS membership
    WHERE membership.person_id = 'fdb40000-0000-0000-0000-000000000001'
      AND membership.department_id = 'fdb20000-0000-0000-0000-000000000002'
      AND membership.group_id = 'fdb30000-0000-0000-0000-000000000002'
      AND membership.legacy_member_directory_id = 'fdb50000-0000-0000-0000-000000000002'
  ) THEN
    RAISE EXCEPTION 'FAIL: member_directory fixture did not create canonical memberships';
  END IF;
  RAISE NOTICE 'PASS: member_directory fixture uses trigger-created memberships';
END
$fixture_memberships$;

INSERT INTO public.person_department_details (
  person_id,
  department_id,
  family_name,
  spouse_name,
  children_info,
  notes
) VALUES
  (
    'fdb40000-0000-0000-0000-000000000001',
    'fdb20000-0000-0000-0000-000000000001',
    'Source family A',
    'Source spouse A',
    'Source children A',
    'Source note A'
  ),
  (
    'fdb40000-0000-0000-0000-000000000001',
    'fdb20000-0000-0000-0000-000000000002',
    'Source family B',
    'Source spouse B',
    'Source children B',
    'Source note B'
  );

CREATE FUNCTION pg_temp.assert_canonical_details_before_projection()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.full_name = 'Synthetic details writer create accepted' THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.people AS person
      WHERE person.display_name = NEW.full_name
        AND person.birth_date = DATE '1988-03-04'
        AND person.wedding_anniversary = DATE '2016-05-06'
        AND person.avatar_url = 'https://example.invalid/create.png'
    ) OR NOT EXISTS (
      SELECT 1
      FROM public.people AS person
      JOIN public.person_department_details AS detail
        ON detail.person_id = person.id
      WHERE person.display_name = NEW.full_name
        AND detail.department_id = NEW.department_id
        AND detail.family_name = 'Create family'
        AND detail.spouse_name = 'Create spouse'
        AND detail.children_info = 'Create children'
        AND detail.notes = 'Create note'
    ) THEN
      RAISE EXCEPTION 'FAIL: creation projection ran before canonical details';
    END IF;
  ELSIF NEW.full_name = 'Synthetic details writer create rejected' THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.people AS person
      JOIN public.person_department_details AS detail
        ON detail.person_id = person.id
      WHERE person.display_name = NEW.full_name
        AND person.birth_date = DATE '1989-07-08'
        AND detail.department_id = NEW.department_id
        AND detail.family_name = 'Rejected family'
    ) THEN
      RAISE EXCEPTION 'FAIL: rejected creation reached projection before canonical details';
    END IF;
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Synthetic canonical details creation rejection';
  ELSIF NEW.full_name = 'Synthetic details writer update accepted' AND NEW.department_id = 'fdb20000-0000-0000-0000-000000000002' THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.people AS person
      JOIN public.person_department_details AS detail
        ON detail.person_id = person.id
      WHERE person.id = NEW.person_id
        AND person.display_name = NEW.full_name
        AND person.birth_date = DATE '1991-02-03'
        AND person.wedding_anniversary = DATE '2017-06-07'
        AND person.avatar_url = 'https://example.invalid/update.png'
        AND detail.department_id = NEW.department_id
        AND detail.family_name = 'Updated family B'
        AND detail.spouse_name = 'Updated spouse B'
        AND detail.children_info = 'Updated children B'
        AND detail.notes = 'Updated note B'
    ) THEN
      RAISE EXCEPTION 'FAIL: update projection ran before canonical details';
    END IF;
  ELSIF NEW.full_name = 'Synthetic details writer update rejected' AND NEW.department_id = 'fdb20000-0000-0000-0000-000000000002' THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.people AS person
      JOIN public.person_department_details AS detail
        ON detail.person_id = person.id
      WHERE person.id = NEW.person_id
        AND person.display_name = NEW.full_name
        AND person.birth_date = DATE '1992-08-09'
        AND detail.department_id = NEW.department_id
        AND detail.family_name = 'Rejected update family'
    ) THEN
      RAISE EXCEPTION 'FAIL: rejected update reached projection before canonical details';
    END IF;
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Synthetic canonical details projection rejection';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER zz_test_canonical_details_before_projection
BEFORE INSERT OR UPDATE ON public.member_directory
FOR EACH ROW
WHEN (NEW.full_name LIKE 'Synthetic details writer%')
EXECUTE FUNCTION pg_temp.assert_canonical_details_before_projection();

DO $create$
DECLARE
  v_saved public.member_directory;
BEGIN
  v_saved := public.upsert_member_person_membership(
    p_church_id => 'fdb10000-0000-0000-0000-000000000001',
    p_department_id => 'fdb20000-0000-0000-0000-000000000001',
    p_full_name => 'Synthetic details writer create accepted',
    p_group_name => 'Writer A',
    p_family_name => 'Create family',
    p_spouse_name => 'Create spouse',
    p_children_info => 'Create children',
    p_birth_date => DATE '1988-03-04',
    p_wedding_anniversary => DATE '2016-05-06',
    p_notes => 'Create note',
    p_avatar_url => 'https://example.invalid/create.png'
  );

  IF v_saved.id IS NULL OR v_saved.person_id IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical details creation returned no projection';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.people AS person
    JOIN public.person_department_details AS detail
      ON detail.person_id = person.id
    WHERE person.id = v_saved.person_id
      AND detail.department_id = 'fdb20000-0000-0000-0000-000000000001'
      AND detail.family_name = 'Create family'
  ) THEN
    RAISE EXCEPTION 'FAIL: canonical details creation was not persisted';
  END IF;
  RAISE NOTICE 'PASS: creation writes person and department details before projection';
END
$create$;

DO $edit$
DECLARE
  v_saved public.member_directory;
  v_periods jsonb;
BEGIN
  SELECT jsonb_agg(
    jsonb_build_object(
      'id', membership.id,
      'person_id', membership.person_id,
      'church_id', membership.church_id,
      'department_id', membership.department_id,
      'group_id', membership.group_id,
      'role', membership.role,
      'status', membership.status,
      'starts_at', membership.starts_at,
      'ends_at', membership.ends_at,
      'legacy_member_directory_id', membership.legacy_member_directory_id
    ) ORDER BY membership.id
  )
  INTO v_periods
  FROM public.memberships AS membership
  WHERE membership.person_id = 'fdb40000-0000-0000-0000-000000000001';

  v_saved := public.upsert_member_person_membership(
    p_member_directory_id => 'fdb50000-0000-0000-0000-000000000002',
    p_church_id => 'fdb10000-0000-0000-0000-000000000001',
    p_department_id => 'fdb20000-0000-0000-0000-000000000002',
    p_full_name => 'Synthetic details writer update accepted',
    p_group_name => 'Writer B',
    p_role_in_group => 'member',
    p_family_name => 'Updated family B',
    p_spouse_name => 'Updated spouse B',
    p_children_info => 'Updated children B',
    p_birth_date => DATE '1991-02-03',
    p_wedding_anniversary => DATE '2017-06-07',
    p_notes => 'Updated note B',
    p_avatar_url => 'https://example.invalid/update.png',
    p_person_id => 'fdb40000-0000-0000-0000-000000000001'
  );

  IF v_saved.person_id <> 'fdb40000-0000-0000-0000-000000000001'
     OR v_saved.full_name <> 'Synthetic details writer update accepted' THEN
    RAISE EXCEPTION 'FAIL: canonical details edit returned the wrong identity';
  END IF;
  IF (SELECT birth_date FROM public.people WHERE id = v_saved.person_id) <> DATE '1991-02-03'
     OR (SELECT wedding_anniversary FROM public.people WHERE id = v_saved.person_id) <> DATE '2017-06-07'
     OR (SELECT avatar_url FROM public.people WHERE id = v_saved.person_id) <> 'https://example.invalid/update.png' THEN
    RAISE EXCEPTION 'FAIL: person-wide basic fields were not updated canonically';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = v_saved.person_id
      AND department_id = 'fdb20000-0000-0000-0000-000000000002'
      AND family_name = 'Updated family B'
      AND spouse_name = 'Updated spouse B'
      AND children_info = 'Updated children B'
      AND notes = 'Updated note B'
  ) THEN
    RAISE EXCEPTION 'FAIL: selected department details were not updated';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = v_saved.person_id
      AND department_id = 'fdb20000-0000-0000-0000-000000000001'
      AND family_name = 'Source family A'
      AND spouse_name = 'Source spouse A'
      AND children_info = 'Source children A'
      AND notes = 'Source note A'
  ) THEN
    RAISE EXCEPTION 'FAIL: another department detail was overwritten';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.member_directory
    WHERE id = 'fdb50000-0000-0000-0000-000000000001'
      AND person_id = 'fdb40000-0000-0000-0000-000000000001'
      AND department_id = 'fdb20000-0000-0000-0000-000000000001'
      AND group_name = 'Writer A'
      AND role_in_group = 'member'
      AND family_name = 'Projection family A'
      AND spouse_name = 'Projection spouse A'
      AND children_info = 'Projection children A'
      AND notes = 'Projection note A'
  ) THEN
    RAISE EXCEPTION 'FAIL: another department member_directory projection was overwritten';
  END IF;
  IF v_periods IS DISTINCT FROM (
    SELECT jsonb_agg(
      jsonb_build_object(
        'id', membership.id,
        'person_id', membership.person_id,
        'church_id', membership.church_id,
        'department_id', membership.department_id,
        'group_id', membership.group_id,
        'role', membership.role,
        'status', membership.status,
        'starts_at', membership.starts_at,
        'ends_at', membership.ends_at,
        'legacy_member_directory_id', membership.legacy_member_directory_id
      ) ORDER BY membership.id
    )
    FROM public.memberships AS membership
    WHERE membership.person_id = v_saved.person_id
  ) THEN
    RAISE EXCEPTION 'FAIL: person edit changed membership history';
  END IF;
  RAISE NOTICE 'PASS: edit updates canonical person and only the selected department';
END
$edit$;

DO $rejected_edit$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.upsert_member_person_membership(
      p_member_directory_id => 'fdb50000-0000-0000-0000-000000000002',
      p_church_id => 'fdb10000-0000-0000-0000-000000000001',
      p_department_id => 'fdb20000-0000-0000-0000-000000000002',
      p_full_name => 'Synthetic details writer update rejected',
      p_group_name => 'Writer B',
      p_family_name => 'Rejected update family',
      p_birth_date => DATE '1992-08-09',
      p_person_id => 'fdb40000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: projection rejection was swallowed';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'Synthetic canonical details projection rejection' THEN
      RAISE EXCEPTION 'FAIL: unexpected projection rejection: %', v_message;
    END IF;
  END;

  IF (SELECT display_name FROM public.people WHERE id = 'fdb40000-0000-0000-0000-000000000001')
       <> 'Synthetic details writer update accepted'
     OR (SELECT birth_date FROM public.people WHERE id = 'fdb40000-0000-0000-0000-000000000001')
       <> DATE '1991-02-03'
     OR (SELECT full_name FROM public.member_directory WHERE id = 'fdb50000-0000-0000-0000-000000000002')
       <> 'Synthetic details writer update accepted'
     OR NOT EXISTS (
       SELECT 1
       FROM public.person_department_details
       WHERE person_id = 'fdb40000-0000-0000-0000-000000000001'
         AND department_id = 'fdb20000-0000-0000-0000-000000000002'
         AND family_name = 'Updated family B'
     ) THEN
    RAISE EXCEPTION 'FAIL: rejected edit left a partial canonical or projection change';
  END IF;
  RAISE NOTICE 'PASS: rejected edit rolls back canonical person, details, and projection atomically';
END
$rejected_edit$;

DO $clear$
DECLARE
  v_saved public.member_directory;
BEGIN
  v_saved := public.upsert_member_person_membership(
    p_member_directory_id => 'fdb50000-0000-0000-0000-000000000002',
    p_department_id => 'fdb20000-0000-0000-0000-000000000002',
    p_full_name => 'Synthetic details writer cleared',
    p_group_name => 'Writer B',
    p_family_name => NULL,
    p_spouse_name => NULL,
    p_children_info => NULL,
    p_birth_date => NULL,
    p_wedding_anniversary => NULL,
    p_notes => NULL,
    p_avatar_url => NULL,
    p_person_id => 'fdb40000-0000-0000-0000-000000000001'
  );

  IF (SELECT birth_date FROM public.people WHERE id = v_saved.person_id) IS NOT NULL
     OR (SELECT wedding_anniversary FROM public.people WHERE id = v_saved.person_id) IS NOT NULL
     OR (SELECT avatar_url FROM public.people WHERE id = v_saved.person_id) IS NOT NULL
     OR EXISTS (
       SELECT 1
       FROM public.person_department_details
       WHERE person_id = v_saved.person_id
         AND department_id = 'fdb20000-0000-0000-0000-000000000002'
         AND (family_name IS NOT NULL OR spouse_name IS NOT NULL
              OR children_info IS NOT NULL OR notes IS NOT NULL)
     ) THEN
    RAISE EXCEPTION 'FAIL: nullable edit fields did not clear canonical values';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = v_saved.person_id
      AND department_id = 'fdb20000-0000-0000-0000-000000000001'
      AND family_name = 'Source family A'
  ) THEN
    RAISE EXCEPTION 'FAIL: clearing one department changed another department';
  END IF;
  RAISE NOTICE 'PASS: nullable edit fields clear only the selected canonical values';
END
$clear$;

DO $rejected_create$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.upsert_member_person_membership(
      p_church_id => 'fdb10000-0000-0000-0000-000000000001',
      p_department_id => 'fdb20000-0000-0000-0000-000000000001',
      p_full_name => 'Synthetic details writer create rejected',
      p_group_name => 'Writer A',
      p_family_name => 'Rejected family',
      p_birth_date => DATE '1989-07-08'
    );
    RAISE EXCEPTION 'FAIL: creation rejection was swallowed';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'Synthetic canonical details creation rejection' THEN
      RAISE EXCEPTION 'FAIL: unexpected creation rejection: %', v_message;
    END IF;
  END;

  IF EXISTS (
    SELECT 1
    FROM public.people AS person
    WHERE person.display_name = 'Synthetic details writer create rejected'
  ) OR EXISTS (
    SELECT 1
    FROM public.member_directory
    WHERE full_name = 'Synthetic details writer create rejected'
  ) THEN
    RAISE EXCEPTION 'FAIL: rejected creation left canonical or projection residue';
  END IF;
  RAISE NOTICE 'PASS: rejected creation leaves no canonical or projection residue';
END
$rejected_create$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
