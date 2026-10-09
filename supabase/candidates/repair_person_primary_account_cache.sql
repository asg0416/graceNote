-- Candidate repair for stale people.primary_profile_id cache rows.
--
-- This candidate is intentionally fail-closed. It only clears a reverse cache
-- when profiles.person_id identifies an existing canonical person, that person
-- points back to the same profile, and the source person has no direct person
-- references or history. It never merges or deletes a people row.
-- Run only against the isolated local clone after review.
\set ON_ERROR_STOP on

BEGIN;

CREATE TABLE IF NOT EXISTS private.person_primary_account_repair_backup (
  person_id uuid PRIMARY KEY,
  old_profile_id uuid NOT NULL,
  canonical_person_id uuid NOT NULL,
  repaired_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT person_primary_account_repair_backup_distinct_people
    CHECK (person_id IS DISTINCT FROM canonical_person_id)
);

-- The backup is durable restoration evidence. It deliberately has no foreign
-- keys so a later account/person lifecycle operation cannot erase the record or
-- become blocked by the audit table. The IDs are not exposed to client roles.
ALTER TABLE private.person_primary_account_repair_backup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.person_primary_account_repair_backup
  FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.person_primary_account_repair_backup IS
  'Stale primary account cache repair evidence. Privileged restoration only; no client access.';

DO $function$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'private'
      AND table_name = 'person_primary_account_repair_backup'
      AND column_name = 'person_id'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'private'
      AND table_name = 'person_primary_account_repair_backup'
      AND column_name = 'old_profile_id'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'private'
      AND table_name = 'person_primary_account_repair_backup'
      AND column_name = 'canonical_person_id'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'private'
      AND table_name = 'person_primary_account_repair_backup'
      AND column_name = 'repaired_at'
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Repair backup table has an unexpected shape.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'private.person_primary_account_repair_backup'::regclass
      AND contype = 'p'
      AND conkey = ARRAY[
        (
          SELECT attnum
          FROM pg_attribute
          WHERE attrelid = 'private.person_primary_account_repair_backup'::regclass
            AND attname = 'person_id'
            AND NOT attisdropped
        )
      ]::smallint[]
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Repair backup table must keep person_id as its primary key.';
  END IF;
END
$function$;

-- Freeze all tables used by the selector while the backup and cache update are
-- made. SHARE ROW EXCLUSIVE permits reads but blocks concurrent DML, so a new
-- source reference cannot appear between validation and the cache clear.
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
  v_existing_backup_count bigint;
BEGIN
  SELECT count(*)
  INTO v_existing_backup_count
  FROM private.person_primary_account_repair_backup;

  IF v_existing_backup_count <> 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Repair backup already contains rows; inspect before rerunning.';
  END IF;
END
$function$;

