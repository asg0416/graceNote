-- Isolated/local candidate only.
--
-- Transfer one canonical person to a different church. The operation closes
-- the source church's open membership periods, creates one new destination
-- period, keeps the person id and historical records, and starts an empty
-- destination department detail row. It deliberately has no dependency on a
-- directory-shaped projection.

\set ON_ERROR_STOP on

BEGIN;
SET LOCAL check_function_bodies = off;

DO $preflight$
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.departments') IS NULL
     OR to_regclass('public.groups') IS NULL
     OR to_regclass('public.person_department_details') IS NULL
     OR to_regclass('public.account_admin_scopes') IS NULL
     OR to_regclass('private.person_church_transfer_events') IS NULL
     OR to_regclass('public.regrouping_seasons') IS NULL
     OR to_regclass('public.regrouping_plan_assignments') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical church-transfer tables are required.';
  END IF;

  IF to_regprocedure('private.canonical_current_person_church(uuid)') IS NULL
     OR to_regprocedure('public.check_is_master()') IS NULL
     OR to_regprocedure('public.phase3_week_start(date)') IS NULL
     OR to_regprocedure('public.sync_membership_to_current_season(uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical church, authority, week, and season helpers are required.';
  END IF;

  IF to_regprocedure(
       'public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text)'
     ) IS NOT NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42710',
      MESSAGE = 'The canonical church-transfer RPC is already installed.';
  END IF;
END
$preflight$;

CREATE FUNCTION public.transfer_person_to_church_canonical(
  p_person_id uuid,
  p_destination_church_id uuid,
  p_destination_department_id uuid,
  p_destination_group_id uuid DEFAULT NULL::uuid,
  p_reason text DEFAULT NULL::text
)
RETURNS TABLE(
  membership_id uuid,
  person_id uuid,
  church_id uuid,
  department_id uuid,
  group_id uuid,
  role text,
  status text,
  starts_at timestamptz,
  ends_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_person public.people%ROWTYPE;
  v_profile public.profiles%ROWTYPE;
  v_destination_department public.departments%ROWTYPE;
  v_destination_group public.groups%ROWTYPE;
  v_new_membership public.memberships%ROWTYPE;
  v_source_church uuid;
  v_current_churches uuid[];
  v_profile_count bigint := 0;
  v_current_week date;
  v_now timestamptz := clock_timestamp();
  v_reason text;
  v_is_service boolean := coalesce(auth.role(), '') = 'service_role';
  v_is_master boolean := false;
BEGIN
  IF p_person_id IS NULL
     OR p_destination_church_id IS NULL
     OR p_destination_department_id IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Person, destination church, and destination department are required.';
  END IF;

  v_reason := nullif(btrim(p_reason), '');
  IF v_reason IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'A transfer reason is required.';
  END IF;
  IF char_length(v_reason) > 500 THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'The transfer reason must be 500 characters or fewer.';
  END IF;

  IF NOT v_is_service THEN
    IF auth.uid() IS NULL THEN
      RAISE EXCEPTION USING
        ERRCODE = '42501',
        MESSAGE = 'Authentication required.';
    END IF;
    v_is_master := coalesce(public.check_is_master(), false);
    IF NOT v_is_master THEN
      RAISE EXCEPTION USING
        ERRCODE = '42501',
        MESSAGE = 'Only the platform administrator can transfer a person between churches.';
    END IF;
  END IF;

  v_current_week := public.phase3_week_start(
    (v_now AT TIME ZONE 'Asia/Seoul')::date
  );

  SELECT p.*
  INTO v_person
  FROM public.people AS p
  WHERE p.id = p_person_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Person not found.';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(format('person-church-transfer:%s', p_person_id), 0)
  );

  -- Lock every canonical period before resolving the source or checking an
  -- overlapping destination. This serializes transfers and preserves the
  -- single-current-church invariant under concurrent writers.
  PERFORM 1
  FROM public.memberships AS m
  WHERE m.person_id = p_person_id
  ORDER BY m.id
  FOR UPDATE;

  v_source_church := private.canonical_current_person_church(p_person_id);
  IF v_source_church IS NULL THEN
    -- The people church is a repairable cache. If it is NULL or stale, an
    -- unambiguous active canonical period is still sufficient; multiple
    -- current churches remain fail-closed.
    SELECT CASE
      WHEN count(*) = 1
        THEN (array_agg(current_memberships.church_id ORDER BY current_memberships.church_id))[1]
      ELSE NULL
    END
    INTO v_source_church
    FROM (
      SELECT DISTINCT m.church_id
      FROM public.memberships AS m
      WHERE m.person_id = p_person_id
        AND m.status = 'active'
        AND (m.ends_at IS NULL OR m.ends_at > v_now)
        AND m.church_id IS NOT NULL
    ) AS current_memberships;
  END IF;

  IF v_source_church IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Resolve the person''s current church before transferring.';
  END IF;
  IF v_source_church = p_destination_church_id THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'The person already belongs to the destination church.';
  END IF;

  SELECT d.*
  INTO v_destination_department
  FROM public.departments AS d
  WHERE d.id = p_destination_department_id
    AND d.church_id = p_destination_church_id
    AND d.is_active = true
    AND (
      d.ended_at IS NULL
      OR d.ended_at > v_now
    )
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Destination department is not active in the destination church.';
  END IF;

  IF p_destination_group_id IS NOT NULL THEN
    SELECT g.*
    INTO v_destination_group
    FROM public.groups AS g
    WHERE g.id = p_destination_group_id
      AND g.church_id = p_destination_church_id
      AND g.department_id = p_destination_department_id
      AND g.is_active = true
      AND (
        g.active_from IS NULL
        OR g.active_from <= (v_now AT TIME ZONE 'Asia/Seoul')::date
      )
      AND (
        g.ended_at IS NULL
        OR g.ended_at > v_now
      )
    FOR SHARE;

    IF NOT FOUND THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Destination group is not active in the destination department.';
    END IF;
  END IF;

  SELECT count(*)
  INTO v_profile_count
  FROM public.profiles AS profile
  WHERE profile.person_id = p_person_id
     OR profile.id = v_person.primary_profile_id;

  IF v_profile_count > 1 THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Resolve multiple linked accounts before transferring.';
  END IF;

  SELECT profile.*
  INTO v_profile
  FROM public.profiles AS profile
  WHERE profile.person_id = p_person_id
     OR profile.id = v_person.primary_profile_id
  ORDER BY (profile.person_id = p_person_id) DESC, profile.id
  LIMIT 1
  FOR UPDATE;

  IF v_profile.id IS NOT NULL
     AND v_profile.person_id IS NOT NULL
     AND v_profile.person_id IS DISTINCT FROM p_person_id THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Conflicting canonical account link.';
  END IF;

  IF v_profile.id IS NOT NULL THEN
    IF coalesce(v_profile.is_master, false)
       OR v_profile.admin_status = 'approved' THEN
      RAISE EXCEPTION USING
        ERRCODE = '42501',
        MESSAGE = 'Revoke church administrator authority before transferring this account.';
    END IF;

    PERFORM 1
    FROM public.account_admin_scopes AS scope
    WHERE scope.account_id = v_profile.id
      AND scope.status = 'active'
      AND (scope.ends_at IS NULL OR scope.ends_at > v_now)
    ORDER BY scope.id
    FOR UPDATE;

    IF FOUND THEN
      RAISE EXCEPTION USING
        ERRCODE = '42501',
        MESSAGE = 'Revoke church administrator authority before transferring this account.';
    END IF;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.regrouping_plan_assignments AS assignment
    JOIN public.regrouping_seasons AS season
      ON season.id = assignment.season_id
    WHERE assignment.person_id = p_person_id
      AND season.church_id = v_source_church
      AND coalesce(assignment.change_type, '') <> 'removed'
      AND coalesce(
        assignment.starts_week_date,
        season.effective_week_date
      ) > v_current_week
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Remove future source-church season assignments before transferring.';
  END IF;

  -- A historical period in another church is valid. A period that reaches the
  -- transfer instant would violate the canonical one-church exclusion and is
  -- rejected instead of being silently rewritten.
  IF EXISTS (
    SELECT 1
    FROM public.memberships AS m
    WHERE m.person_id = p_person_id
      AND m.church_id <> v_source_church
      AND tstzrange(
        m.starts_at,
        coalesce(m.ends_at, 'infinity'::timestamptz),
        '[)'
      ) && tstzrange(v_now, 'infinity'::timestamptz, '[)')
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'A different church membership period overlaps the transfer.';
  END IF;

  -- Close every source period that reaches the transfer instant. Future rows
  -- become zero-length ended history at their own start; this preserves the
  -- row and avoids carrying a future source period into the new church.
  UPDATE public.memberships AS m
  SET status = 'ended',
      ends_at = CASE
        WHEN m.starts_at > v_now THEN m.starts_at
        ELSE v_now
      END,
      updated_at = v_now
  WHERE m.person_id = p_person_id
    AND m.church_id = v_source_church
    AND (m.ends_at IS NULL OR m.ends_at > v_now);

  -- End current source-season roster periods before synchronizing the new
  -- destination membership. A same-week assignment is retained as removed
  -- history; an older assignment ends on the preceding Sunday.
  UPDATE public.regrouping_plan_assignments AS assignment
  SET ends_week_date = CASE
        WHEN coalesce(assignment.starts_week_date, season.effective_week_date) < v_current_week
          THEN v_current_week - 7
        ELSE v_current_week
      END,
      change_type = CASE
        WHEN coalesce(assignment.starts_week_date, season.effective_week_date) = v_current_week
          THEN 'removed'
        ELSE coalesce(assignment.change_type, 'period')
      END,
      updated_at = v_now
  FROM public.regrouping_seasons AS season
  WHERE season.id = assignment.season_id
    AND assignment.person_id = p_person_id
    AND season.church_id = v_source_church
    AND coalesce(assignment.change_type, '') <> 'removed'
    AND coalesce(assignment.starts_week_date, season.effective_week_date) <= v_current_week
    AND (assignment.ends_week_date IS NULL OR assignment.ends_week_date >= v_current_week);

  UPDATE public.people AS person
  SET church_id = p_destination_church_id,
      updated_at = v_now
  WHERE person.id = p_person_id;

  -- Department-owned details are scoped by the destination department. Never
  -- copy the source department's family or management fields.
  INSERT INTO public.person_department_details (person_id, department_id)
  VALUES (p_person_id, p_destination_department_id)
  ON CONFLICT ON CONSTRAINT person_department_details_pkey DO NOTHING;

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
    p_person_id,
    p_destination_church_id,
    p_destination_department_id,
    p_destination_group_id,
    'member',
    'active',
    v_now,
    NULL,
    NULL
  )
  RETURNING * INTO v_new_membership;

  PERFORM public.sync_membership_to_current_season(v_new_membership.id);

  IF v_profile.id IS NOT NULL THEN
    -- Keep the account linked to the same person while moving its current
    -- church context. Old department-local profile fields are cleared; the
    -- person-level name, phone, avatar, and birthday remain canonical.
    UPDATE public.profiles
    SET person_id = p_person_id,
        church_id = p_destination_church_id,
        department_id = p_destination_department_id,
        role = 'member',
        admin_status = NULL,
        family_id = NULL,
        spouse_id = NULL,
        notes = NULL,
        children_info = NULL,
        wedding_anniversary = NULL
    WHERE id = v_profile.id;
  END IF;

  INSERT INTO private.person_church_transfer_events (
    person_id,
    from_church_id,
    to_church_id,
    actor_id,
    reason
  )
  VALUES (
    p_person_id,
    v_source_church,
    p_destination_church_id,
    auth.uid(),
    v_reason
  );

  RETURN QUERY
  SELECT
    v_new_membership.id,
    v_new_membership.person_id,
    v_new_membership.church_id,
    v_new_membership.department_id,
    v_new_membership.group_id,
    v_new_membership.role,
    v_new_membership.status,
    v_new_membership.starts_at,
    v_new_membership.ends_at;
END;
$function$;

ALTER FUNCTION public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text)
  OWNER TO postgres;
COMMENT ON FUNCTION public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text) IS
  'Canonical person church transfer v1: closes source periods, inserts a new destination membership, preserves history, and synchronizes the current season.';

REVOKE ALL ON FUNCTION public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text)
  TO authenticated, service_role;

COMMIT;
