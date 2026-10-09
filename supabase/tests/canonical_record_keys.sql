-- Run against an isolated local clone after applying
-- supabase/candidates/canonical_record_keys.sql. Every fixture is synthetic
-- and the transaction is rolled back.
\set ON_ERROR_STOP on

BEGIN;

-- The new constraints must be immediate so INSERT ... ON CONFLICT can infer
-- them. The six canonical columns stay nullable for SET NULL history repair.
DO $$
DECLARE
  v_definition text;
  v_deferrable boolean;
  v_deferred boolean;
BEGIN
  SELECT pg_get_constraintdef(c.oid), c.condeferrable, c.condeferred
    INTO v_definition, v_deferrable, v_deferred
  FROM pg_constraint c
  WHERE c.conrelid = 'public.attendance'::regclass
    AND c.conname = 'attendance_week_person_recorded_group_key';
  IF NOT FOUND
     OR v_definition <> 'UNIQUE (week_id, person_id, recorded_group_id)'
     OR v_deferrable
     OR v_deferred THEN
    RAISE EXCEPTION 'FAIL: attendance canonical key is missing or deferrable';
  END IF;

  SELECT pg_get_constraintdef(c.oid), c.condeferrable, c.condeferred
    INTO v_definition, v_deferrable, v_deferred
  FROM pg_constraint c
  WHERE c.conrelid = 'public.prayer_entries'::regclass
    AND c.conname = 'prayer_entries_week_person_recorded_group_key';
  IF NOT FOUND
     OR v_definition <> 'UNIQUE (week_id, person_id, recorded_group_id)'
     OR v_deferrable
     OR v_deferred THEN
    RAISE EXCEPTION 'FAIL: prayer canonical key is missing or deferrable';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_attribute a
    WHERE a.attrelid IN (
      'public.attendance'::regclass,
      'public.prayer_entries'::regclass
    )
      AND a.attname IN ('week_id', 'person_id', 'recorded_group_id')
      AND a.attnotnull
  ) THEN
    RAISE EXCEPTION 'FAIL: canonical nullable history columns became NOT NULL';
  END IF;

  RAISE NOTICE 'PASS: canonical constraints are immediate and nullable history columns remain';
END
$$;

INSERT INTO public.churches (id, name)
VALUES ('c9100000-0000-0000-0000-000000000001', 'Synthetic canonical key church');

INSERT INTO public.departments (id, church_id, name)
VALUES ('c9200000-0000-0000-0000-000000000001',
        'c9100000-0000-0000-0000-000000000001',
        'Synthetic canonical key department');

INSERT INTO public.groups (id, church_id, department_id, name)
VALUES
  ('c9300000-0000-0000-0000-000000000001',
   'c9100000-0000-0000-0000-000000000001',
   'c9200000-0000-0000-0000-000000000001',
   'Synthetic canonical key group A'),
  ('c9300000-0000-0000-0000-000000000002',
   'c9100000-0000-0000-0000-000000000001',
   'c9200000-0000-0000-0000-000000000001',
   'Synthetic canonical key group B');

INSERT INTO public.people (id, church_id, display_name)
VALUES
  ('c9400000-0000-0000-0000-000000000001',
   'c9100000-0000-0000-0000-000000000001',
   'Synthetic canonical person A'),
  ('c9400000-0000-0000-0000-000000000002',
   'c9100000-0000-0000-0000-000000000001',
   'Synthetic canonical person B'),
  ('c9400000-0000-0000-0000-000000000003',
   'c9100000-0000-0000-0000-000000000001',
   'Synthetic canonical person C');

INSERT INTO public.weeks (id, church_id, week_date)
VALUES ('c9500000-0000-0000-0000-000000000001',
        'c9100000-0000-0000-0000-000000000001',
        '2026-09-06');

-- The old directory row is removed after its records are written. The records
-- keep their canonical snapshots while the nullable legacy pointer is cleared.
INSERT INTO public.member_directory (
  id, church_id, department_id, full_name, group_name, person_id
)
VALUES
  ('c9600000-0000-0000-0000-000000000001',
   'c9100000-0000-0000-0000-000000000001',
   'c9200000-0000-0000-0000-000000000001',
   'Synthetic canonical directory old',
   'Synthetic canonical key group A',
   'c9400000-0000-0000-0000-000000000001');

