-- Canonical regrouping writer (direct membership materialization)
--
-- This candidate replaces only the unchecked regrouping writer overloads and
-- adds an explicit canonical result RPC. It never reads or writes the
-- public.member_directory projection and never calls upsert_member_person_membership.
-- Existing public.save_regrouping_memberships overloads keep their nullable
-- legacy compatibility result until the admin client migrates to the explicit
-- canonical RPC. A membership UUID is never returned in member_directory_id.

DO $preflight$
BEGIN
  IF to_regprocedure('public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb)') IS NULL
     OR to_regprocedure('public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'save_regrouping_memberships_unchecked overloads are required';
  END IF;

  IF to_regprocedure('public.phase2_upsert_person(uuid,uuid,uuid,uuid,text,text)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'phase2_upsert_person is required for a new canonical person';
  END IF;

  IF to_regprocedure('private.resolve_person_write_church(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical person church resolver is required';
  END IF;

  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.groups') IS NULL
     OR to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical people, memberships, groups, and department details are required';
  END IF;
END
$preflight$;

CREATE OR REPLACE FUNCTION private.save_regrouping_memberships_direct_core(
  p_church_id uuid,
  p_department_id uuid,
  p_groups jsonb,
  p_assignments jsonb,
  p_effective_week_date date
)
RETURNS TABLE (
  membership_id uuid,
  legacy_member_directory_id uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_today_kst date := (clock_timestamp() AT TIME ZONE 'Asia/Seoul')::date;
  v_effective_week date := coalesce(
    p_effective_week_date,
    public.phase3_week_start((clock_timestamp() AT TIME ZONE 'Asia/Seoul')::date)
  );
  v_effective_at timestamptz;
  v_effective_end timestamptz;
  v_group jsonb;
  v_assignment jsonb;
  v_group_id uuid;
  v_requested_group_id uuid;
  v_group_key text;
  v_group_name text;
  v_group_color text;
  v_group_status text;
  v_group_starts date;
  v_group_ends date;
  v_group_start_at timestamptz;
  v_group_end_at timestamptz;
  v_assignment_index bigint;
  v_assignment_group_key text;
  v_assignment_group_id uuid;
  v_assignment_role text;
  v_assignment_starts date;
  v_assignment_ends date;
  v_person_id uuid;
  v_source_membership_id uuid;
  v_source_legacy_id uuid;
  v_resolved_source_legacy_id uuid;
  v_explicit_person_id uuid;
  v_profile_id uuid;
  v_full_name text;
  v_phone text;
  v_family_name text;
  v_spouse_name text;
  v_children_info text;
  v_notes text;
  v_birth_date date;
  v_wedding_anniversary date;
  v_avatar_url text;
  v_person_was_new boolean;
  v_people_count integer;
  v_source_count integer;
  v_source_person_id uuid;
  v_target public.memberships%rowtype;
  v_source public.memberships%rowtype;
  v_target_starts_at timestamptz;
  v_target_ends_at timestamptz;
  v_source_end_at timestamptz;
  v_now timestamptz := clock_timestamp();
  v_effective_is_future boolean;
  v_assignment_is_future boolean;
  v_group_end_is_future boolean;
  v_existing_group_name text;
BEGIN
  IF p_church_id IS NULL OR p_department_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'church_id and department_id are required.';
  END IF;

  IF p_groups IS NULL OR jsonb_typeof(p_groups) <> 'array' THEN
    RAISE EXCEPTION USING ERRCODE = '22P02', MESSAGE = 'groups must be a JSON array.';
  END IF;

  IF p_assignments IS NULL OR jsonb_typeof(p_assignments) <> 'array' THEN
    RAISE EXCEPTION USING ERRCODE = '22P02', MESSAGE = 'assignments must be a JSON array.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.departments AS d
    WHERE d.id = p_department_id
      AND d.church_id = p_church_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Department belongs to another church.';
  END IF;

  IF extract(dow FROM v_effective_week)::integer <> 0 THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'effective_week_date must be a Sunday.';
  END IF;

  v_effective_at := v_effective_week::timestamp AT TIME ZONE 'Asia/Seoul';
  v_effective_end := v_effective_at - interval '1 microsecond';
  v_effective_is_future := v_effective_at > v_now;

  -- One department save is a single serialized unit. This protects the
  -- active person/group partial unique indexes from two simultaneous boards.
  PERFORM pg_advisory_xact_lock(
    hashtextextended('groo.regrouping.memberships:' || p_church_id::text || ':' || p_department_id::text, 0)
  );

  CREATE TEMP TABLE IF NOT EXISTS pg_temp.regroup_direct_groups (
    input_key text PRIMARY KEY,
    group_id uuid NOT NULL,
    group_name text NOT NULL,
    color_hex text,
    plan_status text NOT NULL,
    starts_week_date date NOT NULL,
    ends_week_date date
  ) ON COMMIT DROP;

  CREATE TEMP TABLE IF NOT EXISTS pg_temp.regroup_direct_assignments (
    assignment_index bigint PRIMARY KEY,
    client_id text,
    source_membership_id uuid,
    source_member_directory_id uuid,
    resolved_legacy_member_directory_id uuid,
    person_id uuid,
    group_id uuid,
    role_in_group text NOT NULL,
    full_name text,
    phone text,
    family_name text,
    spouse_name text,
    children_info text,
    notes text,
    birth_date date,
    wedding_anniversary date,
    avatar_url text,
    profile_id uuid,
    starts_week_date date NOT NULL,
    ends_week_date date
  ) ON COMMIT DROP;

  CREATE TEMP TABLE IF NOT EXISTS pg_temp.regroup_direct_saved (
    membership_id uuid PRIMARY KEY,
    legacy_member_directory_id uuid
  ) ON COMMIT DROP;

  TRUNCATE TABLE pg_temp.regroup_direct_groups;
  TRUNCATE TABLE pg_temp.regroup_direct_assignments;
  TRUNCATE TABLE pg_temp.regroup_direct_saved;

  -- Resolve groups inside the requested church/department. An explicit UUID
  -- from another scope is rejected; a name is only used for a new group lookup.
  FOR v_group IN
    SELECT value
    FROM jsonb_array_elements(p_groups)
  LOOP
    v_group_name := nullif(btrim(v_group->>'name'), '');
    IF v_group_name IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Group name is required.';
    END IF;

    v_group_key := nullif(btrim(v_group->>'id'), '');
    IF v_group_key IS NULL THEN
      v_group_key := 'name:' || v_group_name;
    END IF;

    v_group_status := coalesce(nullif(v_group->>'plan_status', ''), 'active');
    IF v_group_status NOT IN ('active', 'ended') THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Unsupported group plan status.';
    END IF;

    v_group_starts := coalesce(
      CASE
        WHEN nullif(v_group->>'starts_week_date', '') IS NULL THEN NULL
        ELSE (v_group->>'starts_week_date')::date
      END,
      v_effective_week
    );
    v_group_ends := CASE
      WHEN nullif(v_group->>'ends_week_date', '') IS NULL THEN NULL
      ELSE (v_group->>'ends_week_date')::date
    END;

    IF extract(dow FROM v_group_starts)::integer <> 0
       OR (v_group_ends IS NOT NULL AND extract(dow FROM v_group_ends)::integer <> 0) THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Group period dates must be Sundays.';
    END IF;

    IF v_group_status = 'ended' AND v_group_ends IS NULL THEN
      v_group_ends := v_effective_week;
    END IF;

    IF v_group_ends IS NOT NULL AND v_group_ends < v_group_starts THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Group end must be on or after its start.';
    END IF;

    v_requested_group_id := CASE
      WHEN public.phase3_is_uuid(v_group->>'id') THEN (v_group->>'id')::uuid
      ELSE NULL
    END;
    v_group_id := NULL;

    IF v_requested_group_id IS NOT NULL THEN
      SELECT g.id, g.name
      INTO v_group_id, v_existing_group_name
      FROM public.groups AS g
      WHERE g.id = v_requested_group_id
        AND g.church_id = p_church_id
        AND g.department_id = p_department_id
      FOR UPDATE;

      IF v_group_id IS NULL AND EXISTS (
        SELECT 1 FROM public.groups AS other_group WHERE other_group.id = v_requested_group_id
      ) THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Group belongs to another church or department.';
      END IF;
    END IF;

    IF v_group_id IS NULL THEN
      SELECT g.id
      INTO v_group_id
      FROM public.groups AS g
      WHERE g.church_id = p_church_id
        AND g.department_id = p_department_id
        AND g.name = v_group_name
      FOR UPDATE;
    END IF;

    IF v_group_id IS NULL THEN
      INSERT INTO public.groups (
        church_id,
        department_id,
        name,
        color_hex,
        is_active,
        is_new_member_group,
        climbing_threshold,
        active_from,
        ended_at
      )
      VALUES (
        p_church_id,
        p_department_id,
        v_group_name,
        coalesce(nullif(v_group->>'color_hex', ''), '#4f46e5'),
        v_group_status = 'active',
        coalesce((v_group->>'is_new_member_group')::boolean, false),
        CASE WHEN coalesce((v_group->>'is_new_member_group')::boolean, false)
          THEN coalesce(nullif(v_group->>'climbing_threshold', '')::integer, 4)
          ELSE NULL
        END,
        v_group_starts,
        CASE
          WHEN v_group_status = 'ended'
            THEN (v_group_ends::timestamp AT TIME ZONE 'Asia/Seoul') + interval '7 days' - interval '1 microsecond'
          ELSE NULL
        END
      )
      RETURNING id INTO v_group_id;
    ELSE
      -- Group identity and existing active_from are canonical. A season save
      -- may edit display metadata but never moves an established group start.
      UPDATE public.groups AS g
      SET name = v_group_name,
          color_hex = coalesce(nullif(v_group->>'color_hex', ''), g.color_hex),
          is_new_member_group = CASE
            WHEN v_group ? 'is_new_member_group' THEN coalesce((v_group->>'is_new_member_group')::boolean, false)
            ELSE g.is_new_member_group
          END,
          climbing_threshold = CASE
            WHEN v_group ? 'is_new_member_group'
              AND coalesce((v_group->>'is_new_member_group')::boolean, false)
              THEN coalesce(nullif(v_group->>'climbing_threshold', '')::integer, 4)
            WHEN v_group ? 'is_new_member_group' THEN NULL
            ELSE g.climbing_threshold
          END,
          active_from = coalesce(g.active_from, v_group_starts)
      WHERE g.id = v_group_id
        AND g.church_id = p_church_id
        AND g.department_id = p_department_id;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM pg_temp.regroup_direct_groups AS prior
      WHERE prior.input_key = v_group_key
        AND (prior.group_id <> v_group_id OR prior.group_name <> v_group_name)
    ) THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A group input key resolves to multiple groups.';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM pg_temp.regroup_direct_groups AS prior
      WHERE prior.group_id = v_group_id
        AND prior.input_key <> v_group_key
    ) THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A group was submitted more than once.';
    END IF;

    INSERT INTO pg_temp.regroup_direct_groups (
      input_key,
      group_id,
      group_name,
      color_hex,
      plan_status,
      starts_week_date,
      ends_week_date
    )
    VALUES (
      v_group_key,
      v_group_id,
      v_group_name,
      nullif(v_group->>'color_hex', ''),
      v_group_status,
      v_group_starts,
      v_group_ends
    )
    ON CONFLICT (input_key) DO UPDATE
    SET color_hex = excluded.color_hex,
        plan_status = excluded.plan_status,
        starts_week_date = excluded.starts_week_date,
        ends_week_date = excluded.ends_week_date;
  END LOOP;

  -- Stage every assignment before changing a membership. The id field is an
  -- opaque UI row key; only explicit canonical pointers are identity inputs.
  FOR v_assignment, v_assignment_index IN
    SELECT value, ordinality
    FROM jsonb_array_elements(p_assignments) WITH ORDINALITY
  LOOP
    v_assignment_group_key := nullif(btrim(v_assignment->>'group_id'), '');
    v_assignment_group_id := NULL;

    IF v_assignment_group_key IS NOT NULL THEN
      SELECT rg.group_id
      INTO v_assignment_group_id
      FROM pg_temp.regroup_direct_groups AS rg
      WHERE rg.input_key = v_assignment_group_key
         OR rg.group_id::text = v_assignment_group_key;

      IF v_assignment_group_id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Assignment group is not part of the submitted department board.';
      END IF;
    END IF;

    v_assignment_role := coalesce(nullif(btrim(v_assignment->>'role_in_group'), ''), 'member');
    IF v_assignment_role NOT IN ('leader', 'member', 'teacher', 'assistant') THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Unsupported membership role.';
    END IF;

    v_assignment_starts := coalesce(
      CASE
        WHEN nullif(v_assignment->>'starts_week_date', '') IS NULL THEN NULL
        ELSE (v_assignment->>'starts_week_date')::date
      END,
      v_effective_week
    );
    v_assignment_ends := CASE
      WHEN nullif(v_assignment->>'ends_week_date', '') IS NULL THEN NULL
      ELSE (v_assignment->>'ends_week_date')::date
    END;
    IF extract(dow FROM v_assignment_starts)::integer <> 0
       OR (v_assignment_ends IS NOT NULL AND extract(dow FROM v_assignment_ends)::integer <> 0) THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Assignment period dates must be Sundays.';
    END IF;

    INSERT INTO pg_temp.regroup_direct_assignments (
      assignment_index,
      client_id,
      source_membership_id,
      source_member_directory_id,
      person_id,
      group_id,
      role_in_group,
      full_name,
      phone,
      family_name,
      spouse_name,
      children_info,
      notes,
      birth_date,
      wedding_anniversary,
      avatar_url,
      profile_id,
      starts_week_date,
      ends_week_date
    )
    VALUES (
      v_assignment_index,
      nullif(v_assignment->>'id', ''),
      CASE
        WHEN public.phase3_is_uuid(coalesce(v_assignment->>'source_membership_id', v_assignment->>'phase2_membership_id', v_assignment->>'membership_id'))
          THEN coalesce(v_assignment->>'source_membership_id', v_assignment->>'phase2_membership_id', v_assignment->>'membership_id')::uuid
        ELSE NULL
      END,
      CASE
        WHEN public.phase3_is_uuid(v_assignment->>'source_member_directory_id')
          THEN (v_assignment->>'source_member_directory_id')::uuid
        ELSE NULL
      END,
      CASE
        WHEN public.phase3_is_uuid(coalesce(v_assignment->>'person_id', v_assignment->>'phase2_person_id'))
          THEN coalesce(v_assignment->>'person_id', v_assignment->>'phase2_person_id')::uuid
        ELSE NULL
      END,
      v_assignment_group_id,
      v_assignment_role,
      nullif(btrim(v_assignment->>'full_name'), ''),
      public.phase2_normalize_phone(v_assignment->>'phone'),
      nullif(v_assignment->>'family_name', ''),
      nullif(v_assignment->>'spouse_name', ''),
      nullif(v_assignment->>'children_info', ''),
      nullif(v_assignment->>'notes', ''),
      CASE WHEN nullif(v_assignment->>'birth_date', '') IS NULL THEN NULL ELSE (v_assignment->>'birth_date')::date END,
      CASE WHEN nullif(v_assignment->>'wedding_anniversary', '') IS NULL THEN NULL ELSE (v_assignment->>'wedding_anniversary')::date END,
      nullif(v_assignment->>'avatar_url', ''),
      CASE WHEN public.phase3_is_uuid(v_assignment->>'profile_id') THEN (v_assignment->>'profile_id')::uuid ELSE NULL END,
      v_assignment_starts,
      v_assignment_ends
    );
  END LOOP;

  -- Resolve canonical identity. A legacy pointer can only be used through a
  -- memberships.legacy_member_directory_id mapping and must have one person.
  FOR v_assignment_index IN
    SELECT assignment_index
    FROM pg_temp.regroup_direct_assignments
    ORDER BY assignment_index
  LOOP
    SELECT source.value
    INTO v_assignment
    FROM jsonb_array_elements(p_assignments) WITH ORDINALITY AS source(value, ordinality)
    WHERE source.ordinality = v_assignment_index;

    SELECT a.source_membership_id,
           a.source_member_directory_id,
           a.person_id,
           a.profile_id,
           a.full_name,
           a.phone
    INTO v_source_membership_id,
         v_source_legacy_id,
         v_explicit_person_id,
         v_profile_id,
         v_full_name,
         v_phone
    FROM pg_temp.regroup_direct_assignments AS a
    WHERE a.assignment_index = v_assignment_index;

    v_person_id := v_explicit_person_id;
    v_resolved_source_legacy_id := v_source_legacy_id;
    v_source_person_id := NULL;
    v_source := NULL;

    IF v_source_membership_id IS NOT NULL THEN
      SELECT m.*
      INTO v_source
      FROM public.memberships AS m
      WHERE m.id = v_source_membership_id
      FOR UPDATE;

      IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Canonical source membership was not found.';
      END IF;
      IF v_source.church_id IS DISTINCT FROM p_church_id
         OR v_source.department_id IS DISTINCT FROM p_department_id THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Canonical source membership is outside the target church or department.';
      END IF;

      v_source_person_id := v_source.person_id;
      IF v_person_id IS NOT NULL AND v_person_id IS DISTINCT FROM v_source_person_id THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Canonical source membership and person do not match.';
      END IF;
      v_person_id := v_source_person_id;
      v_resolved_source_legacy_id := coalesce(v_source_legacy_id, v_source.legacy_member_directory_id);
      IF v_source_legacy_id IS NOT NULL
         AND v_source.legacy_member_directory_id IS DISTINCT FROM v_source_legacy_id THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Source directory pointer does not match the canonical membership.';
      END IF;
    ELSIF v_source_legacy_id IS NOT NULL THEN
      SELECT count(DISTINCT m.person_id)
      INTO v_source_count
      FROM public.memberships AS m
      WHERE m.church_id = p_church_id
        AND m.department_id = p_department_id
        AND m.legacy_member_directory_id = v_source_legacy_id;

      IF v_source_count = 0 THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Source directory pointer has no canonical membership.';
      END IF;
      IF v_source_count <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Source directory pointer resolves to multiple canonical people.';
      END IF;

      SELECT m.*
      INTO v_source
      FROM public.memberships AS m
      WHERE m.church_id = p_church_id
        AND m.department_id = p_department_id
        AND m.legacy_member_directory_id = v_source_legacy_id
      ORDER BY CASE WHEN m.status = 'active' THEN 0 ELSE 1 END,
               m.starts_at DESC,
               m.updated_at DESC,
               m.id
      LIMIT 1
      FOR UPDATE;

      v_source_person_id := v_source.person_id;
      IF v_person_id IS NOT NULL AND v_person_id IS DISTINCT FROM v_source_person_id THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Source directory pointer and person do not match.';
      END IF;
      v_person_id := v_source_person_id;
    END IF;

    -- A profile without an existing person is an explicit create path. A
    -- profile already linked to a person remains canonical and is not renamed
    -- by the assignment payload.
    IF v_person_id IS NULL AND v_profile_id IS NOT NULL THEN
      SELECT profile_row.person_id
      INTO v_person_id
      FROM public.profiles AS profile_row
      WHERE profile_row.id = v_profile_id
        AND (
          profile_row.church_id = p_church_id
          OR (
            profile_row.person_id IS NOT NULL
            AND private.resolve_person_write_church(profile_row.person_id) = p_church_id
          )
        );
      IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Profile belongs to another church or does not exist.';
      END IF;
    END IF;

    v_person_was_new := false;
    IF v_person_id IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1
        FROM public.people AS person_row
        WHERE person_row.id = v_person_id
          AND private.resolve_person_write_church(person_row.id) = p_church_id
      ) THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Canonical person is missing from the target church.';
      END IF;
    ELSE
      IF v_full_name IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A new canonical person requires full_name.';
      END IF;
      v_person_was_new := true;
      v_person_id := public.phase2_upsert_person(
        p_church_id,
        NULL,
        v_profile_id,
        NULL,
        v_full_name,
        v_phone
      );
      IF v_person_id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Canonical person could not be created.';
      END IF;
    END IF;

    UPDATE pg_temp.regroup_direct_assignments AS a
    SET person_id = v_person_id,
        resolved_legacy_member_directory_id = v_resolved_source_legacy_id
    WHERE a.assignment_index = v_assignment_index;

    -- Existing people are authoritative. The payload's names, phone, and
    -- department details are only seed values for a newly created person.
    IF v_person_was_new THEN
      UPDATE public.people AS p
      SET birth_date = a.birth_date,
          wedding_anniversary = a.wedding_anniversary,
          avatar_url = a.avatar_url,
          updated_at = clock_timestamp()
      FROM pg_temp.regroup_direct_assignments AS a
      WHERE p.id = v_person_id
        AND a.assignment_index = v_assignment_index;

      INSERT INTO public.person_department_details (
        person_id,
        department_id,
        family_name,
        spouse_name,
        children_info,
        notes
      )
      SELECT a.person_id,
             p_department_id,
             a.family_name,
             a.spouse_name,
             a.children_info,
             a.notes
      FROM pg_temp.regroup_direct_assignments AS a
      WHERE a.assignment_index = v_assignment_index
      ON CONFLICT ON CONSTRAINT person_department_details_pkey DO NOTHING;
    END IF;
  END LOOP;

  -- Fail closed before any membership period mutation. This also catches
  -- duplicate unassigned rows, not only duplicate group rows.
  IF EXISTS (
    SELECT 1
    FROM pg_temp.regroup_direct_assignments AS a
    GROUP BY a.person_id, a.group_id
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = '같은 조에 같은 성도가 중복 편성되어 있습니다.';
  END IF;

  -- Calculate an immutable effective period per assignment and reject a
  -- backwards period instead of silently changing a historical start.
  UPDATE pg_temp.regroup_direct_assignments AS a
  SET starts_week_date = greatest(
        v_effective_week,
        a.starts_week_date,
        coalesce(g.starts_week_date, v_effective_week)
      ),
      ends_week_date = CASE
        WHEN g.ends_week_date IS NULL THEN a.ends_week_date
        WHEN a.ends_week_date IS NULL THEN g.ends_week_date
        ELSE least(a.ends_week_date, g.ends_week_date)
      END
  FROM pg_temp.regroup_direct_groups AS g
  WHERE g.group_id = a.group_id;

  IF EXISTS (
    SELECT 1
    FROM pg_temp.regroup_direct_assignments AS a
    WHERE a.ends_week_date IS NOT NULL
      AND a.ends_week_date < a.starts_week_date
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Assignment end must be on or after its effective start.';
  END IF;

  -- A row whose end has already passed in real time is historical even if an
  -- old writer left status=active. A future scheduled end must remain active
  -- until that instant, even when it precedes a later requested boundary.
  UPDATE public.memberships AS m
  SET status = 'ended',
      updated_at = clock_timestamp()
  WHERE m.church_id = p_church_id
    AND m.department_id = p_department_id
    AND m.status = 'active'
    AND m.ends_at IS NOT NULL
    AND m.ends_at < v_now;

  -- Close an explicitly moved source first. Starts are never rewritten. A
  -- future source period becomes an empty inactive reservation at its own
  -- start; a started period ends immediately before the new effective week.
  FOR v_assignment_index IN
    SELECT a.assignment_index
    FROM pg_temp.regroup_direct_assignments AS a
    WHERE a.source_membership_id IS NOT NULL
       OR a.resolved_legacy_member_directory_id IS NOT NULL
    ORDER BY a.assignment_index
  LOOP
    SELECT to_jsonb(a)
    INTO v_assignment
    FROM pg_temp.regroup_direct_assignments AS a
    WHERE a.assignment_index = v_assignment_index;

    v_target_starts_at := (
      (v_assignment->>'starts_week_date')::date::timestamp AT TIME ZONE 'Asia/Seoul'
    );
    v_assignment_is_future := v_target_starts_at > v_now;
    v_source_membership_id := (v_assignment->>'source_membership_id')::uuid;
    IF v_source_membership_id IS NULL THEN
      SELECT m.id
      INTO v_source_membership_id
      FROM public.memberships AS m
      WHERE m.church_id = p_church_id
        AND m.department_id = p_department_id
        AND m.person_id = (v_assignment->>'person_id')::uuid
        AND m.legacy_member_directory_id = (v_assignment->>'resolved_legacy_member_directory_id')::uuid
      ORDER BY CASE WHEN m.status = 'active' THEN 0 ELSE 1 END,
               m.starts_at DESC,
               m.updated_at DESC,
               m.id
      LIMIT 1;
    END IF;

    IF v_source_membership_id IS NULL THEN
      CONTINUE;
    END IF;

    SELECT m.*
    INTO v_source
    FROM public.memberships AS m
    WHERE m.id = v_source_membership_id
      AND m.church_id = p_church_id
      AND m.department_id = p_department_id
    FOR UPDATE;
    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    IF (
         v_source.group_id IS DISTINCT FROM (v_assignment->>'group_id')::uuid
         OR v_source.starts_at < v_target_starts_at
       )
       AND v_source.status = 'active'
       AND (v_source.ends_at IS NULL OR v_source.ends_at >= v_effective_at) THEN
      IF v_source.starts_at >= v_target_starts_at THEN
        UPDATE public.memberships AS m
        SET status = 'inactive',
            ends_at = v_source.starts_at,
            updated_at = clock_timestamp()
        WHERE m.id = v_source.id;
      ELSE
        v_source_end_at := least(
          coalesce(v_source.ends_at, 'infinity'::timestamptz),
          v_target_starts_at - interval '1 microsecond'
        );
        UPDATE public.memberships AS m
        SET status = CASE WHEN v_assignment_is_future THEN 'active' ELSE 'ended' END,
            ends_at = greatest(v_source.starts_at, v_source_end_at),
            updated_at = clock_timestamp()
        WHERE m.id = v_source.id;
      END IF;
    END IF;
  END LOOP;

  -- Materialize each assignment directly in memberships. Existing active
  -- rows retain starts_at; ended/inactive history gets a new period row.
  FOR v_assignment_index IN
    SELECT a.assignment_index
    FROM pg_temp.regroup_direct_assignments AS a
    ORDER BY a.assignment_index
  LOOP
    SELECT to_jsonb(a)
    INTO v_assignment
    FROM pg_temp.regroup_direct_assignments AS a
    WHERE a.assignment_index = v_assignment_index;

    v_target_starts_at := (
      (v_assignment->>'starts_week_date')::date::timestamp AT TIME ZONE 'Asia/Seoul'
    );
    v_target_ends_at := CASE
      WHEN nullif(v_assignment->>'ends_week_date', '') IS NULL THEN NULL
      ELSE ((v_assignment->>'ends_week_date')::date::timestamp AT TIME ZONE 'Asia/Seoul')
           + interval '7 days' - interval '1 microsecond'
    END;
    v_assignment_is_future := v_target_starts_at > v_now;

    IF v_target_ends_at IS NOT NULL AND v_target_ends_at < v_target_starts_at THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Membership end must be on or after its start.';
    END IF;

    v_target := NULL;
    SELECT m.*
    INTO v_target
    FROM public.memberships AS m
    WHERE m.church_id = p_church_id
      AND m.department_id = p_department_id
      AND m.person_id = (v_assignment->>'person_id')::uuid
      AND m.group_id IS NOT DISTINCT FROM (v_assignment->>'group_id')::uuid
      AND m.status = 'active'
      AND m.starts_at <= v_target_starts_at
      AND (m.ends_at IS NULL OR m.ends_at >= v_target_starts_at)
    ORDER BY CASE WHEN m.starts_at <= v_effective_at THEN 0 ELSE 1 END,
             m.starts_at DESC,
             m.updated_at DESC,
             m.id
    LIMIT 1
    FOR UPDATE;

    -- A future period that starts after the requested boundary must remain
    -- untouched. If it overlaps the requested period, fail closed instead of
    -- rewriting that scheduled history.
    IF EXISTS (
      SELECT 1
      FROM public.memberships AS future_membership
      WHERE future_membership.church_id = p_church_id
        AND future_membership.department_id = p_department_id
        AND future_membership.person_id = (v_assignment->>'person_id')::uuid
        AND future_membership.group_id IS NOT DISTINCT FROM (v_assignment->>'group_id')::uuid
        AND future_membership.status = 'active'
        AND future_membership.starts_at > v_target_starts_at
        AND (v_target_ends_at IS NULL OR future_membership.starts_at <= v_target_ends_at)
        AND (future_membership.ends_at IS NULL OR future_membership.ends_at >= v_target_starts_at)
    ) THEN
      RAISE EXCEPTION USING ERRCODE = '23514',
        MESSAGE = 'Requested membership period overlaps a future canonical period.';
    END IF;

    IF v_target.id IS NOT NULL AND v_target.starts_at < v_target_starts_at THEN
      UPDATE public.memberships AS m
      SET status = CASE WHEN v_assignment_is_future THEN 'active' ELSE 'ended' END,
          ends_at = greatest(
            m.starts_at,
            least(
              coalesce(m.ends_at, 'infinity'::timestamptz),
              v_target_starts_at - interval '1 microsecond'
            )
          ),
          updated_at = clock_timestamp()
      WHERE m.id = v_target.id
      RETURNING * INTO v_target;
      v_target := NULL;
    END IF;

    IF v_target.id IS NULL THEN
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
        (v_assignment->>'person_id')::uuid,
        p_church_id,
        p_department_id,
        (v_assignment->>'group_id')::uuid,
        v_assignment->>'role_in_group',
        CASE WHEN v_target_ends_at IS NOT NULL AND v_target_ends_at < v_now THEN 'ended' ELSE 'active' END,
        v_target_starts_at,
        v_target_ends_at,
        NULLIF(v_assignment->>'resolved_legacy_member_directory_id', '')::uuid
      )
      RETURNING * INTO v_target;
    ELSE
      -- A save can shorten an active planned period, but it cannot move its
      -- historical start or extend a prior end date.
      UPDATE public.memberships AS m
      SET role = v_assignment->>'role_in_group',
          status = CASE
            WHEN v_target_ends_at IS NOT NULL
                 AND v_target_ends_at < v_now THEN 'ended'
            ELSE 'active'
          END,
          ends_at = CASE
            WHEN v_target_ends_at IS NULL THEN m.ends_at
            WHEN m.ends_at IS NULL THEN v_target_ends_at
            ELSE least(m.ends_at, v_target_ends_at)
          END,
          updated_at = clock_timestamp()
      WHERE m.id = v_target.id
      RETURNING * INTO v_target;

      IF v_target.ends_at IS NOT NULL AND v_target.ends_at < v_target.starts_at THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Membership period would become invalid.';
      END IF;
    END IF;

    INSERT INTO pg_temp.regroup_direct_saved (membership_id, legacy_member_directory_id)
    VALUES (v_target.id, v_target.legacy_member_directory_id)
    ON CONFLICT DO NOTHING;
  END LOOP;

  -- A regrouping board is complete for the department. Unrepresented current
  -- rows are ended at the effective boundary; future reservations are canceled
  -- as empty inactive rows without rewriting their starts.
  UPDATE public.memberships AS m
  SET status = CASE
        WHEN m.starts_at >= v_effective_at THEN 'inactive'
        WHEN v_effective_is_future THEN 'active'
        ELSE 'ended'
      END,
      ends_at = CASE
        WHEN m.starts_at >= v_effective_at THEN m.starts_at
        ELSE greatest(
          m.starts_at,
          least(coalesce(m.ends_at, 'infinity'::timestamptz), v_effective_end)
        )
      END,
      updated_at = clock_timestamp()
  WHERE m.church_id = p_church_id
    AND m.department_id = p_department_id
    AND m.status = 'active'
    AND (m.ends_at IS NULL OR m.ends_at >= v_effective_at)
    AND NOT EXISTS (
      SELECT 1
      FROM pg_temp.regroup_direct_assignments AS a
      WHERE a.person_id = m.person_id
        AND a.group_id IS NOT DISTINCT FROM m.group_id
    )
    AND NOT EXISTS (
      SELECT 1
      FROM pg_temp.regroup_direct_assignments AS a
      WHERE a.source_membership_id = m.id
         OR (
           a.source_membership_id IS NULL
           AND a.resolved_legacy_member_directory_id IS NOT NULL
           AND a.resolved_legacy_member_directory_id = m.legacy_member_directory_id
         )
    );

  -- Apply group metadata only after memberships are materialized, so the
  -- existing soft-end trigger cannot erase a newly created target period.
  FOR v_group IN
    SELECT to_jsonb(g)
    FROM pg_temp.regroup_direct_groups AS g
  LOOP
    v_group_id := (v_group->>'group_id')::uuid;
    v_group_status := v_group->>'plan_status';
    v_group_starts := (v_group->>'starts_week_date')::date;
    v_group_ends := CASE WHEN nullif(v_group->>'ends_week_date', '') IS NULL THEN NULL ELSE (v_group->>'ends_week_date')::date END;
    v_group_end_at := CASE
      WHEN v_group_ends IS NULL THEN NULL
      ELSE (v_group_ends::timestamp AT TIME ZONE 'Asia/Seoul') + interval '7 days' - interval '1 microsecond'
    END;

    IF v_group_status = 'ended' THEN
      UPDATE public.groups AS g
      SET is_active = CASE WHEN v_group_end_at > v_now THEN true ELSE false END,
          ended_at = coalesce(v_group_end_at, v_effective_end)
      WHERE g.id = v_group_id
        AND g.church_id = p_church_id
        AND g.department_id = p_department_id;
    ELSE
      UPDATE public.groups AS g
      SET is_active = true,
          ended_at = NULL,
          active_from = coalesce(g.active_from, v_group_starts)
      WHERE g.id = v_group_id
        AND g.church_id = p_church_id
        AND g.department_id = p_department_id;
    END IF;
  END LOOP;

  -- Groups omitted from a full board are ended at the selected boundary. The
  -- trigger may adjust their memberships; that adjustment is itself inside
  -- this atomic transaction and keeps starts_at intact.
  UPDATE public.groups AS g
  SET is_active = CASE WHEN v_effective_is_future THEN true ELSE false END,
      ended_at = CASE
        WHEN v_effective_is_future THEN v_effective_end
        ELSE coalesce(g.ended_at, v_effective_end)
      END
  WHERE g.church_id = p_church_id
    AND g.department_id = p_department_id
    AND g.is_active = true
    AND NOT EXISTS (
      SELECT 1 FROM pg_temp.regroup_direct_groups AS submitted WHERE submitted.group_id = g.id
    );

  RETURN QUERY
  SELECT saved.membership_id, saved.legacy_member_directory_id
  FROM pg_temp.regroup_direct_saved AS saved
  ORDER BY saved.membership_id;
END;
$function$;

ALTER FUNCTION private.save_regrouping_memberships_direct_core(uuid,uuid,jsonb,jsonb,date) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.save_regrouping_memberships_direct_core(uuid,uuid,jsonb,jsonb,date)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.save_regrouping_memberships_direct_core(uuid,uuid,jsonb,jsonb,date)
  TO postgres;

-- Compatibility overloads. They preserve the existing response shape, but the
-- returned value is the actual nullable legacy pointer; canonical membership
-- IDs are intentionally not placed in this column.
CREATE OR REPLACE FUNCTION public.save_regrouping_memberships_unchecked(
  p_church_id uuid,
  p_department_id uuid,
  p_groups jsonb,
  p_assignments jsonb
)
RETURNS TABLE(member_directory_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_week date := public.phase3_week_start((clock_timestamp() AT TIME ZONE 'Asia/Seoul')::date);
BEGIN
  RETURN QUERY
  SELECT result.legacy_member_directory_id
  FROM private.save_regrouping_memberships_direct_core(
    p_church_id,
    p_department_id,
    p_groups,
    p_assignments,
    v_week
  ) AS result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships_unchecked(
  p_church_id uuid,
  p_department_id uuid,
  p_groups jsonb,
  p_assignments jsonb,
  p_effective_week_date date
)
RETURNS TABLE(member_directory_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  RETURN QUERY
  SELECT result.legacy_member_directory_id
  FROM private.save_regrouping_memberships_direct_core(
    p_church_id,
    p_department_id,
    p_groups,
    p_assignments,
    p_effective_week_date
  ) AS result;
END;
$function$;

ALTER FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb) OWNER TO postgres;
ALTER FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date)
  TO service_role;

-- New explicit result RPC for the admin migration. It is atomic and returns
-- canonical membership_id plus a nullable legacy compatibility pointer.
CREATE OR REPLACE FUNCTION public.save_regrouping_memberships_canonical(
  p_church_id uuid,
  p_department_id uuid,
  p_groups jsonb,
  p_assignments jsonb
)
RETURNS TABLE(membership_id uuid, legacy_member_directory_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_week date := public.phase3_week_start((clock_timestamp() AT TIME ZONE 'Asia/Seoul')::date);
BEGIN
  IF NOT (
    coalesce(auth.role(), '') = 'service_role'
    OR (
      auth.uid() IS NOT NULL
      AND (
        coalesce(public.check_is_master(), false)
        OR coalesce(public.can_manage_department(p_church_id, p_department_id), false)
      )
    )
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'not allowed to save regrouping memberships.';
  END IF;

  RETURN QUERY
  SELECT result.membership_id, result.legacy_member_directory_id
  FROM private.save_regrouping_memberships_direct_core(
    p_church_id,
    p_department_id,
    p_groups,
    p_assignments,
    v_week
  ) AS result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships_canonical(
  p_church_id uuid,
  p_department_id uuid,
  p_groups jsonb,
  p_assignments jsonb,
  p_effective_week_date date
)
RETURNS TABLE(membership_id uuid, legacy_member_directory_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT (
    coalesce(auth.role(), '') = 'service_role'
    OR (
      auth.uid() IS NOT NULL
      AND (
        coalesce(public.check_is_master(), false)
        OR coalesce(public.can_manage_department(p_church_id, p_department_id), false)
      )
    )
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'not allowed to save regrouping memberships.';
  END IF;

  RETURN QUERY
  SELECT result.membership_id, result.legacy_member_directory_id
  FROM private.save_regrouping_memberships_direct_core(
    p_church_id,
    p_department_id,
    p_groups,
    p_assignments,
    p_effective_week_date
  ) AS result;
END;
$function$;

ALTER FUNCTION public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb) OWNER TO postgres;
ALTER FUNCTION public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb,date) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb,date)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb)
  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb,date)
  TO authenticated, service_role;

COMMENT ON FUNCTION public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb,date) IS
  'Atomic canonical regrouping writer. Returns membership_id and a nullable legacy pointer; never writes public.member_directory.';

-- Existing public wrappers retain their current definitions/ACL and call the
-- compatibility overloads above. The admin client should migrate to the
-- explicit canonical RPC before relying on membership_id results.
