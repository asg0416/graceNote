-- DEV release unit: canonical writers and physical duplicate table retirement.
BEGIN;
CREATE TEMP TABLE groo_retirement_record_baseline ON COMMIT DROP AS SELECT (SELECT md5(string_agg(to_jsonb(p)::text,'' ORDER BY id)) FROM public.people p) people_hash,(SELECT md5(string_agg(to_jsonb(m)::text,'' ORDER BY id)) FROM public.memberships m) memberships_hash,(SELECT md5(string_agg(to_jsonb(p)::text,'' ORDER BY id)) FROM public.prayer_entries p) prayers_hash,(SELECT md5(string_agg(to_jsonb(a)::text,'' ORDER BY id)) FROM public.attendance a) attendance_hash;

-- canonical_directory_memberships.sql
-- Replace the member_directory projection sync with a canonical memberships
-- writer.  The directory row remains a legacy projection; memberships owns
-- the person/period/role/status history.
--
-- Apply after the canonical person/membership schema and before retiring the
-- legacy member_directory -> group_members triggers.  This candidate is
-- intentionally additive: it does not alter or delete group_members rows.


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


-- canonical_lifecycle_without_group_members.sql
-- Canonical lifecycle operations backed by memberships, people, and member_directory.
-- The candidate is transactional and intended for review/application on an isolated clone.

CREATE OR REPLACE FUNCTION public.handle_group_soft_end()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ended_at timestamp with time zone;
begin
  NEW.active_from := coalesce(NEW.active_from, OLD.active_from, OLD.created_at::date, current_date);

  if NEW.is_active = true then
    NEW.ended_at := null;
    return NEW;
  end if;

  if OLD.is_active is distinct from NEW.is_active and NEW.is_active = false then
    v_ended_at := coalesce(NEW.ended_at, now());
    NEW.ended_at := v_ended_at;

    update public.memberships
    set status = 'ended',
        ends_at = case
          when starts_at is null then coalesce(ends_at, v_ended_at)
          else greatest(coalesce(ends_at, v_ended_at), starts_at)
        end,
        updated_at = now()
    where group_id = NEW.id
      and status = 'active';

    update public.member_directory
    set group_name = null,
        left_at = coalesce(left_at, v_ended_at)
    where church_id = NEW.church_id
      and department_id = NEW.department_id
      and group_name = OLD.name
      and is_active = true;
  end if;

  return NEW;
end;
$function$;