-- The first rows establish the canonical key that the roster replacement and
-- NULL-directory cases will collide with.
INSERT INTO public.attendance (
  id, week_id, group_id, directory_member_id, person_id,
  recorded_group_id, status
)
VALUES ('c9700000-0000-0000-0000-000000000001',
        'c9500000-0000-0000-0000-000000000001',
        'c9300000-0000-0000-0000-000000000001',
        'c9600000-0000-0000-0000-000000000001',
        'c9400000-0000-0000-0000-000000000001',
        'c9300000-0000-0000-0000-000000000001',
        'present');

INSERT INTO public.prayer_entries (
  id, week_id, group_id, directory_member_id, person_id,
  recorded_group_id, content, status
)
VALUES ('c9800000-0000-0000-0000-000000000001',
        'c9500000-0000-0000-0000-000000000001',
        'c9300000-0000-0000-0000-000000000001',
        'c9600000-0000-0000-0000-000000000001',
        'c9400000-0000-0000-0000-000000000001',
        'c9300000-0000-0000-0000-000000000001',
        'Synthetic canonical prayer A',
        'published');

DELETE FROM public.member_directory
WHERE id = 'c9600000-0000-0000-0000-000000000001';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.attendance
    WHERE id = 'c9700000-0000-0000-0000-000000000001'
      AND person_id = 'c9400000-0000-0000-0000-000000000001'
      AND recorded_group_id = 'c9300000-0000-0000-0000-000000000001'
      AND directory_member_id IS NULL
  ) OR NOT EXISTS (
    SELECT 1 FROM public.prayer_entries
    WHERE id = 'c9800000-0000-0000-0000-000000000001'
      AND person_id = 'c9400000-0000-0000-0000-000000000001'
      AND recorded_group_id = 'c9300000-0000-0000-0000-000000000001'
      AND directory_member_id IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: deleting old directory did not preserve canonical records';
  END IF;
END
$$;

-- A new directory row for the same person/group now represents the replacement
-- roster entry. Its ID differs from the deleted row, so only the canonical key
-- can reject a duplicate record.
INSERT INTO public.member_directory (
  id, church_id, department_id, full_name, group_name, person_id
)
VALUES ('c9600000-0000-0000-0000-000000000002',
        'c9100000-0000-0000-0000-000000000001',
        'c9200000-0000-0000-0000-000000000001',
        'Synthetic canonical directory new',
        'Synthetic canonical key group A',
        'c9400000-0000-0000-0000-000000000001');

-- A different recorded group in the same week is a distinct canonical key.
-- Leave directory_member_id NULL to prove the old nullable directory key does
-- not prevent a valid group-scoped row.
INSERT INTO public.attendance (
  id, week_id, person_id, recorded_group_id, status
)
VALUES ('c9700000-0000-0000-0000-000000000002',
        'c9500000-0000-0000-0000-000000000001',
        'c9400000-0000-0000-0000-000000000001',
        'c9300000-0000-0000-0000-000000000002',
        'present');

INSERT INTO public.prayer_entries (
  id, week_id, person_id, recorded_group_id, content, status
)
VALUES ('c9800000-0000-0000-0000-000000000002',
        'c9500000-0000-0000-0000-000000000001',
        'c9400000-0000-0000-0000-000000000001',
        'c9300000-0000-0000-0000-000000000002',
        'Synthetic canonical prayer group B',
        'published');

-- Keep an unrelated person's rows as a sentinel. A rejected canonical
-- duplicate must not rewrite another person's record.
INSERT INTO public.attendance (
  id, week_id, person_id, recorded_group_id, status
)
VALUES ('c9700000-0000-0000-0000-000000000003',
        'c9500000-0000-0000-0000-000000000001',
        'c9400000-0000-0000-0000-000000000003',
        'c9300000-0000-0000-0000-000000000001',
        'late');

INSERT INTO public.prayer_entries (
  id, week_id, person_id, recorded_group_id, content, status
)
VALUES ('c9800000-0000-0000-0000-000000000003',
        'c9500000-0000-0000-0000-000000000001',
        'c9400000-0000-0000-0000-000000000003',
        'c9300000-0000-0000-0000-000000000001',
        'Synthetic sentinel prayer',
        'draft');

CREATE TEMP TABLE canonical_key_sentinel_attendance AS
SELECT id, week_id, person_id, recorded_group_id, directory_member_id, status
FROM public.attendance
WHERE id = 'c9700000-0000-0000-0000-000000000003';

CREATE TEMP TABLE canonical_key_sentinel_prayer AS
SELECT id, week_id, person_id, recorded_group_id, directory_member_id, content, status
FROM public.prayer_entries
WHERE id = 'c9800000-0000-0000-0000-000000000003';

DO $$
DECLARE
  v_constraint text;
  v_rows integer;
BEGIN
  INSERT INTO public.attendance (
    id, week_id, group_id, directory_member_id, person_id,
    recorded_group_id, status
  )
  VALUES ('c9700000-0000-0000-0000-000000000004',
          'c9500000-0000-0000-0000-000000000001',
          'c9300000-0000-0000-0000-000000000001',
          'c9600000-0000-0000-0000-000000000002',
          'c9400000-0000-0000-0000-000000000001',
          'c9300000-0000-0000-0000-000000000001',
          'absent')
  ON CONFLICT (week_id, person_id, recorded_group_id) DO NOTHING;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN
    RAISE EXCEPTION 'FAIL: attendance ON CONFLICT did not infer canonical key';
  END IF;

  BEGIN
    INSERT INTO public.attendance (
      id, week_id, group_id, directory_member_id, person_id,
      recorded_group_id, status
    )
    VALUES ('c9700000-0000-0000-0000-000000000004',
            'c9500000-0000-0000-0000-000000000001',
            'c9300000-0000-0000-0000-000000000001',
            'c9600000-0000-0000-0000-000000000002',
            'c9400000-0000-0000-0000-000000000001',
            'c9300000-0000-0000-0000-000000000001',
            'absent');
  EXCEPTION WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
  END;
  IF v_constraint IS DISTINCT FROM 'attendance_week_person_recorded_group_key' THEN
    RAISE EXCEPTION 'FAIL: directory replacement did not hit canonical attendance key (%)', v_constraint;
  END IF;

  v_constraint := NULL;
  INSERT INTO public.prayer_entries (
    id, week_id, group_id, directory_member_id, person_id,
    recorded_group_id, content, status
  )
  VALUES ('c9800000-0000-0000-0000-000000000004',
          'c9500000-0000-0000-0000-000000000001',
          'c9300000-0000-0000-0000-000000000001',
          'c9600000-0000-0000-0000-000000000002',
          'c9400000-0000-0000-0000-000000000001',
          'c9300000-0000-0000-0000-000000000001',
          'Synthetic replacement duplicate',
          'published')
  ON CONFLICT (week_id, person_id, recorded_group_id) DO NOTHING;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN
    RAISE EXCEPTION 'FAIL: prayer ON CONFLICT did not infer canonical key';
  END IF;

  BEGIN
    INSERT INTO public.prayer_entries (
      id, week_id, group_id, directory_member_id, person_id,
      recorded_group_id, content, status
    )
    VALUES ('c9800000-0000-0000-0000-000000000004',
            'c9500000-0000-0000-0000-000000000001',
            'c9300000-0000-0000-0000-000000000001',
            'c9600000-0000-0000-0000-000000000002',
            'c9400000-0000-0000-0000-000000000001',
            'c9300000-0000-0000-0000-000000000001',
            'Synthetic replacement duplicate',
            'published');
  EXCEPTION WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
  END;
  IF v_constraint IS DISTINCT FROM 'prayer_entries_week_person_recorded_group_key' THEN
    RAISE EXCEPTION 'FAIL: directory replacement did not hit canonical prayer key (%)', v_constraint;
  END IF;

  RAISE NOTICE 'PASS: same person and week remain unique after directory replacement';
END
$$;

-- A NULL directory ID must still collide when all canonical key parts exist.
DO $$
DECLARE
  v_constraint text;
BEGIN
  BEGIN
    INSERT INTO public.attendance (
      id, week_id, person_id, recorded_group_id, status
    )
    VALUES ('c9700000-0000-0000-0000-000000000005',
            'c9500000-0000-0000-0000-000000000001',
            'c9400000-0000-0000-0000-000000000001',
            'c9300000-0000-0000-0000-000000000002',
            'absent');
  EXCEPTION WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
  END;
  IF v_constraint IS DISTINCT FROM 'attendance_week_person_recorded_group_key' THEN
    RAISE EXCEPTION 'FAIL: NULL-directory attendance duplicate was not canonical (%)', v_constraint;
  END IF;

  v_constraint := NULL;
  BEGIN
    INSERT INTO public.prayer_entries (
      id, week_id, person_id, recorded_group_id, content, status
    )
    VALUES ('c9800000-0000-0000-0000-000000000005',
            'c9500000-0000-0000-0000-000000000001',
            'c9400000-0000-0000-0000-000000000001',
            'c9300000-0000-0000-0000-000000000002',
            'Synthetic NULL-directory duplicate',
            'published');
  EXCEPTION WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
  END;
  IF v_constraint IS DISTINCT FROM 'prayer_entries_week_person_recorded_group_key' THEN
    RAISE EXCEPTION 'FAIL: NULL-directory prayer duplicate was not canonical (%)', v_constraint;
  END IF;

  RAISE NOTICE 'PASS: NULL legacy directory IDs cannot duplicate a complete canonical key';
END
$$;

DO $$
BEGIN
  IF EXISTS (
    (SELECT id, week_id, person_id, recorded_group_id, directory_member_id, status
     FROM public.attendance
     WHERE id = 'c9700000-0000-0000-0000-000000000003'
     EXCEPT
     SELECT id, week_id, person_id, recorded_group_id, directory_member_id, status
     FROM canonical_key_sentinel_attendance)
    UNION ALL
    (SELECT id, week_id, person_id, recorded_group_id, directory_member_id, status
     FROM canonical_key_sentinel_attendance
     EXCEPT
     SELECT id, week_id, person_id, recorded_group_id, directory_member_id, status
     FROM public.attendance
     WHERE id = 'c9700000-0000-0000-0000-000000000003')
  ) OR EXISTS (
    (SELECT id, week_id, person_id, recorded_group_id, directory_member_id, content, status
     FROM public.prayer_entries
     WHERE id = 'c9800000-0000-0000-0000-000000000003'
     EXCEPT
     SELECT id, week_id, person_id, recorded_group_id, directory_member_id, content, status
     FROM canonical_key_sentinel_prayer)
    UNION ALL
    (SELECT id, week_id, person_id, recorded_group_id, directory_member_id, content, status
     FROM canonical_key_sentinel_prayer
     EXCEPT
     SELECT id, week_id, person_id, recorded_group_id, directory_member_id, content, status
     FROM public.prayer_entries
     WHERE id = 'c9800000-0000-0000-0000-000000000003')
  ) THEN
    RAISE EXCEPTION 'FAIL: duplicate rejection changed another person''s record';
  END IF;
  RAISE NOTICE 'PASS: rejected duplicates leave unrelated records unchanged';
END
$$;

-- Person/group removal must keep historical rows while clearing only the
-- nullable snapshot pointers. This is why the canonical key is not NOT NULL.
INSERT INTO public.attendance (
  id, week_id, person_id, recorded_group_id, status
)
VALUES ('c9700000-0000-0000-0000-000000000006',
        'c9500000-0000-0000-0000-000000000001',
        'c9400000-0000-0000-0000-000000000002',
        'c9300000-0000-0000-0000-000000000002',
        'present');

INSERT INTO public.prayer_entries (
  id, week_id, person_id, recorded_group_id, content, status
)
VALUES ('c9800000-0000-0000-0000-000000000006',
        'c9500000-0000-0000-0000-000000000001',
        'c9400000-0000-0000-0000-000000000002',
        'c9300000-0000-0000-0000-000000000002',
        'Synthetic parent preservation prayer',
        'published');

DELETE FROM public.people
WHERE id = 'c9400000-0000-0000-0000-000000000002';

DELETE FROM public.groups
WHERE id = 'c9300000-0000-0000-0000-000000000002';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.attendance
    WHERE id = 'c9700000-0000-0000-0000-000000000006'
      AND week_id = 'c9500000-0000-0000-0000-000000000001'
      AND person_id IS NULL
      AND recorded_group_id IS NULL
  ) OR NOT EXISTS (
    SELECT 1 FROM public.prayer_entries
    WHERE id = 'c9800000-0000-0000-0000-000000000006'
      AND week_id = 'c9500000-0000-0000-0000-000000000001'
      AND person_id IS NULL
      AND recorded_group_id IS NULL
      AND content = 'Synthetic parent preservation prayer'
  ) THEN
    RAISE EXCEPTION 'FAIL: person/group deletion removed or blocked historical records';
  END IF;
  RAISE NOTICE 'PASS: person/group deletion preserves history with nullable snapshots';
END
$$;

ROLLBACK;
