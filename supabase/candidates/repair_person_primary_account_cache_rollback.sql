-- Installation rollback only for repair_person_primary_account_cache.sql.
-- It restores the backed-up reverse pointers and removes only the uniqueness
-- constraint installed by that candidate. It never deletes or merges people.
-- Run only against the isolated local clone after review.
\set ON_ERROR_STOP on

BEGIN;

DO $function$
BEGIN
  IF to_regclass('private.person_primary_account_repair_backup') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42P01',
      MESSAGE = 'Repair backup table is missing; rollback cannot proceed.';
  END IF;
END
$function$;

LOCK TABLE
  public.people,
  public.profiles,
  public.member_directory,
  public.memberships,
  public.prayer_entries,
  public.attendance,
  public.attendance_roster_snapshot_members,
  public.attendance_roster_snapshot_events,
  public.regrouping_plan_assignments,
  public.regrouping_plan_groups,
  public.person_department_lifecycle_events,
  public.department_transfer_members,
  public.personal_devotions,
  private.person_church_transfer_events,
  private.account_erasure_jobs
IN SHARE ROW EXCLUSIVE MODE;

DO $function$
DECLARE
  v_backup_count bigint;
  v_current_duplicate boolean;
  v_primary_profile_attnum smallint;
  v_constraint_count bigint;
  v_constraint_deferrable boolean;
  v_constraint_deferred boolean;
BEGIN
  SELECT count(*)
  INTO v_backup_count
  FROM private.person_primary_account_repair_backup;
  IF v_backup_count = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Repair backup is empty; rollback cannot proceed.';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.people
    WHERE primary_profile_id IS NOT NULL
    GROUP BY primary_profile_id
    HAVING count(*) > 1
  )
  INTO v_current_duplicate;
  IF v_current_duplicate THEN
    RAISE EXCEPTION USING ERRCODE = '23505',
      MESSAGE = 'Unexpected duplicate primary profile exists before rollback.';
  END IF;

  SELECT attnum
  INTO v_primary_profile_attnum
  FROM pg_attribute
  WHERE attrelid = 'public.people'::regclass
    AND attname = 'primary_profile_id'
    AND NOT attisdropped;

  SELECT count(*), bool_or(condeferrable), bool_or(condeferred)
  INTO v_constraint_count, v_constraint_deferrable, v_constraint_deferred
  FROM pg_constraint
  WHERE conrelid = 'public.people'::regclass
    AND conname = 'people_primary_profile_id_unique'
    AND contype = 'u'
    AND conkey = ARRAY[v_primary_profile_attnum]::smallint[];

  IF v_constraint_count <> 1
     OR NOT coalesce(v_constraint_deferrable, false)
     OR NOT coalesce(v_constraint_deferred, false) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Expected deferred primary profile uniqueness constraint is missing.';
  END IF;
END
$function$;