CREATE OR REPLACE FUNCTION public.restore_person_department_affiliation(p_person_id uuid, p_church_id uuid, p_department_id uuid, p_group_ids uuid[] DEFAULT NULL::uuid[])
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamp with time zone := now();
  v_archive_event_id uuid;
  v_restore_event_id uuid;
  v_restore_cutoff timestamp with time zone;
  v_has_active_memberships boolean := false;
  v_selected_membership public.memberships%rowtype;
  v_directory_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' and not (
    auth.uid() is not null and (
      coalesce(public.check_is_master(), false)
      or coalesce(public.is_admin_approved(p_church_id), false)
    )
  ) then raise exception using errcode='42501',message='Approved church administrator required.'; end if;
  if not exists(select 1 from public.departments d where d.id=p_department_id and d.church_id=p_church_id) then
    raise exception using errcode='23514',message='Department belongs to another church.';
  end if;

  if p_person_id is null then
    raise exception 'person_id is required.';
  end if;

  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(
      format('person-department-lifecycle:%s:%s:%s', p_person_id, p_church_id, p_department_id),
      0
    )
  );

  select e.id
  into v_archive_event_id
  from public.person_department_lifecycle_events e
  where e.person_id = p_person_id
    and e.church_id = p_church_id
    and e.department_id = p_department_id
    and e.action = 'archive'
  order by e.occurred_at desc
  limit 1;

  select max(m.ends_at)
  into v_restore_cutoff
  from public.memberships m
  where m.person_id = p_person_id
    and m.church_id = p_church_id
    and m.department_id = p_department_id
    and m.status in ('inactive', 'ended')
    and m.ends_at is not null;

  insert into public.person_department_lifecycle_events (
    person_id,
    church_id,
    department_id,
    action,
    occurred_at,
    selected_group_ids,
    restored_from_event_id,
    metadata
  )
  values (
    p_person_id,
    p_church_id,
    p_department_id,
    'restore',
    v_now,
    p_group_ids,
    v_archive_event_id,
    jsonb_build_object('source', 'restore_person_department_affiliation')
  )
  returning id into v_restore_event_id;

  -- A restore starts a new current period.  The selected inactive/ended
  -- rows stay as immutable lifecycle history; an already-active group is
  -- reused so the active person/group uniqueness guard cannot be violated.
  for v_selected_membership in
    select distinct on (m.group_id) m.*
    from public.memberships m
    where m.person_id = p_person_id
      and m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status in ('inactive', 'ended')
      and (
        m.group_id is null
        or exists (
          select 1
          from public.groups g
          where g.id = m.group_id
            and g.church_id = m.church_id
            and g.is_active = true
        )
      )
      and (
        (
          p_group_ids is not null
          and (
            (
              cardinality(coalesce(p_group_ids, '{}'::uuid[])) = 0
              and m.group_id is null
            )
            or m.group_id = any(p_group_ids)
          )
        )
        or (
          p_group_ids is null
          and (
            (
              v_archive_event_id is not null
              and m.archived_by_event_id = v_archive_event_id
            )
            or (
              v_archive_event_id is null
              and (
                v_restore_cutoff is null
                or m.ends_at >= v_restore_cutoff - interval '5 seconds'
              )
            )
          )
        )
      )
    order by
      m.group_id,
      m.ends_at desc nulls last,
      m.starts_at desc nulls last,
      m.updated_at desc nulls last,
      m.created_at desc nulls last,
      m.id
  loop
    if exists (
      select 1
      from public.memberships current_membership
      where current_membership.person_id = p_person_id
        and current_membership.church_id = p_church_id
        and current_membership.department_id = p_department_id
        and current_membership.group_id is not distinct from v_selected_membership.group_id
        and current_membership.status = 'active'
    ) then
      continue;
    end if;

    v_directory_id := null;
    if v_selected_membership.legacy_member_directory_id is not null
       and exists (
         select 1
         from public.member_directory md
         where md.id = v_selected_membership.legacy_member_directory_id
           and md.person_id = p_person_id
           and md.church_id = p_church_id
           and md.department_id = p_department_id
       )
    then
      v_directory_id := v_selected_membership.legacy_member_directory_id;
    end if;

    -- Re-home the directory pointer to the new current period.  If another
    -- active row already owns that pointer, the direct person directory
    -- resolver below still rebuilds the projection without violating its
    -- compatibility uniqueness key.
    if v_directory_id is not null
       and exists (
         select 1
         from public.memberships current_membership
         where current_membership.id <> v_selected_membership.id
           and current_membership.person_id = p_person_id
           and current_membership.church_id = p_church_id
           and current_membership.department_id = p_department_id
           and current_membership.legacy_member_directory_id = v_directory_id
           and current_membership.status = 'active'
       )
    then
      v_directory_id := null;
    end if;

    if v_directory_id is not null then
      update public.memberships
      set legacy_member_directory_id = null
      where id = v_selected_membership.id
        and legacy_member_directory_id = v_directory_id;
    end if;

    insert into public.memberships (
      person_id,
      church_id,
      department_id,
      group_id,
      role,
      status,
      starts_at,
      ends_at,
      legacy_member_directory_id,
      archived_by_event_id,
      restored_by_event_id
    )
    values (
      p_person_id,
      p_church_id,
      p_department_id,
      v_selected_membership.group_id,
      v_selected_membership.role,
      'active',
      v_now,
      null,
      v_directory_id,
      null,
      v_restore_event_id
    );
  end loop;

  with ranked_active_memberships as (
    select
      m.id,
      row_number() over (
        partition by m.group_id
        order by
          (directory.is_active is true) desc,
          m.starts_at desc nulls last,
          m.updated_at desc nulls last,
          m.created_at desc
      ) as active_rank
    from public.memberships m
    left join lateral (
      select md.id, md.is_active
      from public.member_directory md
      where md.person_id = m.person_id
        and md.church_id = m.church_id
        and md.department_id = m.department_id
      order by
        (md.id = m.legacy_member_directory_id) desc,
        (md.is_active is true) desc,
        md.created_at desc nulls last,
        md.id
      limit 1
    ) directory on true
    where m.person_id = p_person_id
      and m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status = 'active'
      and m.group_id is not null
  )
  update public.memberships m
  set status = 'inactive',
      ends_at = case
        when m.starts_at is null then coalesce(m.ends_at, v_now)
        else greatest(coalesce(m.ends_at, v_now), m.starts_at)
      end,
      updated_at = v_now
  from ranked_active_memberships ranked
  where m.id = ranked.id
    and ranked.active_rank > 1;

  select exists (
    select 1
    from public.memberships m
    where m.person_id = p_person_id
      and m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status = 'active'
      and m.group_id is not null
  )
  into v_has_active_memberships;

  update public.member_directory md
  set group_name = null
  where md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = false
    and md.group_name is not null
    and md.person_id = p_person_id;

  update public.member_directory md
  set is_active = true,
      left_at = null,
      department_id = canonical.department_id,
      group_name = canonical.group_name,
      role_in_group = coalesce(canonical.role, md.role_in_group, 'member')
  from (
    select distinct on (m.group_id)
      directory.id as resolved_member_directory_id,
      m.department_id,
      g.name as group_name,
      m.role
    from public.memberships m
    join public.groups g
      on g.id = m.group_id
     and g.church_id = m.church_id
    left join lateral (
      select md.id, md.is_active
      from public.member_directory md
      where md.person_id = m.person_id
        and md.church_id = m.church_id
        and md.department_id = m.department_id
      order by
        (md.id = m.legacy_member_directory_id) desc,
        (md.is_active is true) desc,
        md.created_at desc nulls last,
        md.id
      limit 1
    ) directory on true
    where m.person_id = p_person_id
      and m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status = 'active'
      and m.group_id is not null
      and directory.id is not null
    order by
      m.group_id,
      (directory.is_active is true) desc,
      m.starts_at desc nulls last,
      m.updated_at desc nulls last,
      m.created_at desc
  ) canonical
  where md.id = canonical.resolved_member_directory_id;

  if v_has_active_memberships = false then
    update public.member_directory md
    set is_active = true,
        left_at = null,
        department_id = p_department_id,
        group_name = null,
        role_in_group = coalesce(md.role_in_group, 'member')
    where md.id = (
      select md2.id
      from public.member_directory md2
      where md2.person_id = p_person_id
        and md2.church_id = p_church_id
        and md2.department_id = p_department_id
      order by md2.left_at desc nulls last, md2.created_at desc
      limit 1
    );
  end if;

  return query
  select md.id
  from public.member_directory md
  where md.person_id = p_person_id
    and md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = true;
