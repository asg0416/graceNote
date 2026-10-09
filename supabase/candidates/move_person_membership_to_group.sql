-- Isolated/local candidate only.
--
-- Move a canonical membership to another group in the same church.  A target
-- group may be in another department when both department scopes are held;
-- NULL means an unassigned roster and may name an explicit target department.
-- The source period is closed and a new membership period is inserted.  The
-- source row, person identity, and record snapshots are never rewritten. This
-- is intentionally separate from the retired directory-shaped move RPC.

\set ON_ERROR_STOP on

BEGIN;
SET LOCAL check_function_bodies = off;

DO $preflight$
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.groups') IS NULL
     OR to_regclass('public.departments') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical people, memberships, groups, and departments are required.';
  END IF;

  IF to_regprocedure('public.phase3_week_start(date)') IS NULL
     OR to_regprocedure('public.check_is_master()') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL
     OR to_regprocedure('private.canonical_current_person_church(uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical week, authority, and current-church helpers are required.';
  END IF;

  IF to_regclass('public.memberships_active_person_group_unique') IS NULL
     OR to_regclass('public.memberships_active_person_unassigned_unique') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'The active canonical membership uniqueness guard is required.';
  END IF;

  IF to_regclass('public.regrouping_seasons') IS NULL
     OR to_regclass('public.regrouping_plan_groups') IS NULL
     OR to_regclass('public.regrouping_plan_assignments') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Regrouping season tables are required for assignment synchronization.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'regrouping_plan_groups'
      AND column_name IN ('starts_week_date', 'ends_week_date', 'plan_status')
    GROUP BY table_schema, table_name
    HAVING count(*) = 3
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'regrouping_plan_assignments'
      AND column_name IN (
        'starts_week_date', 'ends_week_date', 'change_type',
        'previous_source_group_id', 'previous_group_name'
      )
    GROUP BY table_schema, table_name
    HAVING count(*) = 5
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Regrouping period and change metadata columns are required.';
  END IF;

  IF to_regprocedure('public.move_person_membership_to_group(uuid,uuid,date,uuid)') IS NOT NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42710',
      MESSAGE = 'move_person_membership_to_group already exists; inspect before applying this candidate.';
  END IF;

  -- The local v2 candidate used a three-argument signature. Retire that exact
  -- predecessor before installing the four-argument contract so PostgreSQL
  -- cannot resolve calls to a stale overload. A different installed function
  -- must be reviewed instead of being silently replaced.
  IF to_regprocedure('public.move_person_membership_to_group(uuid,uuid,date)') IS NOT NULL
     AND obj_description(
       to_regprocedure('public.move_person_membership_to_group(uuid,uuid,date)')::oid,
       'pg_proc'
     ) IS DISTINCT FROM
       'Canonical person membership move v2: same-church period split, cross-department scope, unassigned transitions, and explicit season synchronization.' THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'An unrecognized three-argument move RPC is installed; inspect before replacing it.';
  END IF;
END
$preflight$;

DROP FUNCTION IF EXISTS public.move_person_membership_to_group(uuid,uuid,date);

CREATE FUNCTION public.move_person_membership_to_group(
  p_membership_id uuid,
  p_target_group_id uuid,
  p_effective_week_date date,
  p_target_department_id uuid DEFAULT NULL::uuid
)
RETURNS TABLE(
  membership_id uuid,
  person_id uuid,
  church_id uuid,
  department_id uuid,
  group_id uuid,
  starts_at timestamptz,
  ends_at timestamptz,
  legacy_member_directory_id uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_source public.memberships%ROWTYPE;
  v_source_group public.groups%ROWTYPE;
  v_target_group public.groups%ROWTYPE;
  v_source_department public.departments%ROWTYPE;
  v_target_department public.departments%ROWTYPE;
  v_person public.people%ROWTYPE;
  v_target_membership public.memberships%ROWTYPE;
  v_existing_target public.memberships%ROWTYPE;
  v_source_season public.regrouping_seasons%ROWTYPE;
  v_target_season public.regrouping_seasons%ROWTYPE;
  v_source_plan_group public.regrouping_plan_groups%ROWTYPE;
  v_target_plan_group public.regrouping_plan_groups%ROWTYPE;
  v_source_assignment public.regrouping_plan_assignments%ROWTYPE;
  v_target_assignment public.regrouping_plan_assignments%ROWTYPE;
  v_effective_week date;
  v_effective_start timestamptz;
  v_next_week_start timestamptz;
  v_source_end timestamptz;
  v_target_assignment_end date;
  v_source_assignment_start date;
  v_source_assignment_end date;
  v_source_group_name text;
  v_assignment_role text;
  v_next_sort_order integer;
  v_target_department_id uuid;
  v_target_legacy_member_directory_id uuid;
  v_same_department boolean;
  v_source_department_manageable boolean := false;
  v_target_department_manageable boolean := false;
  v_source_assignment_reused boolean := false;
  v_is_service boolean := coalesce(auth.role(), '') = 'service_role';
  v_is_master boolean := false;
  v_current_church uuid;
BEGIN
  IF p_membership_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'membership_id is required.';
  END IF;
  v_effective_week := public.phase3_week_start(
    coalesce(p_effective_week_date, (now() AT TIME ZONE 'Asia/Seoul')::date)
  );
  v_effective_start := v_effective_week::timestamp AT TIME ZONE 'Asia/Seoul';
  v_next_week_start := (v_effective_week + 7)::timestamp AT TIME ZONE 'Asia/Seoul';

  SELECT m.*
  INTO v_source
  FROM public.memberships AS m
  WHERE m.id = p_membership_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Source membership does not exist.';
  END IF;
  IF v_source.person_id IS NULL
     OR v_source.church_id IS NULL
     OR v_source.department_id IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'A canonical source membership with person, church, and department is required.';
  END IF;
  SELECT d.*
  INTO v_source_department
  FROM public.departments AS d
  WHERE d.id = v_source.department_id
    AND d.church_id = v_source.church_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Source membership department does not belong to its church.';
  END IF;

  IF v_source.group_id IS NOT NULL THEN
    SELECT g.*
    INTO v_source_group
    FROM public.groups AS g
    WHERE g.id = v_source.group_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Source group does not exist.';
    END IF;
    IF v_source_group.church_id IS DISTINCT FROM v_source.church_id
       OR v_source_group.department_id IS DISTINCT FROM v_source.department_id THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Source membership and group church or department do not match.';
    END IF;
  END IF;

  SELECT p.*
  INTO v_person
  FROM public.people AS p
  WHERE p.id = v_source.person_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Source person does not exist.';
  END IF;
  -- A canonical person with ended history only may still be restored through
  -- a separate lifecycle workflow.  A move requires the source affiliation's
  -- current church to remain unambiguous.
  v_current_church := private.canonical_current_person_church(v_source.person_id);
  IF v_current_church IS NULL THEN
    -- The people church column is a repairable cache.  When it conflicts with
    -- the resolver, derive the church only from the unambiguous active
    -- canonical memberships; two active churches remain fail-closed.
    SELECT CASE
      WHEN count(*) = 1
        THEN (array_agg(current_memberships.church_id ORDER BY current_memberships.church_id))[1]
      ELSE NULL
    END
    INTO v_current_church
    FROM (
      SELECT DISTINCT m.church_id
      FROM public.memberships AS m
      WHERE m.person_id = v_source.person_id
        AND m.status = 'active'
        AND (m.ends_at IS NULL OR m.ends_at > now())
        AND m.church_id IS NOT NULL
    ) AS current_memberships;
  END IF;
  IF v_current_church IS DISTINCT FROM v_source.church_id THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Person has an ambiguous or different current church.';
  END IF;

  -- This lock serializes moves for one person in one church.  A church-wide
  -- lock is needed because a target group may cross departments, while the
  -- source/other memberships remain separate rows.
  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      format(
        'person-group-move:%s:%s',
        v_source.person_id,
        v_source.church_id
      ),
      0
    )
  );

  IF p_target_group_id IS NULL THEN
    -- NULL is an explicit request for an unassigned roster.  An omitted
    -- target department stays in the source department; a supplied one is a
    -- same-church department move and is never inferred from a name.
    v_target_department_id := coalesce(p_target_department_id, v_source.department_id);
  ELSE
    SELECT g.*
    INTO v_target_group
    FROM public.groups AS g
    WHERE g.id = p_target_group_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Target group does not exist.';
    END IF;
    IF v_target_group.church_id IS DISTINCT FROM v_source.church_id THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Source and target groups must belong to the same church.';
    END IF;
    IF p_target_department_id IS NOT NULL
       AND p_target_department_id IS DISTINCT FROM v_target_group.department_id THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'The explicit target department does not match the target group.';
    END IF;
    IF v_target_group.department_id IS NULL
       OR NOT EXISTS (
         SELECT 1
         FROM public.departments AS d
         WHERE d.id = v_target_group.department_id
           AND d.church_id = v_source.church_id
       ) THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Target group department does not belong to its church.';
    END IF;
    IF coalesce(v_target_group.is_active, true) IS FALSE THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Target group is inactive.';
    END IF;
    IF v_target_group.active_from IS NOT NULL
       AND public.phase3_week_start(v_target_group.active_from) > v_effective_week THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Target group is not active for the effective week.';
    END IF;
    IF v_target_group.ended_at IS NOT NULL
       AND (v_target_group.ended_at AT TIME ZONE 'Asia/Seoul')::date < v_effective_week THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Target group ended before the effective week.';
    END IF;
    v_target_department_id := v_target_group.department_id;
  END IF;

  SELECT d.*
  INTO v_target_department
  FROM public.departments AS d
  WHERE d.id = v_target_department_id
    AND d.church_id = v_source.church_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Target department does not belong to the source church.';
  END IF;
  IF coalesce(v_target_department.is_active, true) IS FALSE
     OR (
       v_target_department.ended_at IS NOT NULL
       AND (v_target_department.ended_at AT TIME ZONE 'Asia/Seoul')::date < v_effective_week
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Target department is not active for the effective week.';
  END IF;

  v_same_department := v_target_department_id = v_source.department_id;
  v_target_legacy_member_directory_id := CASE
    WHEN v_same_department THEN v_source.legacy_member_directory_id
    ELSE NULL
  END;

  IF NOT v_is_service THEN
    IF auth.uid() IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required.';
    END IF;
    v_is_master := coalesce(public.check_is_master(), false);
    IF NOT v_is_master THEN
      v_source_department_manageable := coalesce(
        public.can_manage_department(v_source.church_id, v_source.department_id),
        false
      );
      IF NOT v_source_department_manageable THEN
        RAISE EXCEPTION USING
          ERRCODE = '42501',
          MESSAGE = 'A master or approved source department administrator is required.';
      END IF;
      IF NOT v_same_department THEN
        v_target_department_manageable := coalesce(
          public.can_manage_department(v_source.church_id, v_target_department_id),
          false
        );
        IF NOT v_target_department_manageable THEN
          RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'An approved administrator for both departments is required.';
        END IF;
      END IF;
    END IF;
  END IF;

  -- Moving to the same group is already the requested state.  Return the
  -- canonical row without changing its period or any related assignment.
  IF v_source.group_id IS NOT DISTINCT FROM p_target_group_id
     AND v_source.department_id IS NOT DISTINCT FROM v_target_department_id
     AND v_source.status = 'active'
     AND v_source.starts_at <= v_effective_start
     AND (v_source.ends_at IS NULL OR v_source.ends_at >= v_effective_start) THEN
    RETURN QUERY
    SELECT
      v_source.id,
      v_source.person_id,
      v_source.church_id,
      v_source.department_id,
      v_source.group_id,
      v_source.starts_at,
      v_source.ends_at,
      v_source.legacy_member_directory_id;
    RETURN;
  END IF;

  IF v_source.status = 'active'
     AND (
       (
         v_source.starts_at > v_effective_start
         AND v_source.starts_at >= v_next_week_start
       )
       OR (v_source.ends_at IS NOT NULL AND v_source.ends_at < v_effective_start)
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Source membership period does not cover the effective week.';
  END IF;

-- Preserve a scheduled source end on the newly-created target period.  A
-- source beginning exactly at the effective boundary gets a zero-length
-- ended period so the memberships period check remains valid.  A move whose
-- effective boundary is still in the future keeps the source row active so
-- current-roster reads continue to show it until that boundary.
  v_source_end := greatest(v_source.starts_at, v_effective_start - interval '1 second');

  SELECT m.*
  INTO v_existing_target
  FROM public.memberships AS m
  WHERE m.person_id = v_source.person_id
    AND m.church_id = v_source.church_id
    AND m.department_id = v_target_department_id
    AND m.group_id IS NOT DISTINCT FROM p_target_group_id
    AND m.status = 'active'
  ORDER BY m.starts_at DESC, m.updated_at DESC, m.id
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    -- The source id is deliberately retained in the request so a retry can
    -- prove that the target was created by this exact move.  No existing
    -- target period is overwritten merely because it has the same person.
    IF v_source.status IN ('active', 'ended')
       AND v_source.ends_at IS NOT DISTINCT FROM v_source_end
       AND v_existing_target.starts_at = v_effective_start
       AND v_existing_target.role IS NOT DISTINCT FROM v_source.role
       AND (v_existing_target.ends_at IS NULL OR v_existing_target.ends_at >= v_effective_start)
       AND v_existing_target.legacy_member_directory_id
             IS NOT DISTINCT FROM v_target_legacy_member_directory_id THEN
      RETURN QUERY
      SELECT
        v_existing_target.id,
        v_existing_target.person_id,
        v_existing_target.church_id,
        v_existing_target.department_id,
        v_existing_target.group_id,
        v_existing_target.starts_at,
        v_existing_target.ends_at,
        v_existing_target.legacy_member_directory_id;
      RETURN;
    END IF;

    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Target group already has an active membership period for this person.';
  END IF;

  IF v_source.status <> 'active' THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Source membership is not active.';
  END IF;

  UPDATE public.memberships AS m
  SET status = CASE
        WHEN v_source.starts_at <= now() AND v_source_end > now() THEN 'active'
        ELSE 'ended'
      END,
      ends_at = v_source_end,
      updated_at = now()
  WHERE m.id = v_source.id;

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
    v_source.person_id,
      v_source.church_id,
    v_target_department_id,
    p_target_group_id,
    v_source.role,
    'active',
    v_effective_start,
    v_source.ends_at,
    v_target_legacy_member_directory_id
  )
  RETURNING * INTO v_target_membership;

  -- The applied season covering the requested week is authoritative.  Read
  -- the source and target departments separately for a cross-department move;
  -- an absent target group uses the source department's unassigned roster.
  SELECT s.*
  INTO v_source_season
  FROM public.regrouping_seasons AS s
  WHERE s.church_id = v_source.church_id
    AND s.department_id = v_source.department_id
    AND s.status = 'applied'
    AND s.effective_week_date <= v_effective_week
    AND (s.end_week_date IS NULL OR s.end_week_date >= v_effective_week)
  ORDER BY s.effective_week_date DESC, s.applied_at DESC NULLS LAST, s.id
  LIMIT 1
  FOR UPDATE;

  IF v_same_department THEN
    v_target_season := v_source_season;
  ELSE
    SELECT s.*
    INTO v_target_season
    FROM public.regrouping_seasons AS s
    WHERE s.church_id = v_source.church_id
      AND s.department_id = v_target_department_id
      AND s.status = 'applied'
      AND s.effective_week_date <= v_effective_week
      AND (s.end_week_date IS NULL OR s.end_week_date >= v_effective_week)
    ORDER BY s.effective_week_date DESC, s.applied_at DESC NULLS LAST, s.id
    LIMIT 1
    FOR UPDATE;
  END IF;

  v_source_group_name := coalesce(v_source_group.name, '미편성');
  v_assignment_role := CASE
    WHEN v_source.role IN ('leader', 'admin', 'sub_leader') THEN v_source.role
    ELSE 'member'
  END;

  -- Resolve the source assignment from its canonical membership pointer,
  -- then fall back to the exact source plan group/person.  A source with no
  -- group is represented by the season's plan_group_id IS NULL assignment.
  IF v_source_season.id IS NOT NULL THEN
    IF v_source.group_id IS NOT NULL THEN
      SELECT rpg.*
      INTO v_source_plan_group
      FROM public.regrouping_plan_groups AS rpg
      WHERE rpg.season_id = v_source_season.id
        AND rpg.source_group_id = v_source.group_id
      ORDER BY rpg.sort_order, rpg.id
      LIMIT 1
      FOR UPDATE;
    END IF;

    IF v_source_plan_group.id IS NOT NULL THEN
      SELECT rpa.*
      INTO v_source_assignment
      FROM public.regrouping_plan_assignments AS rpa
      WHERE rpa.season_id = v_source_season.id
        AND rpa.plan_group_id = v_source_plan_group.id
        AND rpa.person_id = v_source.person_id
        AND rpa.source_membership_id = v_source.id
        AND coalesce(rpa.change_type, '') <> 'removed'
        AND (rpa.ends_week_date IS NULL OR rpa.ends_week_date >= v_effective_week)
      ORDER BY rpa.sort_order, rpa.created_at, rpa.id
      LIMIT 1
      FOR UPDATE;

      IF v_source_assignment.id IS NULL THEN
        SELECT rpa.*
        INTO v_source_assignment
        FROM public.regrouping_plan_assignments AS rpa
        WHERE rpa.season_id = v_source_season.id
          AND rpa.plan_group_id = v_source_plan_group.id
          AND rpa.person_id = v_source.person_id
          AND coalesce(rpa.change_type, '') <> 'removed'
          AND (rpa.ends_week_date IS NULL OR rpa.ends_week_date >= v_effective_week)
        ORDER BY rpa.sort_order, rpa.created_at, rpa.id
        LIMIT 1
        FOR UPDATE;
      END IF;
    ELSIF v_source.group_id IS NULL THEN
      SELECT rpa.*
      INTO v_source_assignment
      FROM public.regrouping_plan_assignments AS rpa
      WHERE rpa.season_id = v_source_season.id
        AND rpa.plan_group_id IS NULL
        AND rpa.person_id = v_source.person_id
        AND coalesce(rpa.change_type, '') <> 'removed'
        AND (rpa.ends_week_date IS NULL OR rpa.ends_week_date >= v_effective_week)
      ORDER BY rpa.sort_order, rpa.created_at, rpa.id
      LIMIT 1
      FOR UPDATE;
    END IF;
  END IF;

  -- Moving to an unassigned roster ends the source season assignment and
  -- creates an explicit unassigned assignment.  A cross-department target
  -- uses the destination season; it never rewrites the source assignment as
  -- if the person had stayed in the source department.
  IF p_target_group_id IS NULL THEN
    IF NOT v_same_department THEN
      IF v_target_season.id IS NOT NULL THEN
        -- The unassigned index is one row per person and season. Reuse only
        -- a row whose prior period is closed; an overlapping current period
        -- is a data conflict and must not be overwritten.
        SELECT rpa.*
        INTO v_target_assignment
        FROM public.regrouping_plan_assignments AS rpa
        WHERE rpa.season_id = v_target_season.id
          AND rpa.plan_group_id IS NULL
          AND rpa.person_id = v_source.person_id
        ORDER BY rpa.starts_week_date DESC NULLS LAST, rpa.created_at DESC, rpa.id
        LIMIT 1
        FOR UPDATE;

        IF v_target_assignment.id IS NOT NULL
           AND coalesce(v_target_assignment.change_type, '') <> 'removed'
           AND (
             v_target_assignment.ends_week_date IS NULL
             OR v_target_assignment.ends_week_date >= v_effective_week
           ) THEN
          RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Target season already has an overlapping unassigned period.';
        END IF;

        IF v_target_assignment.id IS NOT NULL THEN
          UPDATE public.regrouping_plan_assignments
          SET change_type = 'removed',
              ends_week_date = coalesce(
                v_target_assignment.ends_week_date,
                v_effective_week - 7
              ),
              updated_at = now()
          WHERE id = v_target_assignment.id;
        END IF;

        SELECT coalesce(max(rpa.sort_order), -1) + 1
        INTO v_next_sort_order
        FROM public.regrouping_plan_assignments AS rpa
        WHERE rpa.season_id = v_target_season.id
          AND rpa.plan_group_id IS NULL;

        INSERT INTO public.regrouping_plan_assignments (
          season_id, plan_group_id, person_id, role_in_group, sort_order,
          change_type, previous_source_group_id, previous_group_name,
          source_membership_id, source_member_directory_id,
          starts_week_date, ends_week_date
        )
        VALUES (
          v_target_season.id, NULL, v_source.person_id, v_assignment_role,
          v_next_sort_order, 'moved', v_source.group_id, v_source_group_name,
          v_target_membership.id, v_target_legacy_member_directory_id,
          v_effective_week, v_target_season.end_week_date
        );
      END IF;

      -- The source assignment belongs to the source department's season and
      -- therefore must close independently of the destination assignment.
      IF v_source_season.id IS NOT NULL AND v_source_assignment.id IS NOT NULL THEN
        v_source_assignment_start := coalesce(
          v_source_assignment.starts_week_date,
          v_source_season.effective_week_date
        );
        IF v_source_assignment_start < v_effective_week THEN
          v_source_assignment_end := v_effective_week - 7;
          UPDATE public.regrouping_plan_assignments
          SET ends_week_date = v_source_assignment_end,
              updated_at = now()
          WHERE id = v_source_assignment.id;
        ELSE
          DELETE FROM public.regrouping_plan_assignments
          WHERE id = v_source_assignment.id;
        END IF;
      END IF;
    ELSIF v_source_season.id IS NOT NULL THEN
      IF v_source_assignment.id IS NOT NULL THEN
        v_source_assignment_start := coalesce(
          v_source_assignment.starts_week_date,
          v_source_season.effective_week_date
        );
        IF v_source_assignment_start < v_effective_week THEN
          v_source_assignment_end := v_effective_week - 7;
          IF v_source_assignment_end >= v_source_assignment_start THEN
            UPDATE public.regrouping_plan_assignments
            SET ends_week_date = v_source_assignment_end,
                updated_at = now()
            WHERE id = v_source_assignment.id;
          ELSE
            DELETE FROM public.regrouping_plan_assignments
            WHERE id = v_source_assignment.id;
          END IF;
        ELSIF v_source_assignment_start = v_effective_week THEN
          UPDATE public.regrouping_plan_assignments
          SET plan_group_id = NULL,
              role_in_group = v_assignment_role,
              change_type = 'moved',
              previous_source_group_id = v_source.group_id,
              previous_group_name = v_source_group_name,
              source_membership_id = v_target_membership.id,
              source_member_directory_id = v_target_legacy_member_directory_id,
              starts_week_date = v_effective_week,
              ends_week_date = v_source_season.end_week_date,
              updated_at = now()
          WHERE id = v_source_assignment.id;
          v_source_assignment_reused := true;
        END IF;
      END IF;

      IF NOT v_source_assignment_reused THEN
        -- The source row was trimmed (or no source assignment existed), so a
        -- distinct current unassigned period is required.  The unique
        -- unassigned-person index makes duplicate/race attempts fail closed.
        SELECT coalesce(max(rpa.sort_order), -1) + 1
        INTO v_next_sort_order
        FROM public.regrouping_plan_assignments AS rpa
        WHERE rpa.season_id = v_source_season.id
          AND rpa.plan_group_id IS NULL;

        INSERT INTO public.regrouping_plan_assignments (
          season_id, plan_group_id, person_id, role_in_group, sort_order,
          change_type, previous_source_group_id, previous_group_name,
          source_membership_id, source_member_directory_id,
          starts_week_date, ends_week_date
        )
        VALUES (
          v_source_season.id, NULL, v_source.person_id, v_assignment_role,
          v_next_sort_order, 'moved', v_source.group_id, v_source_group_name,
          v_target_membership.id, v_target_legacy_member_directory_id,
          v_effective_week, v_source_season.end_week_date
        );
      END IF;
    END IF;
  ELSE
    -- A grouped target synchronizes the target plan only when the applied
    -- target department has a matching active plan group.  The source period
    -- is still ended in its own season when no target plan row exists.
    IF v_target_season.id IS NOT NULL THEN
      SELECT rpg.*
      INTO v_target_plan_group
      FROM public.regrouping_plan_groups AS rpg
      WHERE rpg.season_id = v_target_season.id
        AND rpg.source_group_id = p_target_group_id
      ORDER BY rpg.sort_order, rpg.id
      LIMIT 1
      FOR UPDATE;

      IF v_target_plan_group.id IS NOT NULL THEN
        IF coalesce(v_target_plan_group.plan_status, 'active') <> 'active'
           OR coalesce(v_target_plan_group.starts_week_date, v_target_season.effective_week_date) > v_effective_week
           OR (
             coalesce(v_target_plan_group.ends_week_date, v_target_season.end_week_date) IS NOT NULL
             AND coalesce(v_target_plan_group.ends_week_date, v_target_season.end_week_date) < v_effective_week
           ) THEN
          RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Target season plan group is not active for the effective week.';
        END IF;

        v_target_assignment_end := CASE
          WHEN v_target_plan_group.ends_week_date IS NULL THEN v_target_season.end_week_date
          WHEN v_target_season.end_week_date IS NULL THEN v_target_plan_group.ends_week_date
          ELSE least(v_target_plan_group.ends_week_date, v_target_season.end_week_date)
        END;

        SELECT rpa.*
        INTO v_target_assignment
        FROM public.regrouping_plan_assignments AS rpa
        WHERE rpa.season_id = v_target_season.id
          AND rpa.plan_group_id = v_target_plan_group.id
          AND rpa.person_id = v_source.person_id
        ORDER BY rpa.sort_order, rpa.created_at, rpa.id
        LIMIT 1
        FOR UPDATE;

        IF v_target_assignment.id IS NOT NULL THEN
          IF coalesce(v_target_assignment.change_type, '') = 'removed'
             OR coalesce(v_target_assignment.starts_week_date, v_target_season.effective_week_date) > v_effective_week
             OR (
               v_target_assignment.ends_week_date IS NOT NULL
               AND v_target_assignment.ends_week_date < v_effective_week
             ) THEN
            RAISE EXCEPTION USING
              ERRCODE = '23514',
              MESSAGE = 'Target season assignment has a preserved non-overlapping period.';
          END IF;

          UPDATE public.regrouping_plan_assignments
          SET role_in_group = v_assignment_role,
              change_type = 'moved',
              previous_source_group_id = v_source.group_id,
              previous_group_name = v_source_group_name,
              source_membership_id = v_target_membership.id,
              source_member_directory_id = v_target_legacy_member_directory_id,
              starts_week_date = v_effective_week,
              ends_week_date = v_target_assignment_end,
              updated_at = now()
          WHERE id = v_target_assignment.id;
        ELSIF NOT (
          v_same_department
          AND v_source_assignment.id IS NOT NULL
          AND coalesce(
            v_source_assignment.starts_week_date,
            v_source_season.effective_week_date
          ) = v_effective_week
        ) THEN
          SELECT coalesce(max(rpa.sort_order), -1) + 1
          INTO v_next_sort_order
          FROM public.regrouping_plan_assignments AS rpa
          WHERE rpa.season_id = v_target_season.id
            AND rpa.plan_group_id = v_target_plan_group.id;

          INSERT INTO public.regrouping_plan_assignments (
            season_id, plan_group_id, person_id, role_in_group, sort_order,
            change_type, previous_source_group_id, previous_group_name,
            source_membership_id, source_member_directory_id,
            starts_week_date, ends_week_date
          )
          VALUES (
            v_target_season.id, v_target_plan_group.id, v_source.person_id,
            v_assignment_role, v_next_sort_order, 'moved',
            v_source.group_id, v_source_group_name, v_target_membership.id,
            v_target_legacy_member_directory_id, v_effective_week,
            v_target_assignment_end
          );
        END IF;
      END IF;
    END IF;

    -- Same-department moves may reuse a source assignment at the exact
    -- boundary.  Cross-department moves always retain source history and
    -- close the source assignment in its original season.
    IF v_source_season.id IS NOT NULL AND v_source_assignment.id IS NOT NULL THEN
      v_source_assignment_start := coalesce(
        v_source_assignment.starts_week_date,
        v_source_season.effective_week_date
      );
      IF v_same_department
         AND v_source_assignment_start = v_effective_week
         AND v_target_plan_group.id IS NOT NULL
         AND v_target_assignment.id IS NULL THEN
        UPDATE public.regrouping_plan_assignments
        SET plan_group_id = v_target_plan_group.id,
            role_in_group = v_assignment_role,
            change_type = 'moved',
            previous_source_group_id = v_source.group_id,
            previous_group_name = v_source_group_name,
            source_membership_id = v_target_membership.id,
            source_member_directory_id = v_target_legacy_member_directory_id,
            starts_week_date = v_effective_week,
            ends_week_date = v_target_assignment_end,
            updated_at = now()
        WHERE id = v_source_assignment.id;
      ELSIF v_source_assignment_start < v_effective_week THEN
        v_source_assignment_end := v_effective_week - 7;
        IF v_source_assignment_end >= v_source_assignment_start THEN
          UPDATE public.regrouping_plan_assignments
          SET ends_week_date = v_source_assignment_end,
              updated_at = now()
          WHERE id = v_source_assignment.id;
        ELSE
          DELETE FROM public.regrouping_plan_assignments
          WHERE id = v_source_assignment.id;
        END IF;
      ELSE
        DELETE FROM public.regrouping_plan_assignments
        WHERE id = v_source_assignment.id;
      END IF;
    END IF;
  END IF;

  RETURN QUERY
  SELECT
    v_target_membership.id,
    v_target_membership.person_id,
    v_target_membership.church_id,
    v_target_membership.department_id,
    v_target_membership.group_id,
    v_target_membership.starts_at,
    v_target_membership.ends_at,
    v_target_membership.legacy_member_directory_id;
END;
$function$;

ALTER FUNCTION public.move_person_membership_to_group(uuid,uuid,date,uuid) OWNER TO postgres;
COMMENT ON FUNCTION public.move_person_membership_to_group(uuid,uuid,date,uuid) IS
  'Canonical person membership move v3: same-church period split, cross-department scope, explicit target departments, unassigned transitions, and explicit season synchronization.';

REVOKE ALL ON FUNCTION public.move_person_membership_to_group(uuid,uuid,date,uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.move_person_membership_to_group(uuid,uuid,date,uuid)
  TO authenticated, service_role;

COMMIT;
