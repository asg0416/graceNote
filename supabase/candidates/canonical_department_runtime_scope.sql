-- Department-aware authority cutover for the seven requested runtime names.
-- This candidate does not change can_manage_department(), private unchecked
-- writers, tables, policies, or any other runtime function.
BEGIN;

DO $guard$
BEGIN
  IF to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'can_manage_department(uuid, uuid) must be installed before this candidate.';
  END IF;

  IF to_regprocedure('public.create_regrouping_season(uuid,uuid,text,date)') IS NULL
     OR to_regprocedure('public.create_regrouping_season(uuid,uuid,text,date,date)') IS NULL
     OR to_regprocedure('public.register_current_regrouping_season(uuid,uuid,text,date)') IS NULL
     OR to_regprocedure('public.register_current_regrouping_season(uuid,uuid,text,date,date)') IS NULL
     OR to_regprocedure('public.restore_person_department_affiliation(uuid,uuid,uuid,uuid[])') IS NULL
     OR to_regprocedure('public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb)') IS NULL
     OR to_regprocedure('public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb,date)') IS NULL
     OR to_regprocedure('public.rename_member_directory_group_assignments(uuid,uuid,text,text)') IS NULL
     OR to_regprocedure('public.set_person_department_active_status(uuid,uuid,uuid,boolean)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'One or more targeted runtime overloads are missing.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.create_regrouping_season(p_church_id uuid, p_department_id uuid, p_title text, p_effective_week_date date)
 RETURNS uuid
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select public.create_regrouping_season(
    p_church_id,
    p_department_id,
    p_title,
    p_effective_week_date,
    null::date
  );
$function$;

CREATE OR REPLACE FUNCTION public.create_regrouping_season(p_church_id uuid, p_department_id uuid, p_title text, p_effective_week_date date, p_end_week_date date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season_id uuid;
  v_title text := nullif(btrim(p_title), '');
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if not exists (
    select 1
    from public.departments d
    where d.id = p_department_id
      and d.church_id = p_church_id
  ) then
    raise exception 'department does not belong to church.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
  ) then
    raise exception 'not allowed to create regrouping season.';
  end if;

  if v_title is null then
    raise exception 'title is required.';
  end if;

  if p_effective_week_date is null then
    raise exception 'effective_week_date is required.';
  end if;

  if extract(dow from p_effective_week_date)::integer <> 0 then
    raise exception 'effective_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and extract(dow from p_end_week_date)::integer <> 0 then
    raise exception 'end_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and p_end_week_date < p_effective_week_date then
    raise exception 'end_week_date must be on or after effective_week_date.';
  end if;

  insert into public.regrouping_seasons (
    church_id,
    department_id,
    title,
    effective_week_date,
    end_week_date,
    created_by
  )
  values (
    p_church_id,
    p_department_id,
    v_title,
    p_effective_week_date,
    p_end_week_date,
    auth.uid()
  )
  returning id into v_season_id;

  return v_season_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.register_current_regrouping_season(p_church_id uuid, p_department_id uuid, p_title text, p_effective_week_date date)
 RETURNS uuid
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select public.register_current_regrouping_season(
    p_church_id,
    p_department_id,
    p_title,
    p_effective_week_date,
    null::date
  );
$function$;

CREATE OR REPLACE FUNCTION public.register_current_regrouping_season(p_church_id uuid, p_department_id uuid, p_title text, p_effective_week_date date, p_end_week_date date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season_id uuid;
  v_title text := nullif(btrim(p_title), '');
  v_group_count integer := 0;
  v_assignment_count integer := 0;
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if not exists (
    select 1
    from public.departments d
    where d.id = p_department_id
      and d.church_id = p_church_id
  ) then
    raise exception 'department does not belong to church.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
  ) then
    raise exception 'not allowed to register regrouping season.';
  end if;

  if v_title is null then
    raise exception 'title is required.';
  end if;

  if p_effective_week_date is null then
    raise exception 'effective_week_date is required.';
  end if;

  if extract(dow from p_effective_week_date)::integer <> 0 then
    raise exception 'effective_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and extract(dow from p_end_week_date)::integer <> 0 then
    raise exception 'end_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and p_end_week_date < p_effective_week_date then
    raise exception 'end_week_date must be on or after effective_week_date.';
  end if;

  if exists (
    select 1
    from public.regrouping_seasons s
    where s.church_id = p_church_id
      and s.department_id = p_department_id
      and s.status = 'applied'
      and s.effective_week_date <= p_effective_week_date
      and (s.end_week_date is null or s.end_week_date >= p_effective_week_date)
  ) then
    raise exception 'an applied regrouping season already covers this week.';
  end if;

  select count(*)
  into v_group_count
  from public.groups g
  where g.church_id = p_church_id
    and g.department_id = p_department_id
    and g.is_active is not false;

  select count(*)
  into v_assignment_count
  from public.memberships m
  where m.church_id = p_church_id
    and m.department_id = p_department_id
    and m.status = 'active';

  if v_group_count = 0 and v_assignment_count = 0 then
    raise exception 'there is no active grouping to register.';
  end if;

  insert into public.regrouping_seasons (
    church_id,
    department_id,
    title,
    status,
    effective_week_date,
    end_week_date,
    created_by,
    applied_by,
    applied_at
  )
  values (
    p_church_id,
    p_department_id,
    v_title,
    'applied',
    p_effective_week_date,
    p_end_week_date,
    auth.uid(),
    auth.uid(),
    now()
  )
  returning id into v_season_id;

  insert into public.regrouping_plan_groups (
    season_id,
    source_group_id,
    name,
    color_hex,
    sort_order,
    leader_person_id,
    starts_week_date,
    ends_week_date
  )
  select
    v_season_id,
    g.id,
    g.name,
    g.color_hex,
    row_number() over (order by lower(g.name), g.created_at, g.id)::integer - 1,
    (
      select lm.person_id
      from public.memberships lm
      where lm.church_id = p_church_id
        and lm.department_id = p_department_id
        and lm.group_id = g.id
        and lm.status = 'active'
        and lm.role = 'leader'
      order by lm.updated_at desc nulls last, lm.starts_at desc nulls last, lm.id
      limit 1
    ),
    greatest(coalesce(public.phase3_week_start(g.active_from), p_effective_week_date), p_effective_week_date),
    p_end_week_date
  from public.groups g
  where g.church_id = p_church_id
    and g.department_id = p_department_id
    and g.is_active is not false
  order by lower(g.name), g.created_at, g.id;

  insert into public.regrouping_plan_assignments (
    season_id,
    plan_group_id,
    person_id,
    role_in_group,
    sort_order,
    source_membership_id,
    source_member_directory_id,
    starts_week_date,
    ends_week_date
  )
  with ranked_memberships as (
    select
      m.*,
      row_number() over (
        partition by m.person_id, m.group_id
        order by m.updated_at desc nulls last, m.starts_at desc nulls last, m.id
      ) as duplicate_rank
    from public.memberships m
    where m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status = 'active'
  ),
  canonical_memberships as (
    select *
    from ranked_memberships
    where duplicate_rank = 1
  ),
  mapped_memberships as (
    select
      cm.id as membership_id,
      cm.person_id,
      cm.legacy_member_directory_id,
      case
        when cm.role = 'leader' then 'leader'
        else 'member'
      end as plan_role,
      rpg.id as plan_group_id,
      coalesce(p.display_name, md.full_name, '') as display_name,
      greatest(coalesce(public.phase3_week_start(cm.starts_at::date), p_effective_week_date), p_effective_week_date) as starts_week_date
    from canonical_memberships cm
    left join public.regrouping_plan_groups rpg
      on rpg.season_id = v_season_id
     and rpg.source_group_id = cm.group_id
    left join public.people p on p.id = cm.person_id
    left join public.member_directory md on md.id = cm.legacy_member_directory_id
  )
  select
    v_season_id,
    mapped.plan_group_id,
    mapped.person_id,
    mapped.plan_role,
    row_number() over (
      partition by mapped.plan_group_id
      order by case when mapped.plan_role = 'leader' then 0 else 1 end,
               lower(mapped.display_name),
               mapped.person_id
    )::integer - 1,
    mapped.membership_id,
    mapped.legacy_member_directory_id,
    mapped.starts_week_date,
    p_end_week_date
  from mapped_memberships mapped
  where mapped.person_id is not null
  on conflict do nothing;

  update public.regrouping_seasons
  set updated_at = now()
  where id = v_season_id;

  return v_season_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.rename_member_directory_group_assignments(p_church_id uuid, p_department_id uuid, p_old_group_name text, p_new_group_name text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE changed integer; actual_name text;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' AND (
  auth.uid() IS NULL OR NOT (coalesce(public.check_is_master(),false) OR coalesce(public.can_manage_department(p_church_id, p_department_id),false))
 ) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Approved church administrator required.'; END IF;
 IF p_church_id IS NULL OR p_department_id IS NULL OR NOT EXISTS(
  SELECT 1 FROM public.departments WHERE id=p_department_id AND church_id=p_church_id
 ) OR nullif(btrim(p_old_group_name),'') IS NULL OR nullif(btrim(p_new_group_name),'') IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Valid church, department and group names required.';
 END IF;
 SELECT name INTO actual_name FROM public.groups WHERE church_id=p_church_id AND department_id=p_department_id AND btrim(name)=btrim(p_new_group_name);
 IF actual_name IS NULL OR EXISTS(SELECT 1 FROM public.groups WHERE church_id=p_church_id AND department_id=p_department_id AND btrim(name)=btrim(p_old_group_name) AND btrim(name)<>btrim(p_new_group_name)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Rename the group record before synchronizing its projection.';
 END IF;
 UPDATE public.member_directory SET group_name=actual_name
 WHERE church_id=p_church_id AND department_id=p_department_id
  AND btrim(group_name)=btrim(p_old_group_name) AND is_active IS NOT FALSE;
 GET DIAGNOSTICS changed=ROW_COUNT;
 RETURN changed;
END $function$;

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

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if not (
    coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
  ) then
    raise exception 'not allowed to save regrouping memberships.';
  end if;

  return query
  select saved.member_directory_id
  from public.save_regrouping_memberships_unchecked(
    p_church_id,
    p_department_id,
    p_groups,
    p_assignments
  ) as saved;
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb, p_effective_week_date date)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if not (
    coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
  ) then
    raise exception 'not allowed to save regrouping memberships.';
  end if;

  return query
  select saved.member_directory_id
  from public.save_regrouping_memberships_unchecked(
    p_church_id,
    p_department_id,
    p_groups,
    p_assignments,
    p_effective_week_date
  ) as saved;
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

  return query
  select md.id
  from public.member_directory md
  where md.person_id = p_person_id
    and md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = true;
end;
$function$;

COMMIT;