end;
$function$;

CREATE OR REPLACE FUNCTION public.set_person_department_active_status(p_person_id uuid, p_church_id uuid, p_department_id uuid, p_is_active boolean)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamp with time zone := now();
  v_archive_event_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' and not (
    auth.uid() is not null and (
      coalesce(public.check_is_master(), false)
      or coalesce(public.is_admin_approved(p_church_id), false)
    )
  ) then raise exception using errcode='42501',message='Approved church administrator required.'; end if;
  if not exists(select 1 from public.departments d where d.id=p_department_id and d.church_id=p_church_id) then
    raise exception using errcode='23514',message='Department belongs to another church.';
  end if;

  if p_person_id is null then
    raise exception 'person_id is required.';
  end if;

  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(
      format('person-department-lifecycle:%s:%s:%s', p_person_id, p_church_id, p_department_id),
      0
    )
  );

  if coalesce(p_is_active, true) = true then
    return query
    select *
    from public.restore_person_department_affiliation(
      p_person_id,
      p_church_id,
      p_department_id,
      null::uuid[]
    );
    return;
  end if;

  insert into public.person_department_lifecycle_events (
    person_id,
    church_id,
    department_id,
    action,
    occurred_at,
    metadata
  )
  values (
    p_person_id,
    p_church_id,
    p_department_id,
    'archive',
    v_now,
    jsonb_build_object('source', 'set_person_department_active_status')
  )
  returning id into v_archive_event_id;

  update public.memberships
  set status = 'inactive',
      ends_at = case
        when starts_at is null then coalesce(ends_at, v_now)
        else greatest(coalesce(ends_at, v_now), starts_at)
      end,
      updated_at = v_now,
      archived_by_event_id = v_archive_event_id,
      restored_by_event_id = null
  where person_id = p_person_id
    and church_id = p_church_id
    and department_id = p_department_id
    and status = 'active';

  update public.member_directory md
  set is_active = false,
      left_at = coalesce(left_at, v_now)
  where md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.person_id = p_person_id;

  return query
  select md.id
  from public.member_directory md
  where md.person_id = p_person_id
    and md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = true;
end;
$function$
;


-- canonical_erasure_transfer_without_group_members.sql
-- Apply with canonical directory/lifecycle migration; legacy table retirement follows.

