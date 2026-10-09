-- Post-apply checks for retire_membership_legacy_ids.sql.
-- No source rows or private backup contents are printed.
\set ON_ERROR_STOP on
BEGIN;

DO $check$
DECLARE
  v_trigger_definition text;
  v_membership_backup_count bigint;
  v_attendance_backup_count bigint;
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'public.memberships'::regclass
      AND attname = 'legacy_group_member_id'
      AND NOT attisdropped
  ) THEN
    RAISE EXCEPTION 'FAIL: memberships legacy identifier column remains';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'public.attendance'::regclass
      AND attname = 'group_member_id'
      AND NOT attisdropped
  ) THEN
    RAISE EXCEPTION 'FAIL: attendance legacy identifier column remains';
  END IF;
  IF to_regclass('public.memberships_legacy_group_member_id_key') IS NOT NULL
     OR to_regclass('public.idx_memberships_directory_only_unique') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: legacy membership uniqueness objects remain';
  END IF;
  IF to_regclass('public.idx_memberships_directory_id_lookup') IS NULL THEN
    RAISE EXCEPTION 'FAIL: directory lookup index is missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_index i
    WHERE i.indexrelid = 'public.idx_memberships_directory_id_lookup'::regclass
      AND NOT i.indisunique
      AND pg_get_expr(i.indpred, i.indrelid) ~* 'legacy_member_directory_id'
  ) THEN
    RAISE EXCEPTION 'FAIL: directory lookup index must be nonunique and partial';
  END IF;

  IF to_regclass('private.retired_membership_legacy_group_member_id_backup') IS NULL
     OR to_regclass('private.retired_attendance_group_member_id_backup') IS NULL THEN
    RAISE EXCEPTION 'FAIL: private legacy identifier backups are missing';
  END IF;
  SELECT count(*) INTO v_membership_backup_count
  FROM private.retired_membership_legacy_group_member_id_backup;
  SELECT count(*) INTO v_attendance_backup_count
  FROM private.retired_attendance_group_member_id_backup;
  IF v_membership_backup_count <> (
    SELECT count(*) FROM private.retired_group_members_backup
  ) THEN
    RAISE EXCEPTION 'FAIL: membership legacy backup does not cover every retired group-member row';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM private.retired_attendance_group_member_id_backup a
    WHERE NOT EXISTS (
      SELECT 1
      FROM private.retired_membership_legacy_group_member_id_backup m
      WHERE m.legacy_group_member_id = a.group_member_id
    )
  ) THEN
    RAISE EXCEPTION 'FAIL: attendance legacy backup has no membership mapping';
  END IF;
  IF NOT (
    SELECT relrowsecurity
    FROM pg_class
    WHERE oid = 'private.retired_membership_legacy_group_member_id_backup'::regclass
  ) OR NOT (
    SELECT relrowsecurity
    FROM pg_class
    WHERE oid = 'private.retired_attendance_group_member_id_backup'::regclass
  ) THEN
    RAISE EXCEPTION 'FAIL: private backup RLS is disabled';
  END IF;
  IF has_table_privilege('anon', 'private.retired_membership_legacy_group_member_id_backup', 'SELECT')
     OR has_table_privilege('authenticated', 'private.retired_membership_legacy_group_member_id_backup', 'SELECT')
     OR has_table_privilege('service_role', 'private.retired_membership_legacy_group_member_id_backup', 'SELECT')
     OR has_table_privilege('anon', 'private.retired_attendance_group_member_id_backup', 'SELECT')
     OR has_table_privilege('authenticated', 'private.retired_attendance_group_member_id_backup', 'SELECT')
     OR has_table_privilege('service_role', 'private.retired_attendance_group_member_id_backup', 'SELECT') THEN
    RAISE EXCEPTION 'FAIL: private legacy identifier backup is client-readable';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('public', 'private')
      AND p.prokind = 'f'
      AND p.prosrc ~* '(legacy_group_member_id|group_member_id)'
  ) THEN
      RAISE EXCEPTION 'FAIL: live function still reads a retired identifier';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'phase2_sync_member_directory'
      AND p.prosrc ~* 'starts_at\s*<=\s*v_now'
  ) THEN
    RAISE EXCEPTION 'FAIL: directory sync filters out future membership periods';
  END IF;
  SELECT pg_get_triggerdef(t.oid)
  INTO v_trigger_definition
  FROM pg_trigger t
  WHERE t.tgrelid = 'public.attendance'::regclass
    AND t.tgname = 'phase3_attendance_person_snapshot'
    AND NOT t.tgisinternal;
  IF v_trigger_definition IS NULL
     OR v_trigger_definition ~* 'group_member_id' THEN
    RAISE EXCEPTION 'FAIL: attendance snapshot trigger still names the retired column';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.attendance'::regclass
      AND conname = 'attendance_week_person_recorded_group_key'
  ) THEN
    RAISE EXCEPTION 'FAIL: canonical attendance record key is missing';
  END IF;

  RAISE NOTICE 'PASS: legacy identifier columns retired, directory lookup indexing preserved, and private rollback evidence isolated (membership backups %, attendance backups %).',
    v_membership_backup_count, v_attendance_backup_count;
END
$check$;

ROLLBACK;
