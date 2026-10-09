-- Apply after canonical_record_keys, canonical_record_writer_keys and clients.
BEGIN;
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname IN ('public','private') AND p.prokind='f'
      AND p.prosrc ~* '(on conflict[^\n]*directory_member|attendance_week_id_directory_member_id_group_id_key|prayer_entries_week_id_directory_member_id_key)'
  ) THEN
    RAISE EXCEPTION 'Legacy record writer remains; refusing key retirement';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_index WHERE indrelid='public.attendance'::regclass
      AND indisunique AND indisvalid
      AND pg_get_indexdef(indexrelid) LIKE '%(week_id, person_id, recorded_group_id)%'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_index WHERE indrelid='public.prayer_entries'::regclass
      AND indisunique AND indisvalid
      AND pg_get_indexdef(indexrelid) LIKE '%(week_id, person_id, recorded_group_id)%'
  ) THEN RAISE EXCEPTION 'Canonical record keys are missing'; END IF;
END $$;
ALTER TABLE public.attendance DROP CONSTRAINT attendance_week_id_directory_member_id_group_id_key;
ALTER TABLE public.prayer_entries DROP CONSTRAINT prayer_entries_week_id_directory_member_id_key;
COMMIT;
