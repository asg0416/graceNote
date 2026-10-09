-- Canonical lifecycle restore/status cutover.
-- Decision and return data come from people/memberships.  Legacy
-- member_directory writes remain only as compatibility projection updates.
-- Run after canonical_department_runtime_scope.sql on an isolated database.
BEGIN;

DO $guard$
BEGIN
  IF to_regprocedure('public.restore_person_department_affiliation(uuid,uuid,uuid,uuid[])') IS NULL
     OR to_regprocedure('public.set_person_department_active_status(uuid,uuid,uuid,boolean)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Lifecycle functions must be installed before this candidate.';
  END IF;

  IF to_regclass('public.memberships_active_person_group_unique') IS NULL
     OR to_regclass('public.memberships_active_person_unassigned_unique') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical active membership uniqueness indexes are required.';
  END IF;

  IF to_regprocedure('private.canonical_current_person_church(uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'canonical_current_person_church(uuid) is required for lifecycle scope.';
  END IF;
END
$guard$;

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
      or coalesce(public.can_manage_department(p_church_id, p_department_id), false)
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

  if coalesce(auth.role(), '') <> 'service_role'
     and private.canonical_current_person_church(p_person_id) is distinct from p_church_id then
    raise exception using errcode='42501',message='Person belongs to another church.';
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

    -- The membership pointer is the only legacy identity returned or carried
    -- into a new period.  A canonical-only membership legitimately has NULL
    -- here; never infer a directory row from a person's name or affiliation.
    v_directory_id := v_selected_membership.legacy_member_directory_id;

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

  -- The partial unique indexes on canonical memberships already enforce one
  -- active row per person/group (and one unassigned row per person).  Do not
  -- rank active rows using the legacy projection or close an unrelated period
  -- during restore.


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

  -- Preserve the existing return shape for callers, but source the value
  -- directly from the canonical membership pointer.  NULL pointers are
  -- intentionally omitted for canonical-only memberships.
  return query
  select distinct m.legacy_member_directory_id
  from public.memberships m
  where m.person_id = p_person_id
    and m.church_id = p_church_id
    and m.department_id = p_department_id
    and m.status = 'active'
    and m.legacy_member_directory_id is not null
  order by m.legacy_member_directory_id;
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
      or coalesce(public.can_manage_department(p_church_id, p_department_id), false)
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

  if coalesce(auth.role(), '') <> 'service_role'
     and private.canonical_current_person_church(p_person_id) is distinct from p_church_id then
    raise exception using errcode='42501',message='Person belongs to another church.';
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
        when starts_at is null then least(coalesce(ends_at, v_now), v_now)
        else greatest(least(coalesce(ends_at, v_now), v_now), starts_at)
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

  -- Preserve the existing return shape for callers, but source the value
  -- directly from the canonical membership pointer.  NULL pointers are
  -- intentionally omitted for canonical-only memberships.
  return query
  select distinct m.legacy_member_directory_id
  from public.memberships m
  where m.person_id = p_person_id
    and m.church_id = p_church_id
    and m.department_id = p_department_id
    and m.status = 'active'
    and m.legacy_member_directory_id is not null
  order by m.legacy_member_directory_id;
end;
$function$;

COMMIT;
