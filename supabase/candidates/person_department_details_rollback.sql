-- Guarded rollback for person_department_details.sql.
-- The public member_directory source is unchanged by the candidate. This
-- rollback only removes the new canonical table and restores people columns
-- when no post-cutover data has been written.

\set ON_ERROR_STOP on

BEGIN;

SELECT pg_advisory_xact_lock(
  hashtextextended('groo.person_department_details.v1', 0)
);

DO $guard$
DECLARE
  v_meta record;
BEGIN
  IF to_regclass('private.person_department_details_migration_meta') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person detail migration metadata is missing; rollback is unsafe.';
  END IF;

  SELECT *
  INTO v_meta
  FROM private.person_department_details_migration_meta
  WHERE migration_key = 'groo.person_department_details.v1';

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person detail migration metadata key is missing; rollback is unsafe.';
  END IF;

  IF to_regclass('private.member_directory_person_details_backup') IS NULL
     OR to_regclass('private.person_department_details_people_backup') IS NULL
     OR to_regclass('private.person_department_details_seed_backup') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person detail migration backup is incomplete; rollback is unsafe.';
  END IF;

  IF to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_details is missing; rollback is unsafe.';
  END IF;
END
$guard$;

LOCK TABLE public.people, public.person_department_details
  IN SHARE ROW EXCLUSIVE MODE;

-- The table was client-write protected by the candidate. Still compare it to
-- its private seed so a later privileged/RPC edit is never silently lost.
DO $verify_details$
DECLARE
  v_seed_count bigint;
  v_current_count bigint;
BEGIN
  SELECT count(*) INTO v_seed_count
  FROM private.person_department_details_seed_backup;
  SELECT count(*) INTO v_current_count
  FROM public.person_department_details;

  IF v_seed_count <> v_current_count THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = format(
        'rollback blocked: person detail row count changed (seed=%s current=%s).',
        v_seed_count,
        v_current_count
      );
  END IF;

  IF EXISTS (
    (
      SELECT
        person_id,
        department_id,
        family_name,
        spouse_name,
        children_info,
        notes,
        created_at
      FROM public.person_department_details
      EXCEPT
      SELECT
        person_id,
        department_id,
        family_name,
        spouse_name,
        children_info,
        notes,
        created_at
      FROM private.person_department_details_seed_backup
    )
    UNION ALL
    (
      SELECT
        person_id,
        department_id,
        family_name,
        spouse_name,
        children_info,
        notes,
        created_at
      FROM private.person_department_details_seed_backup
      EXCEPT
      SELECT
        person_id,
        department_id,
        family_name,
        spouse_name,
        children_info,
        notes,
        created_at
      FROM public.person_department_details
    )
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'rollback blocked: person detail values changed after migration.';
  END IF;
END
$verify_details$;

DO $verify_people$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.people AS person
    JOIN private.person_department_details_people_backup AS backup
      ON backup.person_id = person.id
    WHERE person.birth_date IS DISTINCT FROM backup.new_birth_date
       OR person.wedding_anniversary IS DISTINCT FROM backup.new_wedding_anniversary
       OR person.avatar_url IS DISTINCT FROM backup.new_avatar_url
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'rollback blocked: people basic values changed after migration.';
  END IF;
END
$verify_people$;

UPDATE public.people AS person
SET
  birth_date = backup.old_birth_date,
  wedding_anniversary = backup.old_wedding_anniversary,
  avatar_url = backup.old_avatar_url,
  updated_at = clock_timestamp()
FROM private.person_department_details_people_backup AS backup
WHERE person.id = backup.person_id;

DROP TABLE public.person_department_details;

DO $drop_columns$
DECLARE
  v_meta record;
BEGIN
  SELECT *
  INTO v_meta
  FROM private.person_department_details_migration_meta
  WHERE migration_key = 'groo.person_department_details.v1';

  IF NOT v_meta.people_birth_date_was_present THEN
    ALTER TABLE public.people DROP COLUMN birth_date;
  END IF;
  IF NOT v_meta.people_wedding_anniversary_was_present THEN
    ALTER TABLE public.people DROP COLUMN wedding_anniversary;
  END IF;
  IF NOT v_meta.people_avatar_url_was_present THEN
    ALTER TABLE public.people DROP COLUMN avatar_url;
  END IF;
END
$drop_columns$;

-- Keep all private evidence for a later reapply/recovery decision. It is
-- intentionally not exposed to client roles.
DO $$ BEGIN RAISE NOTICE 'PASS: rolled back person_department_details and retained private migration evidence.'; END $$;

COMMIT;