CREATE OR REPLACE FUNCTION public.erase_account_database(p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE job private.account_erasure_jobs; family uuid;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Erasure worker only.'; END IF;
 SELECT * INTO job FROM private.account_erasure_jobs WHERE request_id=p_request_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Prepared erasure job required.'; END IF;
 IF job.phase<>'prepared' THEN RETURN to_jsonb(job); END IF;
 IF EXISTS(SELECT 1 FROM auth.sessions WHERE user_id=job.user_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Revoke all sessions before erasure.';
 END IF;
 IF EXISTS(SELECT 1 FROM storage.objects WHERE owner_id=job.user_id::text OR owner=job.user_id OR (bucket_id='avatars' AND starts_with(name,job.user_id::text||'_')))
 OR EXISTS(SELECT 1 FROM storage.objects o JOIN jsonb_to_recordset(job.storage_objects) AS planned(bucket_id text,name text) ON planned.bucket_id=o.bucket_id AND planned.name=o.name) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove Storage objects through Storage API before erasure.';
 END IF;
 PERFORM 1 FROM public.profiles WHERE id=job.user_id FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.profiles WHERE id=job.user_id AND (coalesce(is_master,false) OR role::text IN ('admin','master'))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Administrator handoff required.';
 END IF;
 IF EXISTS(SELECT 1 FROM public.profiles WHERE person_id=job.person_id AND id<>job.user_id)
 OR EXISTS(SELECT 1 FROM public.member_directory WHERE person_id=job.person_id AND profile_id IS NOT NULL AND profile_id<>job.user_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person ownership changed; review required.';
 END IF;
 SELECT family_id INTO family FROM public.profiles WHERE id=job.user_id;
 -- Delete the subject's records; prayers authored for other people stay intact.
 DELETE FROM public.prayer_entries WHERE person_id=job.person_id
   OR (person_id IS NULL AND (member_id=job.user_id OR directory_member_id=ANY(job.directory_ids)));
 DELETE FROM public.attendance WHERE person_id=job.person_id
   OR (person_id IS NULL AND (directory_member_id=ANY(job.directory_ids) OR group_member_id=ANY(job.group_member_ids)));
 DELETE FROM public.attendance_roster_snapshot_events WHERE person_id=job.person_id
   OR "before"->>'person_id'=job.person_id::text OR "after"->>'person_id'=job.person_id::text;
 DELETE FROM public.attendance_roster_snapshot_members WHERE person_id=job.person_id;
 UPDATE public.attendance_roster_snapshot_events SET created_by=NULL WHERE created_by=job.user_id;

 DELETE FROM public.member_directory WHERE id=ANY(job.directory_ids);
 DELETE FROM public.memberships WHERE person_id=job.person_id;
 DELETE FROM private.person_church_transfer_events WHERE person_id=job.person_id;
 UPDATE private.person_church_transfer_events SET actor_id=NULL WHERE actor_id=job.user_id;
 DELETE FROM public.fcm_tokens WHERE user_id=job.user_id;
 UPDATE public.no_meeting_days SET created_by=NULL WHERE created_by=job.user_id;
 -- Prevent profile FK updates from rehydrating a person while erasing it.
 DELETE FROM public.profiles WHERE id=job.user_id;
 DELETE FROM public.people WHERE id=job.person_id;
 IF family IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.profiles WHERE family_id=family) THEN
  DELETE FROM public.families f WHERE f.id=family AND NOT EXISTS(SELECT 1 FROM public.member_directory md WHERE md.family_name=f.name AND md.church_id=f.church_id);
 END IF;
 DELETE FROM public.phone_verifications WHERE user_id=job.user_id;
 DELETE FROM private.verified_phone_claims WHERE user_id=job.user_id;
 DELETE FROM public.user_policy_consents WHERE user_id=job.user_id;
 UPDATE private.account_erasure_jobs SET phase='database_erased',updated_at=clock_timestamp() WHERE request_id=job.request_id RETURNING * INTO job;
 RETURN to_jsonb(job);
END;
$function$;

CREATE OR REPLACE FUNCTION public.prepare_account_erasure(p_request_id uuid, p_user_id uuid, p_session_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE req public.account_deletion_requests; account public.profiles; job private.account_erasure_jobs; person_ids uuid[];
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Erasure worker only.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM private.account_erasure_deployment WHERE ready) THEN RAISE EXCEPTION USING ERRCODE='55000',MESSAGE='Erasure worker installation is not ready.'; END IF;
 PERFORM 1 FROM auth.users WHERE id=p_user_id FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM public.service_policy_versions WHERE is_current AND publication_ready)
   AND NOT EXISTS(SELECT 1 FROM auth.users WHERE id=p_user_id AND raw_app_meta_data->>'groo_erasure_test'='true') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Draft erasure only accepts synthetic accounts.';
 END IF;
 SELECT * INTO req FROM public.account_deletion_requests WHERE id=p_request_id AND user_id=p_user_id FOR UPDATE;
 IF NOT FOUND OR req.status NOT IN ('requested','needs_handoff','processing') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Active own deletion request required.';
 END IF;
 -- A previous plan is not proof of current ownership. After an explicit
 -- service-side handoff, discard transferred objects before resuming deletion.
 UPDATE private.account_erasure_jobs saved
 SET storage_objects=(
  SELECT coalesce(jsonb_agg(planned.object),'[]'::jsonb)
  FROM jsonb_array_elements(saved.storage_objects) AS planned(object)
  WHERE EXISTS(SELECT 1 FROM storage.objects current_object
    WHERE current_object.bucket_id=planned.object->>'bucket_id'
      AND current_object.name=planned.object->>'name'
      AND (current_object.owner_id=p_user_id::text OR current_object.owner=p_user_id
        OR (current_object.bucket_id='avatars' AND current_object.owner_id IS NULL
          AND current_object.owner IS NULL AND starts_with(current_object.name,p_user_id::text||'_'))))
 ),updated_at=clock_timestamp()
 WHERE saved.request_id=p_request_id AND saved.phase='prepared';
 -- A service-role worker bypasses Storage RLS. Do not erase church media or
 -- another person's inquiry replies merely because the uploader has left office.
 -- Also inspect saved plans: ownership transfer cannot authorize an old plan.
 IF EXISTS(
  SELECT 1 FROM storage.objects object
  WHERE (object.owner_id=p_user_id::text OR object.owner=p_user_id
    OR EXISTS(SELECT 1 FROM private.account_erasure_jobs saved,
      jsonb_to_recordset(saved.storage_objects) AS planned(bucket_id text,name text)
      WHERE saved.request_id=p_request_id AND planned.bucket_id=object.bucket_id AND planned.name=object.name))
    AND (object.bucket_id NOT IN ('avatars','inquiry_images')
      OR (object.bucket_id='inquiry_images' AND split_part(object.name,'/',1)<>p_user_id::text))
 ) THEN
  UPDATE public.account_deletion_requests
  SET status=CASE WHEN EXISTS(SELECT 1 FROM private.account_erasure_jobs WHERE request_id=p_request_id)
    THEN 'processing' ELSE 'needs_handoff' END,updated_at=clock_timestamp()
  WHERE id=p_request_id;
  RETURN jsonb_build_object('phase','needs_handoff','request_id',p_request_id);
 END IF;
 SELECT * INTO job FROM private.account_erasure_jobs WHERE request_id=p_request_id;
 IF FOUND THEN
  UPDATE public.account_deletion_requests SET status='processing',updated_at=clock_timestamp() WHERE id=p_request_id;
  IF job.phase='prepared' THEN
   UPDATE private.account_erasure_jobs j SET storage_objects=(
    SELECT coalesce(jsonb_agg(DISTINCT object),'[]') FROM (
     SELECT value AS object FROM jsonb_array_elements(j.storage_objects)
     UNION SELECT jsonb_build_object('bucket_id',bucket_id,'name',name) FROM storage.objects
      WHERE owner_id=p_user_id::text OR owner=p_user_id OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'))
    ) pending
   ),updated_at=clock_timestamp() WHERE request_id=p_request_id RETURNING * INTO job;
  END IF;
  RETURN to_jsonb(job);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM auth.sessions WHERE id=p_session_id AND user_id=p_user_id AND created_at>now()-interval '15 minutes') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Recent sign-in required.';
 END IF;
 SELECT * INTO account FROM public.profiles WHERE id=p_user_id FOR UPDATE;
 IF coalesce(account.is_master,false) OR account.role::text IN ('admin','master') THEN
  UPDATE public.account_deletion_requests SET status='needs_handoff',updated_at=clock_timestamp() WHERE id=p_request_id;
  RETURN jsonb_build_object('phase','needs_handoff','request_id',p_request_id);
 END IF;
 SELECT array_agg(DISTINCT id) INTO person_ids FROM (
  SELECT id FROM public.people WHERE primary_profile_id=p_user_id
  UNION SELECT person_id FROM public.profiles WHERE id=p_user_id AND person_id IS NOT NULL
  UNION SELECT person_id FROM public.member_directory WHERE profile_id=p_user_id AND person_id IS NOT NULL
 ) ids;
 IF coalesce(cardinality(person_ids),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting person links require review before erasure.';
 END IF;
 job.person_id:=person_ids[1];
 IF job.person_id IS NOT NULL AND (
  EXISTS(SELECT 1 FROM public.profiles WHERE person_id=job.person_id AND id<>p_user_id)
  OR EXISTS(SELECT 1 FROM public.people WHERE id=job.person_id AND primary_profile_id IS NOT NULL AND primary_profile_id<>p_user_id)
  OR EXISTS(SELECT 1 FROM public.member_directory WHERE person_id=job.person_id AND profile_id IS NOT NULL AND profile_id<>p_user_id)
 ) THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Another account is linked to this person; review required.'; END IF;
 SELECT coalesce(array_agg(id),'{}') INTO job.directory_ids FROM public.member_directory WHERE person_id=job.person_id OR profile_id=p_user_id;
 job.group_member_ids := '{}'::uuid[];
 -- Refuse contradictory legacy snapshots instead of guessing ownership.
 IF EXISTS(SELECT 1 FROM public.prayer_entries WHERE (member_id=p_user_id OR directory_member_id=ANY(job.directory_ids)) AND person_id IS NOT NULL AND person_id IS DISTINCT FROM job.person_id)
 OR EXISTS(SELECT 1 FROM public.attendance WHERE (directory_member_id=ANY(job.directory_ids) OR group_member_id=ANY(job.group_member_ids)) AND person_id IS NOT NULL AND person_id IS DISTINCT FROM job.person_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting record ownership requires review.';
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('bucket_id',bucket_id,'name',name)),'[]') INTO job.storage_objects
 FROM storage.objects WHERE owner_id=p_user_id::text OR owner=p_user_id
   OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'));
 INSERT INTO private.account_erasure_jobs(request_id,user_id,person_id,directory_ids,group_member_ids,storage_objects)
 VALUES(p_request_id,p_user_id,job.person_id,job.directory_ids,job.group_member_ids,job.storage_objects) RETURNING * INTO job;
 UPDATE public.account_deletion_requests SET status='processing',updated_at=clock_timestamp() WHERE id=p_request_id;
 RETURN to_jsonb(job);
