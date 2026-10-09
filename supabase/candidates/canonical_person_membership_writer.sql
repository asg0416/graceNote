-- Isolated/local candidate only. This adds a parallel canonical writer so the
-- existing member-directory RPC and its callers can be migrated separately.
--
-- The writer owns people, memberships, and person_department_details. It does
-- not directly insert or update member_directory, member_profiles,
-- group_members, or a
-- legacy membership pointer. The current-season helper is deliberately called
-- after the membership exists so canonical-only inserts still reach an applied
-- season plan without relying on the retired directory INSERT trigger. An
-- explicit account link may update the profile/person backlink after the
-- existing history guard; it never uses a legacy directory row to resolve the
-- person.
--
-- On the first write for a newly created person, nullable basic/detail fields
-- are written by default. For an existing person, omitted basic/detail fields
-- are preserved; pass the corresponding explicit update flag to replace a
-- field, including with NULL. A group is preserved when omitted and can be
-- cleared only with p_unassign_group = true.

\set ON_ERROR_STOP on

BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'people, memberships, and person_department_details are required.';
  END IF;

  IF to_regprocedure('public.phase2_upsert_person(uuid,uuid,uuid,uuid,text,text)') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL
     OR to_regprocedure('public.check_group_leader_permission(uuid,uuid,text)') IS NULL
     OR to_regprocedure('public.sync_membership_to_current_season(uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical person, department-scope, leader-scope, and season helpers are required.';
  END IF;

  IF to_regprocedure('private.profile_person_has_history(uuid,uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'The canonical profile/person history guard is required for account links.';
  END IF;

  IF to_regprocedure(
       'public.upsert_member_person_membership(uuid,uuid,uuid,text,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean)'
     ) IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'The existing member-directory writer must remain available during migration.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.person_department_details'::regclass
      AND conname = 'person_department_details_pkey'
      AND contype = 'p'
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_details_pkey is required for department-local upserts.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'birth_date'
      AND data_type = 'date'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'wedding_anniversary'
      AND data_type = 'date'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'avatar_url'
      AND data_type = 'text'
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical people basic columns are incomplete.';
  END IF;
END
$preflight$;

-- The base canonical tables intentionally do not expose authenticated INSERT
-- or UPDATE grants. Like the existing writer, this RPC is SECURITY DEFINER,
-- but it performs explicit authentication, target/source scope, account-link,
-- church, department, and period checks before touching any row.
CREATE OR REPLACE FUNCTION public.upsert_canonical_person_membership(
  p_membership_id uuid DEFAULT NULL::uuid,
  p_church_id uuid DEFAULT NULL::uuid,
  p_department_id uuid DEFAULT NULL::uuid,
  p_group_id uuid DEFAULT NULL::uuid,
  p_full_name text DEFAULT NULL::text,
  p_phone text DEFAULT NULL::text,
  p_role text DEFAULT NULL::text,
  p_family_name text DEFAULT NULL::text,
  p_spouse_name text DEFAULT NULL::text,
  p_children_info text DEFAULT NULL::text,
  p_birth_date date DEFAULT NULL::date,
  p_wedding_anniversary date DEFAULT NULL::date,
  p_notes text DEFAULT NULL::text,
  p_avatar_url text DEFAULT NULL::text,
  p_profile_id uuid DEFAULT NULL::uuid,
  p_person_id uuid DEFAULT NULL::uuid,
  p_is_active boolean DEFAULT NULL::boolean,
  p_starts_at timestamptz DEFAULT NULL::timestamptz,
  p_ends_at timestamptz DEFAULT NULL::timestamptz,
  p_update_person_basics boolean DEFAULT NULL::boolean,
  p_update_department_details boolean DEFAULT NULL::boolean,
  p_unassign_group boolean DEFAULT false
)
RETURNS TABLE (
  membership_id uuid,
  person_id uuid,
  church_id uuid,
  department_id uuid,
  group_id uuid,
  role text,
  status text,
  starts_at timestamptz,
  ends_at timestamptz,
  display_name text,
  normalized_phone text,
  primary_profile_id uuid,
  birth_date date,
  wedding_anniversary date,
  avatar_url text,
  family_name text,
  spouse_name text,
  children_info text,
  notes text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_is_service boolean := coalesce(auth.role(), '') = 'service_role';
  v_existing_membership public.memberships%rowtype;
  v_target_membership public.memberships%rowtype;
  v_person public.people%rowtype;
  v_profile_church_id uuid;
  v_profile_person_id uuid;
  v_profile_full_name text;
  v_profile_phone text;
  v_old_profile_person_id uuid;
  v_requested_person_id uuid;
  v_person_id uuid;
  v_church_id uuid;
  v_department_id uuid;
  v_group_id uuid;
  v_group_name text;
  v_full_name text;
  v_phone text;
  v_role text;
  v_status text;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_is_explicit_update boolean := p_membership_id IS NOT NULL;
  v_update_person_basics boolean;
  v_update_department_details boolean;
  v_person_exists boolean := false;
  v_department_detail_exists boolean := false;
BEGIN
  IF NOT v_is_service AND auth.uid() IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Authentication required.';
  END IF;

  IF p_membership_id IS NOT NULL THEN
    SELECT m.*
    INTO v_existing_membership
    FROM public.memberships AS m
    WHERE m.id = p_membership_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Membership does not exist.';
    END IF;
  END IF;

  v_church_id := coalesce(p_church_id, v_existing_membership.church_id);
  v_department_id := coalesce(p_department_id, v_existing_membership.department_id);
  IF p_unassign_group AND p_group_id IS NOT NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'p_unassign_group cannot be combined with p_group_id.';
  END IF;
  v_group_id := CASE
    WHEN p_unassign_group THEN NULL
    ELSE coalesce(p_group_id, v_existing_membership.group_id)
  END;
  v_requested_person_id := coalesce(
    p_person_id,
    v_existing_membership.person_id,
    v_profile_person_id,
    p_profile_id
  );

  IF v_church_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'church_id is required.';
  END IF;
  IF v_department_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'department_id is required.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.departments AS d
    WHERE d.id = v_department_id
      AND d.church_id = v_church_id
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Department belongs to another church.';
  END IF;

  IF v_group_id IS NOT NULL THEN
    SELECT g.name
    INTO v_group_name
    FROM public.groups AS g
    WHERE g.id = v_group_id
      AND g.church_id = v_church_id
      AND g.department_id = v_department_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Group does not belong to the target church and department.';
    END IF;
  END IF;

  IF p_profile_id IS NOT NULL THEN
    SELECT p.church_id, p.person_id, p.full_name, p.phone
    INTO v_profile_church_id, v_profile_person_id, v_profile_full_name, v_profile_phone
    FROM public.profiles AS p
    WHERE p.id = p_profile_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Linked profile does not exist.';
    END IF;
    IF v_profile_church_id IS DISTINCT FROM v_church_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Linked profile belongs to another church.';
    END IF;

    v_requested_person_id := coalesce(
      p_person_id,
      v_existing_membership.person_id,
      v_profile_person_id,
      p_profile_id
    );

    -- A profile may still point at an empty placeholder person created during
    -- onboarding. Only a full-scope/account-proof path may replace it, and a
    -- person with any history must go through the dedicated reviewed merge
    -- workflow. Release the old reverse cache before phase2_upsert_person sets
    -- the target primary profile, so the canonical unique backlink remains
    -- valid throughout the transaction.
    IF v_profile_person_id IS DISTINCT FROM v_requested_person_id THEN
      v_old_profile_person_id := v_profile_person_id;
      IF v_old_profile_person_id IS NULL THEN
        SELECT old_primary.id
        INTO v_old_profile_person_id
        FROM public.people AS old_primary
        WHERE old_primary.primary_profile_id = p_profile_id
          AND old_primary.id IS DISTINCT FROM v_requested_person_id
          AND old_primary.church_id = v_church_id
        FOR UPDATE;
      ELSE
        PERFORM 1
        FROM public.people AS old_person
        WHERE old_person.id = v_old_profile_person_id
        FOR UPDATE;
      END IF;

      IF v_old_profile_person_id IS NOT NULL
         AND private.profile_person_has_history(
           v_old_profile_person_id,
           p_profile_id,
           v_church_id
         ) THEN
        RAISE EXCEPTION USING
          ERRCODE = '23514',
          MESSAGE = 'Existing account person history requires a reviewed merge.';
      END IF;

      IF v_old_profile_person_id IS NOT NULL THEN
        UPDATE public.people AS old_person
        SET primary_profile_id = NULL,
            updated_at = clock_timestamp()
        WHERE old_person.id = v_old_profile_person_id
          AND old_person.primary_profile_id = p_profile_id;
      END IF;
    END IF;
  END IF;

  IF p_person_id IS NOT NULL
     AND p_membership_id IS NOT NULL
     AND p_person_id IS DISTINCT FROM v_existing_membership.person_id THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Membership person identity cannot be replaced.';
  END IF;

  -- An existing canonical affiliation owns its group, department, church,
  -- and time period. The generic writer may edit the person/detail payload and
  -- role, but an actual affiliation/period change belongs to the dedicated
  -- move or lifecycle RPC. Omitted period values continue to mean preserve.
  IF v_is_explicit_update
     AND p_unassign_group
     AND v_existing_membership.group_id IS NOT NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Existing group assignment requires the dedicated move workflow.';
  END IF;

  IF v_is_explicit_update
     AND (
       v_church_id IS DISTINCT FROM v_existing_membership.church_id
       OR v_department_id IS DISTINCT FROM v_existing_membership.department_id
       OR v_group_id IS DISTINCT FROM v_existing_membership.group_id
       OR (
         p_starts_at IS NOT NULL
         AND p_starts_at IS DISTINCT FROM v_existing_membership.starts_at
       )
       OR (
         p_ends_at IS NOT NULL
         AND p_ends_at IS DISTINCT FROM v_existing_membership.ends_at
       )
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Existing affiliation or period requires a dedicated workflow.';
  END IF;

  -- A department administrator may edit a membership, but may not attach a
  -- different account. Existing same-person re-entry remains allowed. A new
  -- self claim is still checked by phase2_upsert_person's verified-claim path.
  IF p_profile_id IS NOT NULL
     AND NOT v_is_service
     AND p_profile_id IS DISTINCT FROM auth.uid()
     AND NOT coalesce(public.check_is_master(), false)
     AND NOT coalesce(public.can_manage_department(v_church_id, NULL), false)
     AND v_profile_person_id IS DISTINCT FROM v_requested_person_id THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Full church scope is required to link another account.';
  END IF;

  -- A department-scoped account may claim itself only while every existing
  -- same-church membership of the target remains inside that account's
  -- managed departments. A graduate or another historical department would
  -- otherwise let a local admin attach its own account to private history.
  IF p_profile_id IS NOT NULL
     AND v_profile_person_id IS DISTINCT FROM v_requested_person_id
     AND NOT v_is_service
     AND NOT coalesce(public.check_is_master(), false)
     AND NOT coalesce(public.can_manage_department(v_church_id, NULL), false)
     AND EXISTS (
       SELECT 1
       FROM public.memberships AS target_membership
       WHERE target_membership.person_id = v_requested_person_id
         AND target_membership.church_id = v_church_id
         AND NOT coalesce(
           public.can_manage_department(
             target_membership.church_id,
             target_membership.department_id
           ),
           false
         )
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Verified self-claim is required before linking a person with an unmanaged membership.';
  END IF;

  IF NOT v_is_service
     AND NOT coalesce(public.check_is_master(), false)
     AND NOT coalesce(public.can_manage_department(v_church_id, v_department_id), false)
     AND NOT (
       v_group_id IS NOT NULL
       AND coalesce(
         public.check_group_leader_permission(v_church_id, v_department_id, v_group_name),
         false
       )
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Member is outside your management scope.';
  END IF;

  -- A department/group move requires authority in both the old and new
  -- scope. Name is used only for the existing leader permission helper; the
  -- identity and group itself are canonical UUIDs.
  IF v_is_explicit_update
     AND NOT v_is_service
     AND (
       v_existing_membership.church_id IS DISTINCT FROM v_church_id
       OR v_existing_membership.department_id IS DISTINCT FROM v_department_id
       OR v_existing_membership.group_id IS DISTINCT FROM v_group_id
     )
     AND NOT coalesce(public.check_is_master(), false)
     AND NOT coalesce(public.can_manage_department(
       v_existing_membership.church_id,
       v_existing_membership.department_id
     ), false)
     AND NOT (
       v_existing_membership.group_id IS NOT NULL
       AND coalesce(
         public.check_group_leader_permission(
           v_existing_membership.church_id,
           v_existing_membership.department_id,
           (SELECT old_group.name
            FROM public.groups AS old_group
            WHERE old_group.id = v_existing_membership.group_id
              AND old_group.church_id = v_existing_membership.church_id)
         ),
         false
       )
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Member is outside the original management scope.';
  END IF;

  v_full_name := nullif(btrim(p_full_name), '');
  v_phone := public.phase2_normalize_phone(p_phone);

  IF v_requested_person_id IS NOT NULL THEN
    SELECT p.*
    INTO v_person
    FROM public.people AS p
    WHERE p.id = v_requested_person_id
    FOR UPDATE;
    IF FOUND THEN
      v_person_exists := true;
      v_full_name := coalesce(v_full_name, nullif(btrim(v_person.display_name), ''));
      v_phone := coalesce(v_phone, v_person.normalized_phone);
    END IF;
  END IF;

  IF v_full_name IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'full_name is required.';
  END IF;

  IF p_profile_id IS NOT NULL
     AND v_profile_person_id IS DISTINCT FROM v_requested_person_id
     AND v_person_exists
     AND (
       public.phase2_normalize_phone(v_profile_phone) IS NULL
       OR public.phase2_normalize_phone(v_profile_phone)
          IS DISTINCT FROM v_person.normalized_phone
       OR btrim(v_profile_full_name) IS DISTINCT FROM btrim(v_person.display_name)
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Confirm the same name and verified account phone before linking.';
  END IF;

  IF p_role IS NULL AND v_existing_membership.id IS NOT NULL THEN
    v_role := v_existing_membership.role;
  ELSE
    v_role := coalesce(nullif(btrim(p_role), ''), 'member');
  END IF;
  IF v_role NOT IN ('leader', 'member', 'teacher', 'assistant') THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Unsupported membership role.';
  END IF;

  -- phase2_upsert_person deliberately refuses to resolve an existing person
  -- when the caller has no already-managed membership for that person. A
  -- department-scoped canonical create is still valid when its destination
  -- scope has just been checked above, so make the destination membership
  -- visible inside this transaction before invoking that identity guard. The
  -- provisional row is rolled back with the whole call if identity validation
  -- or any later step fails; new people still go through phase2 first.
  IF v_person_exists AND NOT v_is_explicit_update THEN
    PERFORM pg_advisory_xact_lock(
      hashtextextended(
        v_church_id::text || ':' || v_department_id::text || ':' ||
        v_requested_person_id::text || ':' || coalesce(v_group_id::text, '<unassigned>'),
        0
      )
    );

    SELECT m.*
    INTO v_target_membership
    FROM public.memberships AS m
    WHERE m.church_id = v_church_id
      AND m.department_id = v_department_id
      AND m.person_id = v_requested_person_id
      AND m.group_id IS NOT DISTINCT FROM v_group_id
      AND m.status <> 'ended'
    ORDER BY CASE WHEN m.status = 'active' THEN 0 ELSE 1 END,
             m.updated_at DESC,
             m.id
    LIMIT 1
    FOR UPDATE;

    IF v_target_membership.id IS NULL THEN
      v_status := CASE WHEN coalesce(p_is_active, true) THEN 'active' ELSE 'inactive' END;
      v_starts_at := coalesce(p_starts_at, clock_timestamp());
      v_ends_at := p_ends_at;
      IF v_status = 'active'
         AND v_ends_at IS NOT NULL
         AND v_ends_at < clock_timestamp() THEN
        RAISE EXCEPTION USING
          ERRCODE = '23514',
          MESSAGE = 'An expired membership requires a dedicated restore workflow.';
      END IF;
      IF v_ends_at IS NOT NULL AND v_ends_at < v_starts_at THEN
        RAISE EXCEPTION USING
          ERRCODE = '23514',
          MESSAGE = 'Membership end must be on or after its start.';
      END IF;

      INSERT INTO public.memberships (
        person_id,
        church_id,
        department_id,
        group_id,
        role,
        status,
        starts_at,
        ends_at
      )
      VALUES (
        v_requested_person_id,
        v_church_id,
        v_department_id,
        v_group_id,
        v_role,
        v_status,
        v_starts_at,
        v_ends_at
      )
      RETURNING * INTO v_target_membership;
    END IF;
  END IF;

  -- This internal writer validates the immutable person identity, church, and
  -- account-link proof. Passing NULL as its legacy-directory argument is
  -- intentional: the new path never resolves a person from a directory row.
  v_person_id := public.phase2_upsert_person(
    v_church_id,
    v_requested_person_id,
    p_profile_id,
    NULL,
    v_full_name,
    v_phone
  );
  IF v_person_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Canonical person could not be resolved.';
  END IF;

  IF p_profile_id IS NOT NULL
     AND v_profile_person_id IS DISTINCT FROM v_person_id THEN
    UPDATE public.profiles AS profile
    SET person_id = v_person_id
    WHERE profile.id = p_profile_id
      AND (profile.person_id IS NULL OR profile.person_id = v_profile_person_id);
    IF NOT FOUND THEN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        MESSAGE = 'Linked profile already belongs to another person.';
    END IF;

    -- The old row is normally the empty placeholder produced for this same
    -- account. Delete it only after the profile backlink moved and only when
    -- no canonical history or department detail would be lost.
    IF v_old_profile_person_id IS NOT NULL
       AND v_old_profile_person_id IS DISTINCT FROM v_person_id
       AND NOT private.profile_person_has_history(
         v_old_profile_person_id,
         p_profile_id,
         v_church_id
       )
       AND NOT EXISTS (
         SELECT 1
         FROM public.person_department_details AS old_detail
         WHERE old_detail.person_id = v_old_profile_person_id
       )
       AND NOT EXISTS (
         SELECT 1
         FROM public.profiles AS other_profile
         WHERE other_profile.person_id = v_old_profile_person_id
       ) THEN
      DELETE FROM public.people AS old_person
      WHERE old_person.id = v_old_profile_person_id
        AND old_person.primary_profile_id IS NULL;
    END IF;
  END IF;

  -- A first write for a newly created person gets the supplied person-wide
  -- values by default. Subsequent membership/group writes preserve them unless
  -- the caller explicitly opts into a nullable basic-field update.
  v_update_person_basics := coalesce(
    p_update_person_basics,
    NOT v_person_exists
  );

  UPDATE public.people AS p
  SET display_name = v_full_name,
      normalized_phone = coalesce(v_phone, p.normalized_phone),
      birth_date = CASE
        WHEN v_update_person_basics THEN p_birth_date
        ELSE p.birth_date
      END,
      wedding_anniversary = CASE
        WHEN v_update_person_basics THEN p_wedding_anniversary
        ELSE p.wedding_anniversary
      END,
      avatar_url = CASE
        WHEN v_update_person_basics THEN p_avatar_url
        ELSE p.avatar_url
      END,
      updated_at = clock_timestamp()
  WHERE p.id = v_person_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Canonical person does not exist.';
  END IF;

  -- Serialize the canonical target so the partial active-membership indexes
  -- are not left to a race between two identical creates. Different groups
  -- deliberately use different advisory keys and remain allowed.
  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      v_church_id::text || ':' || v_department_id::text || ':' ||
      v_person_id::text || ':' || coalesce(v_group_id::text, '<unassigned>'),
      0
    )
  );

  IF NOT v_is_explicit_update THEN
    SELECT m.*
    INTO v_target_membership
    FROM public.memberships AS m
    WHERE m.church_id = v_church_id
      AND m.department_id = v_department_id
      AND m.person_id = v_person_id
      AND m.group_id IS NOT DISTINCT FROM v_group_id
      AND m.status <> 'ended'
    ORDER BY CASE WHEN m.status = 'active' THEN 0 ELSE 1 END,
             m.updated_at DESC,
             m.id
    LIMIT 1
    FOR UPDATE;
  ELSE
    v_target_membership := v_existing_membership;
  END IF;

  IF v_target_membership.id IS NOT NULL
     AND (
       v_target_membership.status = 'ended'
       OR (
         v_target_membership.status = 'inactive'
         AND v_target_membership.ends_at IS NOT NULL
         AND v_target_membership.ends_at < clock_timestamp()
       )
     )
     AND (
       v_role IS DISTINCT FROM v_target_membership.role
       OR (
         p_is_active IS NOT NULL
         AND (CASE WHEN p_is_active THEN 'active' ELSE 'inactive' END)
             IS DISTINCT FROM v_target_membership.status
       )
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Ended membership requires a dedicated restore workflow.';
  END IF;

  IF v_target_membership.id IS NULL THEN
    v_status := CASE WHEN coalesce(p_is_active, true) THEN 'active' ELSE 'inactive' END;
    v_starts_at := coalesce(p_starts_at, clock_timestamp());
    v_ends_at := p_ends_at;

    INSERT INTO public.memberships (
      person_id,
      church_id,
      department_id,
      group_id,
      role,
      status,
      starts_at,
      ends_at
    )
    VALUES (
      v_person_id,
      v_church_id,
      v_department_id,
      v_group_id,
      v_role,
      v_status,
      v_starts_at,
      v_ends_at
    )
    RETURNING * INTO v_target_membership;
  ELSE
    v_status := CASE
      WHEN p_is_active IS NULL THEN v_target_membership.status
      WHEN p_is_active THEN 'active'
      ELSE 'inactive'
    END;
    v_starts_at := coalesce(p_starts_at, v_target_membership.starts_at);
    -- NULL keeps the existing period on edit. Ending or restoring a period
    -- belongs to the lifecycle RPCs; a new row may start open-ended.
    v_ends_at := coalesce(p_ends_at, v_target_membership.ends_at);

    UPDATE public.memberships AS m
    SET person_id = v_person_id,
        church_id = v_church_id,
        department_id = v_department_id,
        group_id = v_group_id,
        role = v_role,
        status = v_status,
        starts_at = v_starts_at,
        ends_at = v_ends_at,
        updated_at = clock_timestamp()
    WHERE m.id = v_target_membership.id
      RETURNING * INTO v_target_membership;
  END IF;

  IF v_status = 'active'
     AND v_ends_at IS NOT NULL
     AND v_ends_at < clock_timestamp() THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'An expired membership requires a dedicated restore workflow.';
  END IF;

  IF v_target_membership.ends_at IS NOT NULL
     AND v_target_membership.ends_at < v_target_membership.starts_at THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Membership end must be on or after its start.';
  END IF;

  IF p_update_department_details IS NULL THEN
    SELECT EXISTS (
      SELECT 1
      FROM public.person_department_details AS existing_detail
      WHERE existing_detail.person_id = v_person_id
        AND existing_detail.department_id = v_department_id
    ) INTO v_department_detail_exists;
  END IF;
  v_update_department_details := coalesce(
    p_update_department_details,
    NOT v_department_detail_exists
  );

  IF v_update_department_details THEN
    INSERT INTO public.person_department_details (
      person_id,
      department_id,
      family_name,
      spouse_name,
      children_info,
      notes
    )
    VALUES (
      v_person_id,
      v_department_id,
      p_family_name,
      p_spouse_name,
      p_children_info,
      p_notes
    )
    ON CONFLICT ON CONSTRAINT person_department_details_pkey DO UPDATE
    SET family_name = excluded.family_name,
        spouse_name = excluded.spouse_name,
        children_info = excluded.children_info,
        notes = excluded.notes;
  END IF;

  -- This helper is internal/service-only. It is the only bridge from a
  -- canonical membership to an already-applied current season plan.
  PERFORM public.sync_membership_to_current_season(v_target_membership.id);

  SELECT
    m.id,
    m.person_id,
    m.church_id,
    m.department_id,
    m.group_id,
    m.role,
    m.status,
    m.starts_at,
    m.ends_at,
    person.display_name,
    person.normalized_phone,
    person.primary_profile_id,
    person.birth_date,
    person.wedding_anniversary,
    person.avatar_url,
    detail.family_name,
    detail.spouse_name,
    detail.children_info,
    detail.notes
  INTO
    membership_id,
    person_id,
    church_id,
    department_id,
    group_id,
    role,
    status,
    starts_at,
    ends_at,
    display_name,
    normalized_phone,
    primary_profile_id,
    birth_date,
    wedding_anniversary,
    avatar_url,
    family_name,
    spouse_name,
    children_info,
    notes
  FROM public.memberships AS m
  JOIN public.people AS person ON person.id = m.person_id
  LEFT JOIN public.person_department_details AS detail
    ON detail.person_id = m.person_id
   AND detail.department_id = m.department_id
  WHERE m.id = v_target_membership.id;

  IF membership_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Canonical membership was not persisted.';
  END IF;
  RETURN NEXT;
END;
$function$;

ALTER FUNCTION public.upsert_canonical_person_membership(
  uuid, uuid, uuid, uuid, text, text, text, text, text, text,
  date, date, text, text, uuid, uuid, boolean, timestamptz, timestamptz,
  boolean, boolean, boolean
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.upsert_canonical_person_membership(
  uuid, uuid, uuid, uuid, text, text, text, text, text, text,
  date, date, text, text, uuid, uuid, boolean, timestamptz, timestamptz,
  boolean, boolean, boolean
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.upsert_canonical_person_membership(
  uuid, uuid, uuid, uuid, text, text, text, text, text, text,
  date, date, text, text, uuid, uuid, boolean, timestamptz, timestamptz,
  boolean, boolean, boolean
) TO authenticated, service_role;

COMMIT;
