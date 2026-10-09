-- Isolated local clone only. Existing local rows are restored by ROLLBACK.
BEGIN;
CREATE TEMP TABLE tested_membership AS
SELECT m.id FROM public.memberships m
WHERE EXISTS (SELECT 1 FROM public.prayer_entries p WHERE p.membership_id=m.id)
  AND EXISTS (SELECT 1 FROM public.attendance a WHERE a.membership_id=m.id)
LIMIT 1;
CREATE TEMP TABLE preserved_prayers AS
SELECT id,person_id,recorded_group_id,recorded_department_id FROM public.prayer_entries
WHERE membership_id IN (SELECT id FROM tested_membership);
CREATE TEMP TABLE preserved_attendance AS
SELECT id,person_id,recorded_group_id,recorded_department_id FROM public.attendance
WHERE membership_id IN (SELECT id FROM tested_membership);
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM tested_membership) THEN
    RAISE EXCEPTION 'A membership with both kinds of records is required';
  END IF;
END $$;
DELETE FROM public.memberships WHERE id IN (SELECT id FROM tested_membership);
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
  IF EXISTS (
    SELECT 1 FROM preserved_prayers expected
    LEFT JOIN public.prayer_entries actual ON actual.id=expected.id
    WHERE actual.id IS NULL OR actual.person_id IS DISTINCT FROM expected.person_id
      OR actual.membership_id IN (SELECT id FROM tested_membership)
      OR actual.recorded_group_id IS DISTINCT FROM expected.recorded_group_id
      OR actual.recorded_department_id IS DISTINCT FROM expected.recorded_department_id
  ) OR EXISTS (
    SELECT 1 FROM preserved_attendance expected
    LEFT JOIN public.attendance actual ON actual.id=expected.id
    WHERE actual.id IS NULL OR actual.person_id IS DISTINCT FROM expected.person_id
      OR actual.membership_id IN (SELECT id FROM tested_membership)
      OR actual.recorded_group_id IS DISTINCT FROM expected.recorded_group_id
      OR actual.recorded_department_id IS DISTINCT FROM expected.recorded_department_id
  ) THEN
    RAISE EXCEPTION 'Membership removal changed the person or removed historical records';
  END IF;
  IF (SELECT count(*) FROM pg_constraint
      WHERE conrelid='public.memberships'::regclass
        AND confrelid='public.groups'::regclass AND contype='f') <> 1 THEN
    RAISE EXCEPTION 'REST still has ambiguous membership/group relationships';
  END IF;
END $$;
ROLLBACK;
