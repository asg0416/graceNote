-- Canonical identity for weekly attendance and prayer records.
--
-- Apply only after the person snapshot columns are present and the isolated
-- clone has confirmed that all current non-null canonical keys are unique.
-- The legacy (week_id, directory_member_id) constraints are intentionally
-- retained until the application writers have switched to this key.
--
-- person_id and recorded_group_id remain nullable because their foreign keys
-- use ON DELETE SET NULL to preserve historical rows when a person or group
-- is removed. New writers must provide week_id, person_id, and
-- recorded_group_id before using ON CONFLICT with this constraint.

BEGIN;

DO $$
BEGIN
  IF to_regclass('public.attendance') IS NULL
     OR to_regclass('public.prayer_entries') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42P01',
      MESSAGE = 'attendance and prayer_entries are required for canonical record keys';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.attendance
    WHERE week_id IS NOT NULL
      AND person_id IS NOT NULL
      AND recorded_group_id IS NOT NULL
    GROUP BY week_id, person_id, recorded_group_id
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23505',
      MESSAGE = 'attendance contains duplicate non-null canonical record keys';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.prayer_entries
    WHERE week_id IS NOT NULL
      AND person_id IS NOT NULL
      AND recorded_group_id IS NOT NULL
    GROUP BY week_id, person_id, recorded_group_id
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23505',
      MESSAGE = 'prayer_entries contains duplicate non-null canonical record keys';
  END IF;
END
$$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.attendance'::regclass
      AND conname = 'attendance_week_person_recorded_group_key'
      AND (
        contype <> 'u'
        OR condeferrable
        OR condeferred
        OR pg_get_constraintdef(oid) <>
          'UNIQUE (week_id, person_id, recorded_group_id)'
      )
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42710',
      MESSAGE = 'attendance canonical key constraint has an unexpected definition';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.attendance'::regclass
      AND conname = 'attendance_week_person_recorded_group_key'
  ) THEN
    ALTER TABLE public.attendance
      ADD CONSTRAINT attendance_week_person_recorded_group_key
      UNIQUE (week_id, person_id, recorded_group_id) NOT DEFERRABLE;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.prayer_entries'::regclass
      AND conname = 'prayer_entries_week_person_recorded_group_key'
      AND (
        contype <> 'u'
        OR condeferrable
        OR condeferred
        OR pg_get_constraintdef(oid) <>
          'UNIQUE (week_id, person_id, recorded_group_id)'
      )
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42710',
      MESSAGE = 'prayer_entries canonical key constraint has an unexpected definition';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.prayer_entries'::regclass
      AND conname = 'prayer_entries_week_person_recorded_group_key'
  ) THEN
    ALTER TABLE public.prayer_entries
      ADD CONSTRAINT prayer_entries_week_person_recorded_group_key
      UNIQUE (week_id, person_id, recorded_group_id) NOT DEFERRABLE;
  END IF;
END
$$;

COMMENT ON CONSTRAINT attendance_week_person_recorded_group_key
  ON public.attendance IS
  'Canonical weekly attendance identity: week, person, and recorded group. Legacy directory key remains during writer migration.';

COMMENT ON CONSTRAINT prayer_entries_week_person_recorded_group_key
  ON public.prayer_entries IS
  'Canonical weekly prayer identity: week, person, and recorded group. Legacy directory key remains during writer migration.';

COMMIT;
