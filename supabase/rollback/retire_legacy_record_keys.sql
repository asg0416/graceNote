-- Restore before rolling back writer definitions. Refuses conflicting data.
BEGIN;
ALTER TABLE public.attendance ADD CONSTRAINT attendance_week_id_directory_member_id_group_id_key
  UNIQUE (week_id,directory_member_id,group_id);
ALTER TABLE public.prayer_entries ADD CONSTRAINT prayer_entries_week_id_directory_member_id_key
  UNIQUE (week_id,directory_member_id);
COMMIT;
