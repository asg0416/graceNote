-- Installation rollback for canonical_record_keys.sql.
-- It removes only the two canonical constraints. Legacy directory-based
-- unique constraints and all historical rows remain unchanged.

BEGIN;

ALTER TABLE public.attendance
  DROP CONSTRAINT IF EXISTS attendance_week_person_recorded_group_key;

ALTER TABLE public.prayer_entries
  DROP CONSTRAINT IF EXISTS prayer_entries_week_person_recorded_group_key;

COMMIT;
