-- Replace the member_directory projection sync with a canonical memberships
-- writer.  The directory row remains a legacy projection; memberships owns
-- the person/period/role/status history.
--
-- Apply after the canonical person/membership schema and before retiring the
-- legacy member_directory -> group_members triggers.  This candidate is
-- intentionally additive: it does not alter or delete group_members rows.

BEGIN;

SET LOCAL check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.phase2_sync_member_directory()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_person_id uuid;
  v_group_id uuid;
  v_group_name text;
  v_role text;
  v_status text;
  v_now timestamptz := clock_timestamp();
  v_initial_start timestamptz;
  v_new_start timestamptz;
  v_new_end timestamptz;
  v_target_id uuid;
  v_target_starts_at timestamptz;
  v_has_prior boolean := false;
BEGIN
  IF NEW.church_id IS NULL THEN
    RETURN NEW;
  END IF;

  v_group_name := NULLIF(BTRIM(NEW.group_name), '');
  -- The old inactive-assignment guard clears NEW.group_name before this
  -- AFTER trigger runs.  Keep the old group as the canonical close target so
  -- an archive records the real group period instead of an unassigned one.
  IF TG_OP = 'UPDATE'
     AND NEW.is_active = false
     AND v_group_name IS NULL
     AND NULLIF(BTRIM(OLD.group_name), '') IS NOT NULL
  THEN
    v_group_name := NULLIF(BTRIM(OLD.group_name), '');
  END IF;
  v_role := CASE WHEN NEW.role_in_group = 'leader' THEN 'leader' ELSE 'member' END;
  v_status := CASE WHEN COALESCE(NEW.is_active, true) THEN 'active' ELSE 'inactive' END;
  v_initial_start := COALESCE(NEW.joined_at, NEW.created_at, v_now);

  -- A directory contact edit does not change an affiliation period.  Returning
  -- before the canonical person writer is also required for an inactive row:
  -- after deactivation the editor may no longer have management scope, while
  -- no identity validation is needed when person/profile links are unchanged.
  IF TG_OP = 'UPDATE'
     AND OLD.church_id IS NOT DISTINCT FROM NEW.church_id
     AND OLD.department_id IS NOT DISTINCT FROM NEW.department_id
     AND NULLIF(BTRIM(OLD.group_name), '') IS NOT DISTINCT FROM v_group_name
     AND COALESCE(NULLIF(BTRIM(OLD.role_in_group), ''), 'member')
         IS NOT DISTINCT FROM COALESCE(NULLIF(BTRIM(NEW.role_in_group), ''), 'member')
     AND OLD.is_active IS NOT DISTINCT FROM NEW.is_active
     AND OLD.person_id IS NOT DISTINCT FROM NEW.person_id
     AND OLD.profile_id IS NOT DISTINCT FROM NEW.profile_id
     AND OLD.joined_at IS NOT DISTINCT FROM NEW.joined_at
      AND OLD.left_at IS NOT DISTINCT FROM NEW.left_at
     AND NEW.person_id IS NOT NULL
  THEN
    RETURN NEW;
  END IF;

  -- Identity changes still go through the canonical validator.  Ordinary
  -- affiliation/lifecycle changes with an existing person keep the same
  -- canonical person without re-running a scope-sensitive identity write.
  IF TG_OP = 'UPDATE'
     AND NEW.church_id IS NOT DISTINCT FROM OLD.church_id
     AND NEW.person_id IS NOT DISTINCT FROM OLD.person_id
     AND NEW.profile_id IS NOT DISTINCT FROM OLD.profile_id
     AND NEW.person_id IS NOT NULL
  THEN
    v_person_id := NEW.person_id;
  ELSE
    v_person_id := public.phase2_upsert_person(
      NEW.church_id,
      NEW.person_id,
      NEW.profile_id,
      NEW.id,
      NEW.full_name,
      NEW.phone
    );
  END IF;
  IF v_person_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT g.id
  INTO v_group_id
  FROM public.groups AS g
  WHERE g.church_id = NEW.church_id
    AND g.department_id IS NOT DISTINCT FROM NEW.department_id
    AND g.name IS NOT DISTINCT FROM v_group_name
  ORDER BY g.is_active DESC NULLS LAST, g.created_at DESC NULLS LAST, g.id
  LIMIT 1;

  SELECT EXISTS (
    SELECT 1
    FROM public.memberships AS m
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.person_id = v_person_id
      AND m.church_id = NEW.church_id
  )
  INTO v_has_prior;

  -- Reuse only a currently valid active period for this exact directory,
  -- person, church, department, and group.  Ended/inactive rows are never
  -- reactivated, so their period and status remain audit history.
  SELECT m.id, m.starts_at
  INTO v_target_id, v_target_starts_at
  FROM public.memberships AS m
  WHERE m.legacy_member_directory_id = NEW.id
    AND m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.department_id IS NOT DISTINCT FROM NEW.department_id
    AND m.group_id IS NOT DISTINCT FROM v_group_id
    AND m.status = 'active'
    AND m.starts_at <= v_now
    AND (m.ends_at IS NULL OR m.ends_at >= v_now)
  ORDER BY m.starts_at DESC, m.updated_at DESC, m.id
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    -- A directory can have stale active aliases from an earlier move.  End
    -- those periods without changing their original starts_at.
    UPDATE public.memberships AS m
    SET status = 'ended',
        ends_at = GREATEST(
          m.starts_at,
          LEAST(
            COALESCE(m.ends_at, NEW.left_at, v_now),
            COALESCE(NEW.left_at, v_now)
          )
        ),
        updated_at = v_now
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.person_id = v_person_id
      AND m.church_id = NEW.church_id
      AND m.id <> v_target_id
      AND m.status = 'active'
      AND NOT (
        m.department_id IS NOT DISTINCT FROM NEW.department_id
        AND m.group_id IS NOT DISTINCT FROM v_group_id
      );

    -- Clear only the directory-only alias on superseded rows.  A row that
    -- still references a legacy group row keeps both legacy references.
    UPDATE public.memberships AS m
    SET legacy_member_directory_id = NULL
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.person_id = v_person_id
      AND m.church_id = NEW.church_id
      AND m.id <> v_target_id
      AND m.legacy_group_member_id IS NULL;

    UPDATE public.memberships AS m
    SET role = v_role,
        status = v_status,
        ends_at = CASE
          WHEN v_status = 'active' THEN m.ends_at
          ELSE GREATEST(
            m.starts_at,
            LEAST(
              COALESCE(m.ends_at, NEW.left_at, v_now),
              COALESCE(NEW.left_at, v_now)
            )
          )
        END,
        updated_at = v_now
    WHERE m.id = v_target_id;

    RETURN NEW;
  END IF;

  -- A canonical membership may have been created before its directory
  -- projection (canonical_person_creation).  If it is active and detached
  -- from a directory, attach this directory while preserving its ID/start.
  SELECT m.id, m.starts_at
  INTO v_target_id, v_target_starts_at
  FROM public.memberships AS m
  WHERE m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.department_id IS NOT DISTINCT FROM NEW.department_id
    AND m.group_id IS NOT DISTINCT FROM v_group_id
    AND m.legacy_member_directory_id IS NULL
    AND m.status = 'active'
    AND m.starts_at <= v_now
    AND (m.ends_at IS NULL OR m.ends_at >= v_now)
  ORDER BY m.starts_at DESC, m.updated_at DESC, m.id
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    UPDATE public.memberships AS m
    SET status = 'ended',
        ends_at = GREATEST(
          m.starts_at,
          LEAST(
            COALESCE(m.ends_at, NEW.left_at, v_now),
            COALESCE(NEW.left_at, v_now)
          )
        ),
        updated_at = v_now
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.person_id = v_person_id
      AND m.church_id = NEW.church_id
      AND m.id <> v_target_id
      AND m.status = 'active'
      AND NOT (
        m.department_id IS NOT DISTINCT FROM NEW.department_id
        AND m.group_id IS NOT DISTINCT FROM v_group_id
      );

    UPDATE public.memberships AS m
    SET legacy_member_directory_id = NULL
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.person_id = v_person_id
      AND m.church_id = NEW.church_id
      AND m.id <> v_target_id
      AND m.legacy_group_member_id IS NULL;

    UPDATE public.memberships AS m
    SET role = v_role,
        status = v_status,
        legacy_member_directory_id = NEW.id,
        ends_at = CASE
          WHEN v_status = 'active' THEN m.ends_at
          ELSE GREATEST(
            m.starts_at,
            LEAST(
              COALESCE(m.ends_at, NEW.left_at, v_now),
              COALESCE(NEW.left_at, v_now)
            )
          )
        END,
        updated_at = v_now
    WHERE m.id = v_target_id;

    RETURN NEW;
  END IF;

  -- Close an old active period for this directory, including a period whose
  -- group/department changed or whose previous end boundary has passed.  Do
  -- this before clearing the alias so unrelated memberships for the person
  -- cannot be mistaken for the directory's old period.
  UPDATE public.memberships AS m
  SET status = 'ended',
      ends_at = GREATEST(
        m.starts_at,
        LEAST(
          COALESCE(m.ends_at, NEW.left_at, v_now),
          COALESCE(NEW.left_at, v_now)
        )
      ),
      updated_at = v_now
  WHERE m.legacy_member_directory_id = NEW.id
    AND m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.status = 'active';

  -- Before creating a new period, release the partial directory-only unique
  -- key on old periods.  This mutates only the compatibility pointer; person,
  -- group, role, status, starts_at, and ends_at stay intact for history.
  UPDATE public.memberships AS m
  SET legacy_member_directory_id = NULL
  WHERE m.legacy_member_directory_id = NEW.id
    AND m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.legacy_group_member_id IS NULL;

  -- The active person/group uniqueness indexes can contain another directory
  -- alias.  Close that competing active period before inserting the new one.
  UPDATE public.memberships AS m
  SET status = 'ended',
      ends_at = GREATEST(
        m.starts_at,
        LEAST(
          COALESCE(m.ends_at, NEW.left_at, v_now),
          COALESCE(NEW.left_at, v_now)
        )
      ),
      updated_at = v_now,
      legacy_member_directory_id = CASE
        WHEN m.legacy_group_member_id IS NULL THEN NULL
        ELSE m.legacy_member_directory_id
      END
  WHERE m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.department_id IS NOT DISTINCT FROM NEW.department_id
    AND m.group_id IS NOT DISTINCT FROM v_group_id
    AND m.status = 'active';

  -- A prior period means this is a move or reactivation; start a fresh period
  -- at the transition time.  A first inactive row may retain its supplied
  -- joined_at, but its end must still satisfy memberships' period check.
  v_new_start := CASE
    WHEN v_has_prior THEN v_now
    WHEN v_status = 'inactive' THEN LEAST(v_initial_start, COALESCE(NEW.left_at, v_now))
    ELSE v_initial_start
  END;
  v_new_end := CASE
    WHEN v_status = 'active' THEN NULL
    ELSE GREATEST(v_new_start, COALESCE(NEW.left_at, v_now))
  END;

  INSERT INTO public.memberships (
    person_id,
    church_id,
    department_id,
    group_id,
    role,
    status,
    starts_at,
    ends_at,
    legacy_member_directory_id
  )
  VALUES (
    v_person_id,
    NEW.church_id,
    NEW.department_id,
    v_group_id,
    v_role,
    v_status,
    v_new_start,
    v_new_end,
    NEW.id
  );

  RETURN NEW;
END;
$function$;

-- These historical triggers write group_members from the directory.  Remove
-- only the trigger edges; the compatibility function/table and existing rows
-- remain available for the separate retirement/lifecycle candidate.
DROP TRIGGER IF EXISTS on_directory_group_change ON public.member_directory;
DROP TRIGGER IF EXISTS on_member_directory_membership_sync ON public.member_directory;

COMMIT;