END;
$function$;

CREATE OR REPLACE FUNCTION public.transfer_person_to_church(p_person_id uuid, p_destination_church_id uuid, p_destination_department_id uuid, p_destination_group_id uuid DEFAULT NULL::uuid, p_reason text DEFAULT NULL::text)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_person public.people%rowtype;
 v_profile public.profiles%rowtype;
 v_source uuid;
 v_source_churches uuid[];
 v_group_name text;
 v_prior_memberships jsonb;
 v_result public.member_directory;
 v_now timestamptz:=now();
 v_week date:=(now() AT TIME ZONE 'Asia/Seoul')::date-extract(dow FROM now() AT TIME ZONE 'Asia/Seoul')::integer;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' AND NOT coalesce(public.check_is_master(),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Only the platform administrator can transfer a person between churches.';
 END IF;
 IF nullif(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A transfer reason is required'; END IF;
 SELECT * INTO v_person FROM public.people WHERE id=p_person_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Person not found'; END IF;
 -- The person's church_id is a nullable compatibility cache, not the source
 -- of affiliation truth. Require current periods and explicit projections to
 -- agree; never guess from names, phone numbers or the cached church.
 SELECT array_agg(DISTINCT source.church_id) INTO v_source_churches FROM (
  SELECT m.church_id FROM public.memberships m WHERE m.person_id=p_person_id
   AND m.starts_at<=v_now AND (m.ends_at IS NULL OR m.ends_at>v_now)
   AND m.status IN ('active','inactive')
  UNION
  SELECT d.church_id FROM public.member_directory d WHERE d.person_id=p_person_id
   AND d.is_active IS NOT FALSE
  UNION
  SELECT p.church_id FROM public.profiles p WHERE (p.person_id=p_person_id OR p.id=v_person.primary_profile_id)
   AND p.church_id IS NOT NULL
 ) source WHERE source.church_id IS NOT NULL;
 IF coalesce(cardinality(v_source_churches),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Resolve conflicting current church affiliations before transferring';
 END IF;
 v_source:=v_source_churches[1];
 IF v_source=p_destination_church_id THEN RAISE EXCEPTION 'The person already belongs to the destination church'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.departments WHERE id=p_destination_department_id AND church_id=p_destination_church_id AND is_active IS NOT FALSE) THEN
  RAISE EXCEPTION 'Destination department is not active in the destination church';
 END IF;
 IF p_destination_group_id IS NOT NULL THEN
  SELECT name INTO v_group_name FROM public.groups WHERE id=p_destination_group_id
   AND church_id=p_destination_church_id AND department_id=p_destination_department_id AND is_active IS NOT FALSE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Destination group is not active in the destination department'; END IF;
 END IF;
 IF (SELECT count(*) FROM public.profiles WHERE person_id=p_person_id OR id=v_person.primary_profile_id)>1 THEN RAISE EXCEPTION 'Resolve multiple linked accounts before transferring'; END IF;
 SELECT * INTO v_profile FROM public.profiles WHERE person_id=p_person_id OR id=v_person.primary_profile_id FOR UPDATE;
 IF FOUND AND v_profile.person_id IS NOT NULL AND v_profile.person_id<>p_person_id THEN
  RAISE EXCEPTION 'Conflicting canonical account link';
 END IF;
 IF FOUND AND (v_profile.is_master OR v_profile.admin_status='approved') THEN
  RAISE EXCEPTION 'Revoke church administrator authority before transferring this account';
 END IF;
 IF EXISTS(SELECT 1 FROM public.regrouping_plan_assignments a JOIN public.regrouping_seasons s ON s.id=a.season_id
   WHERE a.person_id=p_person_id AND s.church_id=v_source AND coalesce(a.starts_week_date,s.effective_week_date)>v_week) THEN
  RAISE EXCEPTION 'Remove future source-church season assignments before transferring';
 END IF;
 -- Lock the affected legacy projections while canonical history is transitioned.
 PERFORM 1 FROM public.member_directory WHERE person_id=p_person_id FOR UPDATE;
 PERFORM 1 FROM public.memberships WHERE person_id=p_person_id FOR UPDATE;
 SELECT coalesce(jsonb_agg(to_jsonb(m)),'[]'::jsonb) INTO v_prior_memberships
 FROM public.memberships m WHERE m.person_id=p_person_id;
 -- Existing projection guards still read this cache. Derive it from the
 -- validated source before touching legacy rows, within the same transaction.
 UPDATE public.people SET church_id=v_source WHERE id=p_person_id
  AND church_id IS DISTINCT FROM v_source;
 UPDATE public.member_directory SET is_active=false,left_at=coalesce(left_at,v_now),profile_id=NULL,is_linked=false
 WHERE person_id=p_person_id AND church_id=v_source;

 -- Legacy projection triggers may have created an inactive directory-only row.
 -- Drop only rows created during this transition, then restore original historical fields.
 DELETE FROM public.memberships m WHERE m.person_id=p_person_id
 AND NOT EXISTS(SELECT 1 FROM jsonb_populate_recordset(NULL::public.memberships,v_prior_memberships) old WHERE old.id=m.id);
 UPDATE public.memberships m SET
  status=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN 'ended' ELSE old.status END,
  starts_at=old.starts_at,
  ends_at=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN greatest(old.starts_at,v_now) ELSE old.ends_at END,
  group_id=old.group_id,department_id=old.department_id,role=old.role,
  legacy_member_directory_id=old.legacy_member_directory_id,
  updated_at=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN v_now ELSE old.updated_at END
 FROM jsonb_populate_recordset(NULL::public.memberships,v_prior_memberships) old WHERE m.id=old.id;
 UPDATE public.regrouping_plan_assignments a SET ends_week_date=v_week,updated_at=v_now
 FROM public.regrouping_seasons s WHERE s.id=a.season_id AND a.person_id=p_person_id AND s.church_id=v_source
 AND coalesce(a.starts_week_date,s.effective_week_date)<=v_week AND (a.ends_week_date IS NULL OR a.ends_week_date>v_week);
 UPDATE public.people SET church_id=p_destination_church_id,updated_at=v_now WHERE id=p_person_id;
 IF v_profile.id IS NOT NULL THEN
  UPDATE public.profiles SET person_id=p_person_id,church_id=p_destination_church_id,department_id=p_destination_department_id,
   role='member',admin_status=NULL,family_id=NULL,spouse_id=NULL,notes=NULL,children_info=NULL,wedding_anniversary=NULL
  WHERE id=v_profile.id;
 END IF;
 -- A transfer always starts a new period. The general upsert may reuse an old
 -- directory projection when returning to the same church/group, reopening its
 -- ended membership through compatibility triggers and destroying the gap.
 INSERT INTO public.member_directory(
  church_id,department_id,full_name,phone,group_name,role_in_group,
  profile_id,person_id,is_linked,is_active,joined_at,left_at)
 VALUES(p_destination_church_id,p_destination_department_id,
  v_person.display_name,v_person.normalized_phone,v_group_name,'member',
  v_profile.id,p_person_id,v_profile.id IS NOT NULL,true,v_now,NULL)
 RETURNING * INTO v_result;
 INSERT INTO private.person_church_transfer_events(person_id,from_church_id,to_church_id,actor_id,reason)
 VALUES(p_person_id,v_source,p_destination_church_id,auth.uid(),btrim(p_reason));
 RETURN v_result;
END;
$function$;

-- retire_group_members_table.sql
-- Requires canonical permission, directory, lifecycle, account and erasure writers.
-- The private backup stays on the same database and is inaccessible to clients.

LOCK TABLE public.group_members,public.memberships,public.attendance IN ACCESS EXCLUSIVE MODE;
DO $$ BEGIN
  IF to_regclass('private.retired_group_members_backup') IS NOT NULL THEN
    RAISE EXCEPTION 'Retirement backup already exists; inspect before applying';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname IN ('public','private') AND p.prokind='f'
      AND p.proname NOT IN ('sync_directory_to_group_members',
        'phase2_end_membership_on_group_member_delete','phase2_sync_group_member',
        'guard_group_member_authority','guard_group_member_directory_reference')
      AND p.prosrc ~* '\m(from|join|update|into)\s+(public\.)?group_members\M'
  ) THEN RAISE EXCEPTION 'A live SQL writer or reader still depends on group_members'; END IF;
  IF EXISTS (
    SELECT 1 FROM public.group_members gm
    WHERE NOT EXISTS (SELECT 1 FROM public.memberships m WHERE m.legacy_group_member_id=gm.id)
  ) THEN RAISE EXCEPTION 'Legacy membership without canonical history; refusing retirement'; END IF;
  IF EXISTS (
    SELECT 1 FROM public.group_members gm
    JOIN public.memberships m ON m.legacy_group_member_id=gm.id
    LEFT JOIN public.member_directory md ON md.id=gm.member_directory_id
    WHERE m.group_id IS DISTINCT FROM gm.group_id
      OR (md.person_id IS NOT NULL AND m.person_id IS DISTINCT FROM md.person_id)
  ) THEN RAISE EXCEPTION 'Legacy membership identity differs from canonical history'; END IF;