-- The profile relink trigger may run after an account is attached to the
-- canonical person. Keep the existing empty-person delete guard, and add a
-- separate stale-cache guard: a different people row is eligible only when it
-- has no direct person references and the new canonical person points back to
-- this profile in the same church. Profile-bound history is intentionally not
-- treated as a source-person reference because it belongs to the canonical
-- person after the relink.
DO $function$
BEGIN
  IF to_regprocedure('private.person_has_direct_reference(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42710',
      MESSAGE = 'The private person direct-reference helper already exists; inspect before replacing cleanup behavior.';
  END IF;
END
$function$;

CREATE FUNCTION private.person_has_direct_reference(p_person_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
SELECT p_person_id IS NOT NULL AND (
  EXISTS (
    SELECT 1 FROM public.profiles account
    WHERE account.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.member_directory directory
    WHERE directory.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.memberships membership
    WHERE membership.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.prayer_entries prayer
    WHERE prayer.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.attendance attendance
    WHERE attendance.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.attendance_roster_snapshot_members snapshot_member
    WHERE snapshot_member.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.attendance_roster_snapshot_events snapshot_event
    WHERE snapshot_event.person_id = p_person_id
       OR snapshot_event."before" ->> 'person_id' = p_person_id::text
       OR snapshot_event."after" ->> 'person_id' = p_person_id::text
  )
  OR EXISTS (
    SELECT 1 FROM public.regrouping_plan_assignments assignment
    WHERE assignment.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.regrouping_plan_groups plan_group
    WHERE plan_group.leader_person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.person_department_lifecycle_events lifecycle
    WHERE lifecycle.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM private.person_church_transfer_events transfer_event
    WHERE transfer_event.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.department_transfer_members transfer_member
    WHERE transfer_member.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.personal_devotions devotion
    WHERE devotion.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM private.account_erasure_jobs erasure_job
    WHERE erasure_job.person_id = p_person_id
  )
);
$function$;
REVOKE ALL ON FUNCTION private.person_has_direct_reference(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

DO $function$
DECLARE
  v_cleanup_owner name;
BEGIN
  SELECT pg_get_userbyid(proc.proowner)
  INTO v_cleanup_owner
  FROM pg_proc proc
  WHERE proc.oid = 'public.cleanup_empty_profile_person()'::regprocedure;

  IF v_cleanup_owner IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42704',
      MESSAGE = 'Cannot identify cleanup trigger owner for the private helper grant.';
  END IF;

  -- SECURITY DEFINER executes the helper as the cleanup function owner. Grant
  -- only that owner the right to call it; client and service roles remain
  -- explicitly denied above.
  EXECUTE format(
    'GRANT EXECUTE ON FUNCTION private.person_has_direct_reference(uuid) TO %I',
    v_cleanup_owner
  );
END
$function$;

CREATE OR REPLACE FUNCTION public.cleanup_empty_profile_person()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  -- Preserve the existing deletion behavior and its history guard.
  IF OLD.person_id IS NOT NULL
     AND NEW.person_id IS DISTINCT FROM OLD.person_id
     AND NOT private.profile_person_has_history(OLD.person_id, OLD.id, OLD.church_id) THEN
    DELETE FROM public.people
    WHERE id = OLD.person_id
      AND primary_profile_id = OLD.id;
  END IF;

  -- A canonical relink can leave another empty people row pointing at the
  -- same profile. Clear only that reverse cache; retain the row itself.
  IF NEW.person_id IS NOT NULL
     AND NEW.church_id IS NOT NULL
     AND EXISTS (
       SELECT 1
       FROM public.people target
       WHERE target.id = NEW.person_id
         AND target.primary_profile_id = NEW.id
         AND target.church_id = NEW.church_id
     ) THEN
    UPDATE public.people stale
    SET primary_profile_id = NULL,
        updated_at = clock_timestamp()
    WHERE stale.primary_profile_id = NEW.id
      AND stale.id IS DISTINCT FROM NEW.person_id
      AND stale.church_id = NEW.church_id
      AND NOT private.person_has_direct_reference(stale.id);
  END IF;

  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.cleanup_empty_profile_person()
  FROM PUBLIC, anon, authenticated, service_role;

-- Keep only exact, same-church, one-account canonical pairs. The direct
-- reference checks below prevent this candidate from becoming a general
-- identity merge mechanism.
CREATE TEMP TABLE person_primary_account_repair_candidates
ON COMMIT DROP AS
SELECT DISTINCT
  source.id AS person_id,
  source.primary_profile_id AS old_profile_id,
  account.person_id AS canonical_person_id
FROM public.people source
JOIN public.profiles account
  ON account.id = source.primary_profile_id
JOIN public.people canonical
  ON canonical.id = account.person_id
WHERE source.primary_profile_id IS NOT NULL
  AND account.person_id IS NOT NULL
  AND account.person_id IS DISTINCT FROM source.id
  AND source.church_id IS NOT NULL
  AND account.church_id = source.church_id
  AND canonical.church_id = account.church_id
  AND canonical.primary_profile_id = account.id
  AND (
    EXISTS (
      SELECT 1
      FROM public.memberships current_membership
      WHERE current_membership.person_id = canonical.id
        AND current_membership.church_id = account.church_id
        AND current_membership.status = 'active'
        AND current_membership.starts_at <= now()
        AND (current_membership.ends_at IS NULL OR current_membership.ends_at > now())
    )
    OR EXISTS (
      SELECT 1
      FROM public.member_directory current_directory
      WHERE current_directory.person_id = canonical.id
        AND current_directory.church_id = account.church_id
        AND current_directory.is_active IS NOT FALSE
    )
  )
  AND (
    SELECT count(*)
    FROM public.profiles same_person_accounts
    WHERE same_person_accounts.person_id = account.person_id
  ) = 1
  -- Direct person references are never rewritten or removed by this candidate.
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
  -- Profile-bound records are retained, but any record that contradicts the
  -- canonical account is a manual-review case and excludes the source row.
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

ALTER TABLE person_primary_account_repair_candidates
  ADD PRIMARY KEY (person_id);

DO $function$
DECLARE
  v_candidate_count bigint;
  v_backup_insert_count bigint;
  v_update_count bigint;
BEGIN
  SELECT count(*)
  INTO v_candidate_count
  FROM person_primary_account_repair_candidates;

  INSERT INTO private.person_primary_account_repair_backup (
    person_id,
    old_profile_id,
    canonical_person_id,
    repaired_at
  )
  SELECT person_id, old_profile_id, canonical_person_id, clock_timestamp()
  FROM person_primary_account_repair_candidates;
  GET DIAGNOSTICS v_backup_insert_count = ROW_COUNT;

  IF v_backup_insert_count <> v_candidate_count THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Repair backup count does not match the fail-closed candidate set.';
  END IF;

  UPDATE public.people source
  SET primary_profile_id = NULL,
      updated_at = clock_timestamp()
  FROM person_primary_account_repair_candidates candidate
  WHERE source.id = candidate.person_id
    AND source.primary_profile_id = candidate.old_profile_id;
  GET DIAGNOSTICS v_update_count = ROW_COUNT;

  IF v_update_count <> v_candidate_count THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Repair update count does not match the backed-up candidate set.';
  END IF;

  RAISE NOTICE 'PASS: backed up and cleared % stale primary account cache rows.', v_update_count;
END
$function$;

-- A duplicate reverse pointer anywhere else must abort the candidate rather
-- than leave the new uniqueness guarantee partially installed.
DO $function$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.people
    WHERE primary_profile_id IS NOT NULL
    GROUP BY primary_profile_id
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23505',
      MESSAGE = 'Unresolved duplicate people.primary_profile_id remains.';
  END IF;
END
$function$;

DO $function$
DECLARE
  v_primary_profile_attnum smallint;
  v_existing_deferrable boolean;
  v_existing_deferred boolean;
BEGIN
  SELECT attnum
  INTO v_primary_profile_attnum
  FROM pg_attribute
  WHERE attrelid = 'public.people'::regclass
    AND attname = 'primary_profile_id'
    AND NOT attisdropped;

  IF EXISTS (
    SELECT 1
    FROM pg_constraint existing_unique
    WHERE existing_unique.conrelid = 'public.people'::regclass
      AND existing_unique.contype IN ('u', 'x')
      AND existing_unique.conkey = ARRAY[v_primary_profile_attnum]::smallint[]
      AND existing_unique.conname <> 'people_primary_profile_id_unique'
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42710',
      MESSAGE = 'A different uniqueness constraint already covers primary_profile_id.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.people'::regclass
      AND conname = 'people_primary_profile_id_unique'
  ) THEN
    ALTER TABLE public.people
      ADD CONSTRAINT people_primary_profile_id_unique
      UNIQUE (primary_profile_id)
      DEFERRABLE INITIALLY DEFERRED;
  ELSE
    SELECT condeferrable, condeferred
    INTO v_existing_deferrable, v_existing_deferred
    FROM pg_constraint
    WHERE conrelid = 'public.people'::regclass
      AND conname = 'people_primary_profile_id_unique';

    IF NOT coalesce(v_existing_deferrable, false)
       OR NOT coalesce(v_existing_deferred, false) THEN
      RAISE EXCEPTION USING ERRCODE = '23514',
        MESSAGE = 'Existing primary profile uniqueness constraint is not initially deferred.';
    END IF;
  END IF;
END
$function$;

COMMENT ON CONSTRAINT people_primary_profile_id_unique ON public.people IS
  'At most one person may reverse-point to an account profile; NULL remains allowed.';

COMMIT;