DO $function$
BEGIN
  IF to_regprocedure('private.person_has_direct_reference(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'The repair direct-reference helper is missing; rollback cannot restore cleanup behavior safely.';
  END IF;
END
$function$;

-- Every backup row must still describe the exact post-repair state. Any
-- account/person change, new source reference, or deleted row aborts rollback.
CREATE TEMP TABLE person_primary_account_repair_rollback_candidates
ON COMMIT DROP AS
SELECT b.person_id, b.old_profile_id, b.canonical_person_id
FROM private.person_primary_account_repair_backup b
JOIN public.people source
  ON source.id = b.person_id
JOIN public.profiles account
  ON account.id = b.old_profile_id
JOIN public.people canonical
  ON canonical.id = b.canonical_person_id
WHERE source.primary_profile_id IS NULL
  AND account.person_id = b.canonical_person_id
  AND canonical.primary_profile_id = account.id
  AND source.church_id IS NOT NULL
  AND account.church_id = source.church_id
  AND canonical.church_id = account.church_id
  AND (
    SELECT count(*)
    FROM public.profiles same_person_accounts
    WHERE same_person_accounts.person_id = account.person_id
  ) = 1
  AND NOT EXISTS (
    SELECT 1 FROM public.profiles old_account
    WHERE old_account.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.member_directory old_directory
    WHERE old_directory.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.memberships old_membership
    WHERE old_membership.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.prayer_entries old_prayer
    WHERE old_prayer.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.attendance old_attendance
    WHERE old_attendance.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.attendance_roster_snapshot_members old_snapshot_member
    WHERE old_snapshot_member.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.attendance_roster_snapshot_events old_snapshot_event
    WHERE old_snapshot_event.person_id = source.id
       OR old_snapshot_event."before" ->> 'person_id' = source.id::text
       OR old_snapshot_event."after" ->> 'person_id' = source.id::text
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.regrouping_plan_assignments old_assignment
    WHERE old_assignment.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.regrouping_plan_groups old_plan_group
    WHERE old_plan_group.leader_person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.person_department_lifecycle_events old_lifecycle
    WHERE old_lifecycle.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM private.person_church_transfer_events old_transfer
    WHERE old_transfer.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.department_transfer_members old_transfer_member
    WHERE old_transfer_member.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.personal_devotions old_devotion
    WHERE old_devotion.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM private.account_erasure_jobs old_erasure
    WHERE old_erasure.person_id = source.id
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.prayer_entries account_prayer
    WHERE account_prayer.member_id = account.id
      AND account_prayer.person_id IS DISTINCT FROM account.person_id
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.member_directory account_directory
    WHERE account_directory.profile_id = account.id
      AND account_directory.person_id IS DISTINCT FROM account.person_id
  );

DO $function$
DECLARE
  v_backup_count bigint;
  v_candidate_count bigint;
BEGIN
  SELECT count(*) INTO v_backup_count
  FROM private.person_primary_account_repair_backup;
  SELECT count(*) INTO v_candidate_count
  FROM person_primary_account_repair_rollback_candidates;
  IF v_candidate_count <> v_backup_count THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Rollback guard rejected a changed or missing backed-up mapping.';
  END IF;
END
$function$;

ALTER TABLE public.people
  DROP CONSTRAINT people_primary_profile_id_unique;

DO $function$
DECLARE
  v_restored_count bigint;
  v_backup_count bigint;
BEGIN
  SELECT count(*) INTO v_backup_count
  FROM private.person_primary_account_repair_backup;

  UPDATE public.people source
  SET primary_profile_id = candidate.old_profile_id,
      updated_at = clock_timestamp()
  FROM person_primary_account_repair_rollback_candidates candidate
  WHERE source.id = candidate.person_id
    AND source.primary_profile_id IS NULL;
  GET DIAGNOSTICS v_restored_count = ROW_COUNT;

  IF v_restored_count <> v_backup_count THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Rollback restore count does not match the backup.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM person_primary_account_repair_rollback_candidates candidate
    WHERE NOT EXISTS (
      SELECT 1
      FROM public.people source
      JOIN public.profiles account ON account.id = candidate.old_profile_id
      WHERE source.id = candidate.person_id
        AND source.primary_profile_id = candidate.old_profile_id
        AND account.person_id = candidate.canonical_person_id
    )
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Rollback verification failed for a backed-up mapping.';
  END IF;

  RAISE NOTICE 'PASS: restored % backed-up primary account cache rows and retained the private evidence table.', v_restored_count;
END
$function$;

-- Restore the pre-candidate cleanup behavior after the guarded data rollback.
-- The candidate-only direct-reference helper is removed only after the
-- trigger function no longer depends on it.
CREATE OR REPLACE FUNCTION public.cleanup_empty_profile_person()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF OLD.person_id IS NOT NULL
     AND NEW.person_id IS DISTINCT FROM OLD.person_id
     AND NOT private.profile_person_has_history(OLD.person_id, OLD.id, OLD.church_id) THEN
    DELETE FROM public.people
    WHERE id = OLD.person_id
      AND primary_profile_id = OLD.id;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.cleanup_empty_profile_person()
  FROM PUBLIC, anon, authenticated;

DROP FUNCTION private.person_has_direct_reference(uuid);

COMMIT;