END $$;
CREATE TABLE private.retired_group_members_backup AS TABLE public.group_members;
ALTER TABLE private.retired_group_members_backup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.retired_group_members_backup FROM PUBLIC,anon,authenticated,service_role;
COMMENT ON TABLE private.retired_group_members_backup IS
  'Privileged rollback evidence for retired duplicate group membership rows. No client access.';
DO $$ BEGIN
  IF EXISTS ((SELECT * FROM public.group_members EXCEPT SELECT * FROM private.retired_group_members_backup)
      UNION ALL (SELECT * FROM private.retired_group_members_backup EXCEPT SELECT * FROM public.group_members))
  THEN RAISE EXCEPTION 'Retirement backup differs from source'; END IF;
END $$;
ALTER TABLE public.attendance DROP CONSTRAINT attendance_group_member_id_fkey;
ALTER TABLE public.memberships DROP CONSTRAINT memberships_legacy_group_member_id_fkey;
DROP TABLE public.group_members RESTRICT;
DROP FUNCTION public.sync_directory_to_group_members() RESTRICT;
DROP FUNCTION public.phase2_end_membership_on_group_member_delete() RESTRICT;
DROP FUNCTION public.phase2_sync_group_member() RESTRICT;
DROP FUNCTION public.guard_group_member_authority() RESTRICT;
DROP FUNCTION public.guard_group_member_directory_reference() RESTRICT;
COMMENT ON COLUMN public.memberships.legacy_group_member_id IS
  'Historical import reference only. No live table or authority; mapping retained in private retirement backup.';
COMMENT ON COLUMN public.attendance.group_member_id IS
  'Historical import reference only. Current record identity is week/person/recorded_group.';

DO $$ BEGIN
 IF (SELECT people_hash FROM groo_retirement_record_baseline) IS DISTINCT FROM (SELECT md5(string_agg(to_jsonb(p)::text,'' ORDER BY id)) FROM public.people p)
 OR (SELECT memberships_hash FROM groo_retirement_record_baseline) IS DISTINCT FROM (SELECT md5(string_agg(to_jsonb(m)::text,'' ORDER BY id)) FROM public.memberships m)
 OR (SELECT prayers_hash FROM groo_retirement_record_baseline) IS DISTINCT FROM (SELECT md5(string_agg(to_jsonb(p)::text,'' ORDER BY id)) FROM public.prayer_entries p)
 OR (SELECT attendance_hash FROM groo_retirement_record_baseline) IS DISTINCT FROM (SELECT md5(string_agg(to_jsonb(a)::text,'' ORDER BY id)) FROM public.attendance a)
 THEN RAISE EXCEPTION 'Canonical source data changed during retirement'; END IF;
END $$;
COMMIT;
