-- Remove duplicated member profile reads from season and attendance paths.
BEGIN;

CREATE OR REPLACE FUNCTION public.apply_regrouping_season(p_season_id uuid)
 RETURNS TABLE(created_group_count integer, ended_group_count integer, created_membership_count integer, ended_membership_count integer, affected_person_count integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_groups jsonb := '[]'::jsonb;
  v_assignments jsonb := '[]'::jsonb;
  v_ended_group_count integer := 0;
  v_ended_membership_count integer := 0;
  v_saved_count integer := 0;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id
  for update;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    public.check_is_master()
    or public.is_admin_approved(v_season.church_id)
  ) then
    raise exception 'not allowed to apply regrouping season.';
  end if;

  if v_season.status = 'applied' then
    raise exception 'regrouping season already applied.';
  end if;

  if v_season.status in ('cancelled', 'archived') then
    raise exception 'cancelled or archived regrouping seasons cannot be applied.';
  end if;

  if v_season.effective_week_date > (now() at time zone 'Asia/Seoul')::date then
    raise exception 'future regrouping seasons cannot be applied before the effective week.';
  end if;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', coalesce(rpg.source_group_id::text, 'plan-' || rpg.id::text),
      'source_group_id', rpg.source_group_id,
      'name', rpg.name,
      'color_hex', rpg.color_hex,
      'sort_order', rpg.sort_order,
      'leader_person_id', rpg.leader_person_id
    )
    order by rpg.sort_order, rpg.name
  ), '[]'::jsonb)
  into v_groups
  from public.regrouping_plan_groups rpg
  where rpg.season_id = p_season_id
    and rpg.plan_status = 'active';

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', rpa.source_member_directory_id,
      'group_id', case
        when rpg.id is null then null
        else coalesce(rpg.source_group_id::text, 'plan-' || rpg.id::text)
      end,
      'full_name', coalesce(nullif(md.full_name, ''), nullif(p.display_name, ''), '이름 없음'),
      'phone', coalesce(nullif(md.phone, ''), nullif(p.normalized_phone, ''), ''),
      'role_in_group', case when rpa.role_in_group = 'leader' then 'leader' else 'member' end,
      'family_name', md.family_name,
      'spouse_name', md.spouse_name,
      'children_info', md.children_info,
      'birth_date', md.birth_date,
      'wedding_anniversary', md.wedding_anniversary,
      'notes', md.notes,
      'avatar_url', coalesce(md.avatar_url, account.avatar_url),
      'person_id', rpa.person_id,
      'phase2_person_id', rpa.person_id,
      'phase2_membership_id', rpa.source_membership_id,
      'profile_id', coalesce(md.profile_id, account.id),
      'sort_order', rpa.sort_order
    )
    order by rpg.sort_order nulls last, rpa.sort_order
  ), '[]'::jsonb)
  into v_assignments
  from public.regrouping_plan_assignments rpa
  left join public.regrouping_plan_groups rpg
    on rpg.id = rpa.plan_group_id
   and rpg.plan_status = 'active'
  join public.people p
    on p.id = rpa.person_id
  left join public.member_directory md
    on md.id = rpa.source_member_directory_id
  left join public.profiles account
    on account.id = p.primary_profile_id and account.person_id = p.id
  where rpa.season_id = p_season_id;

  select count(*)::integer
  into v_ended_group_count
  from public.groups g
  where g.church_id = v_season.church_id
    and g.department_id = v_season.department_id
    and g.is_active is not false
    and not exists (
      select 1
      from public.regrouping_plan_groups rpg
      where rpg.season_id = p_season_id
        and rpg.source_group_id = g.id
        and rpg.plan_status = 'active'
    );

  select count(*)::integer
  into v_ended_membership_count
  from public.memberships m
  where m.church_id = v_season.church_id
    and m.department_id = v_season.department_id
    and m.status = 'active'
    and not exists (
      select 1
      from public.regrouping_plan_assignments rpa
      where rpa.season_id = p_season_id
        and rpa.person_id = m.person_id
    );

  with saved as (
    select *
    from public.save_regrouping_memberships(
      v_season.church_id,
      v_season.department_id,
      v_groups,
      v_assignments,
      v_season.effective_week_date
    )
  )
  select count(*)::integer
  into v_saved_count
  from saved;

  update public.regrouping_seasons
  set status = 'applied',
      applied_at = now(),
      applied_by = auth.uid(),
      updated_at = now()
  where id = p_season_id;

  return query
  select
    (
      select count(*)::integer
      from public.regrouping_plan_groups rpg
      where rpg.season_id = p_season_id
        and rpg.source_group_id is null
        and rpg.plan_status = 'active'
    ),
    v_ended_group_count,
    v_saved_count,
    v_ended_membership_count,
    (
      select count(distinct rpa.person_id)::integer
      from public.regrouping_plan_assignments rpa
      where rpa.season_id = p_season_id
    );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.ensure_attendance_roster_snapshot(p_department_id uuid, p_week_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_snapshot_id uuid;
  v_week_date date;
  v_church_id uuid;
  v_season_id uuid;
  v_created boolean := false;
begin
  select w.week_date, d.church_id
    into v_week_date, v_church_id
  from public.weeks w
  join public.departments d on d.id = p_department_id
  where w.id = p_week_id;

  if v_week_date is null or v_church_id is null then
    raise exception 'week or department not found';
  end if;

  if (
    (session_user in ('postgres', 'service_role')
      and coalesce(current_setting('role', true), 'none') in ('none', 'postgres', 'service_role'))
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.is_admin_approved(v_church_id)
    or v_church_id = public.get_my_church_id()
  ) is not true then
    raise exception using errcode = '42501', message = 'not allowed to read attendance roster snapshot';
  end if;

  select s.id
    into v_season_id
  from public.regrouping_seasons s
  where s.church_id = v_church_id
    and s.department_id = p_department_id
    and s.status in ('applied', 'archived')
    and s.effective_week_date <= v_week_date
    and (s.end_week_date is null or s.end_week_date >= v_week_date)
  order by s.effective_week_date desc, s.updated_at desc, s.created_at desc
  limit 1;

  insert into public.attendance_roster_snapshots (
    church_id,
    department_id,
    week_id,
    status,
    source,
    generated_by,
    updated_by
  )
  values (
    v_church_id,
    p_department_id,
    p_week_id,
    'system_generated',
    'auto',
    auth.uid(),
    auth.uid()
  )
  on conflict (department_id, week_id) do update
    set updated_at = public.attendance_roster_snapshots.updated_at
  returning id, (xmax = 0) into v_snapshot_id, v_created;

  if v_created then
    insert into public.attendance_roster_snapshot_events (
      snapshot_id,
      event_type,
      after,
      created_by
    )
    values (
      v_snapshot_id,
      'snapshot_created',
      jsonb_build_object(
        'department_id', p_department_id,
        'week_id', p_week_id,
        'week_date', v_week_date,
        'season_id', v_season_id
      ),
      auth.uid()
    );
  end if;

  if v_season_id is not null then
    with plan_roster as (
      select distinct on (rpa.person_id)
        rpa.person_id,
        rpa.source_membership_id as membership_id,
        rpa.source_member_directory_id as legacy_member_directory_id,
        rpg.source_group_id as group_id,
        rpa.role_in_group as role,
        coalesce(
          nullif(md.full_name, ''),
          nullif(p.display_name, ''),
          nullif(p.display_name, ''),
          '이름 없음'
        ) as display_name,
        rpg.name as group_name
      from public.regrouping_plan_assignments rpa
      join public.regrouping_plan_groups rpg
        on rpg.id = rpa.plan_group_id
       and rpg.season_id = rpa.season_id
      join public.regrouping_seasons s
        on s.id = rpa.season_id
      join public.people p
        on p.id = rpa.person_id
      left join public.member_directory md
        on md.id = rpa.source_member_directory_id
      where rpa.season_id = v_season_id
        and rpa.plan_group_id is not null
        and coalesce(rpg.starts_week_date, s.effective_week_date) <= v_week_date
        and (
          coalesce(rpg.ends_week_date, s.end_week_date) is null
          or coalesce(rpg.ends_week_date, s.end_week_date) >= v_week_date
        )
        and coalesce(rpa.starts_week_date, rpg.starts_week_date, s.effective_week_date) <= v_week_date
        and (
          coalesce(rpa.ends_week_date, rpg.ends_week_date, s.end_week_date) is null
          or coalesce(rpa.ends_week_date, rpg.ends_week_date, s.end_week_date) >= v_week_date
        )
      order by
        rpa.person_id,
        case when rpa.role_in_group = 'leader' then 0 else 1 end,
        rpg.sort_order nulls last,
        rpa.sort_order nulls last,
        rpa.updated_at desc
    )
    delete from public.attendance_roster_snapshot_members sm
    where sm.snapshot_id = v_snapshot_id
      and sm.source = 'auto_membership'
      and sm.attendance_status = 'unknown'
      and (sm.reason is null or sm.reason in ('bulk load missing group rosters', 'load group roster'))
      and not exists (
        select 1
        from plan_roster pr
        where pr.person_id = sm.person_id
      );

    insert into public.attendance_roster_snapshot_members (
      snapshot_id,
      person_id,
      membership_id,
      legacy_member_directory_id,
      group_id,
      role,
      display_name,
      group_name,
      attendance_status,
      included,
      source,
      reason
    )
    with plan_roster as (
      select distinct on (rpa.person_id)
        rpa.person_id,
        rpa.source_membership_id as membership_id,
        rpa.source_member_directory_id as legacy_member_directory_id,
        rpg.source_group_id as group_id,
        rpa.role_in_group as role,
        coalesce(
          nullif(md.full_name, ''),
          nullif(p.display_name, ''),
          nullif(p.display_name, ''),
          '이름 없음'
        ) as display_name,
        rpg.name as group_name
      from public.regrouping_plan_assignments rpa
      join public.regrouping_plan_groups rpg
        on rpg.id = rpa.plan_group_id
       and rpg.season_id = rpa.season_id
      join public.regrouping_seasons s
        on s.id = rpa.season_id
      join public.people p
        on p.id = rpa.person_id
      left join public.member_directory md
        on md.id = rpa.source_member_directory_id
      where rpa.season_id = v_season_id
        and rpa.plan_group_id is not null
        and coalesce(rpg.starts_week_date, s.effective_week_date) <= v_week_date
        and (
          coalesce(rpg.ends_week_date, s.end_week_date) is null
          or coalesce(rpg.ends_week_date, s.end_week_date) >= v_week_date
        )
        and coalesce(rpa.starts_week_date, rpg.starts_week_date, s.effective_week_date) <= v_week_date
        and (
          coalesce(rpa.ends_week_date, rpg.ends_week_date, s.end_week_date) is null
          or coalesce(rpa.ends_week_date, rpg.ends_week_date, s.end_week_date) >= v_week_date
        )
      order by
        rpa.person_id,
        case when rpa.role_in_group = 'leader' then 0 else 1 end,
        rpg.sort_order nulls last,
        rpa.sort_order nulls last,
        rpa.updated_at desc
    )
    select
      v_snapshot_id,
      pr.person_id,
      pr.membership_id,
      pr.legacy_member_directory_id,
      pr.group_id,
      pr.role,
      pr.display_name,
      pr.group_name,
      'unknown',
      true,
      'auto_membership',
      null
    from plan_roster pr
    on conflict (snapshot_id, person_id) do update
      set
        membership_id = excluded.membership_id,
        legacy_member_directory_id = coalesce(excluded.legacy_member_directory_id, attendance_roster_snapshot_members.legacy_member_directory_id),
        group_id = excluded.group_id,
        role = excluded.role,
        display_name = coalesce(nullif(excluded.display_name, ''), attendance_roster_snapshot_members.display_name),
        group_name = coalesce(nullif(excluded.group_name, ''), attendance_roster_snapshot_members.group_name),
        included = true,
        source = attendance_roster_snapshot_members.source,
        reason = case
          when attendance_roster_snapshot_members.source = 'auto_membership' then null
          else attendance_roster_snapshot_members.reason
        end,
        updated_at = now()
      where (
        (
          attendance_roster_snapshot_members.source = 'auto_membership'
          and attendance_roster_snapshot_members.attendance_status = 'unknown'
          and (
            attendance_roster_snapshot_members.reason is null
            or attendance_roster_snapshot_members.reason in ('bulk load missing group rosters', 'load group roster')
          )
        )
        or attendance_roster_snapshot_members.source = 'attendance_snapshot'
      );
  else
    insert into public.attendance_roster_snapshot_members (
      snapshot_id,
      person_id,
      membership_id,
      legacy_member_directory_id,
      group_id,
      role,
      display_name,
      group_name,
      attendance_status,
      included,
      source
    )
    select distinct on (m.person_id)
      v_snapshot_id,
      m.person_id,
      m.id,
      m.legacy_member_directory_id,
      m.group_id,
      m.role,
      coalesce(nullif(md.full_name, ''), nullif(p.display_name, ''), '이름 없음') as display_name,
      g.name as group_name,
      'unknown',
      true,
      'auto_membership'
    from public.memberships m
    join public.people p on p.id = m.person_id
    left join public.member_directory md on md.id = m.legacy_member_directory_id
    left join public.groups g on g.id = m.group_id
    where m.department_id = p_department_id
      and m.church_id = v_church_id
      and m.status = 'active'
      and (m.starts_at is null or m.starts_at::date <= v_week_date)
      and (m.ends_at is null or m.ends_at::date >= v_week_date)
      and (
        g.id is null
        or (
          g.department_id = p_department_id
          and (g.active_from is null or g.active_from::date <= v_week_date)
          and (g.ended_at is null or g.ended_at::date >= v_week_date)
        )
      )
    order by
      m.person_id,
      case when m.role = 'leader' then 0 else 1 end,
      case when m.group_id is not null then 0 else 1 end,
      m.starts_at nulls first,
      m.created_at nulls first
    on conflict (snapshot_id, person_id) do nothing;
  end if;

  insert into public.attendance_roster_snapshot_members (
    snapshot_id,
    person_id,
    membership_id,
    legacy_member_directory_id,
    group_id,
    role,
    display_name,
    group_name,
    attendance_status,
    included,
    source
  )
  select distinct on (coalesce(a.person_id, md.person_id))
    v_snapshot_id,
    coalesce(a.person_id, md.person_id) as person_id,
    coalesce(a.membership_id, m.id) as membership_id,
    a.directory_member_id,
    coalesce(a.recorded_group_id, a.group_id, g.id),
    coalesce(m.role, md.role_in_group, 'member') as role,
    coalesce(nullif(md.full_name, ''), nullif(p.display_name, ''), p.display_name, '이름 없음') as display_name,
    coalesce(g.name, md.group_name) as group_name,
    case
      when a.status in ('present', 'late', 'absent') then a.status
      else 'unknown'
    end as attendance_status,
    true,
    'attendance_snapshot'
  from public.attendance a
  join public.groups g on g.id = coalesce(a.recorded_group_id, a.group_id)
  left join public.member_directory md on md.id = a.directory_member_id
  left join public.people p on p.id = coalesce(a.person_id, md.person_id)
  left join public.memberships m
    on m.person_id = coalesce(a.person_id, md.person_id)
   and m.department_id = p_department_id
   and m.church_id = v_church_id
   and (
     m.id = a.membership_id
     or m.legacy_member_directory_id = a.directory_member_id
     or m.group_id = coalesce(a.recorded_group_id, a.group_id, g.id)
   )
  where a.week_id = p_week_id
    and g.department_id = p_department_id
    and coalesce(a.person_id, md.person_id) is not null
  order by
    coalesce(a.person_id, md.person_id),
    case when a.status in ('present', 'late') then 0 else 1 end,
    a.updated_at desc nulls last,
    a.created_at desc nulls last
  on conflict (snapshot_id, person_id) do update
    set
      membership_id = coalesce(excluded.membership_id, attendance_roster_snapshot_members.membership_id),
      legacy_member_directory_id = coalesce(excluded.legacy_member_directory_id, attendance_roster_snapshot_members.legacy_member_directory_id),
      group_id = case
        when v_season_id is not null then attendance_roster_snapshot_members.group_id
        else coalesce(excluded.group_id, attendance_roster_snapshot_members.group_id)
      end,
      role = case
        when v_season_id is not null then coalesce(attendance_roster_snapshot_members.role, excluded.role)
        else coalesce(excluded.role, attendance_roster_snapshot_members.role)
      end,
      display_name = coalesce(nullif(excluded.display_name, ''), attendance_roster_snapshot_members.display_name),
      group_name = case
        when v_season_id is not null then attendance_roster_snapshot_members.group_name
        else coalesce(nullif(excluded.group_name, ''), attendance_roster_snapshot_members.group_name)
      end,
      attendance_status = excluded.attendance_status,
      included = true,
      source = 'attendance_snapshot'
    where attendance_roster_snapshot_members.source = 'auto_membership'
      and attendance_roster_snapshot_members.attendance_status = 'unknown'
      and (
        attendance_roster_snapshot_members.reason is null
        or attendance_roster_snapshot_members.reason in ('bulk load missing group rosters', 'load group roster')
      );

  return v_snapshot_id;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.load_group_roster_into_attendance_snapshot(p_snapshot_id uuid, p_group_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_snapshot public.attendance_roster_snapshots%rowtype;
  v_group public.groups%rowtype;
  v_week_date date;
  v_season_id uuid;
  v_before integer := 0;
  v_after integer := 0;
  v_inserted integer := 0;
begin
  select * into v_snapshot
  from public.attendance_roster_snapshots
  where id = p_snapshot_id;

  if v_snapshot.id is null then
    raise exception 'snapshot not found';
  end if;

  if (
    (session_user in ('postgres', 'service_role')
      and coalesce(current_setting('role', true), 'none') in ('none', 'postgres', 'service_role'))
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.is_admin_approved(v_snapshot.church_id)
  ) is not true then
    raise exception using errcode = '42501', message = 'not allowed to edit attendance roster snapshot';
  end if;

  if v_snapshot.status = 'locked' then
    raise exception 'snapshot is locked';
  end if;

  select * into v_group
  from public.groups
  where id = p_group_id
    and church_id = v_snapshot.church_id
    and department_id = v_snapshot.department_id;

  if v_group.id is null then
    raise exception 'group not found in snapshot department';
  end if;

  select w.week_date
    into v_week_date
  from public.weeks w
  where w.id = v_snapshot.week_id;

  select s.id
    into v_season_id
  from public.regrouping_seasons s
  where s.church_id = v_snapshot.church_id
    and s.department_id = v_snapshot.department_id
    and s.status in ('applied', 'archived')
    and s.effective_week_date <= v_week_date
    and (s.end_week_date is null or s.end_week_date >= v_week_date)
  order by s.effective_week_date desc, s.updated_at desc, s.created_at desc
  limit 1;

  if v_season_id is not null then
    select count(*)::integer
      into v_before
    from public.attendance_roster_snapshot_members
    where snapshot_id = p_snapshot_id
      and group_id = p_group_id
      and included = true;

    perform public.ensure_attendance_roster_snapshot(
      v_snapshot.department_id,
      v_snapshot.week_id
    );

    select count(*)::integer
      into v_after
    from public.attendance_roster_snapshot_members
    where snapshot_id = p_snapshot_id
      and group_id = p_group_id
      and included = true;

    return greatest(v_after - v_before, 0);
  end if;

  insert into public.attendance_roster_snapshot_members (
    snapshot_id,
    person_id,
    membership_id,
    legacy_member_directory_id,
    group_id,
    role,
    display_name,
    group_name,
    attendance_status,
    included,
    source,
    reason
  )
  select distinct on (m.person_id)
    p_snapshot_id,
    m.person_id,
    m.id,
    m.legacy_member_directory_id,
    p_group_id,
    m.role,
    coalesce(nullif(md.full_name, ''), nullif(p.display_name, ''), '이름 없음'),
    v_group.name,
    'unknown',
    true,
    'auto_membership',
    'load group roster'
  from public.memberships m
  join public.people p on p.id = m.person_id
  left join public.member_directory md on md.id = m.legacy_member_directory_id
  where m.church_id = v_snapshot.church_id
    and m.department_id = v_snapshot.department_id
    and m.group_id = p_group_id
    and m.status = 'active'
    and (m.starts_at is null or m.starts_at::date <= v_week_date)
    and (m.ends_at is null or m.ends_at::date >= v_week_date)
    and (v_group.active_from is null or v_group.active_from::date <= v_week_date)
    and (v_group.ended_at is null or v_group.ended_at::date >= v_week_date)
  order by
    m.person_id,
    case when m.role = 'leader' then 0 else 1 end,
    m.updated_at desc nulls last
  on conflict (snapshot_id, person_id) do update
    set included = true,
        membership_id = excluded.membership_id,
        legacy_member_directory_id = coalesce(excluded.legacy_member_directory_id, attendance_roster_snapshot_members.legacy_member_directory_id),
        group_id = excluded.group_id,
        role = excluded.role,
        group_name = excluded.group_name,
        source = excluded.source,
        reason = excluded.reason,
        updated_at = now();

  get diagnostics v_inserted = row_count;

  update public.attendance_roster_snapshots
     set status = 'admin_adjusted',
         source = 'manual',
         updated_at = now(),
         updated_by = auth.uid()
   where id = p_snapshot_id;

  return v_inserted;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.phase3_resolve_membership_snapshot(p_group_member_id uuid, p_directory_member_id uuid, p_group_id uuid, p_profile_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(person_id uuid, membership_id uuid, group_id uuid, department_id uuid)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  with membership_candidates as (
    select
      m.person_id,
      m.id as membership_id,
      m.group_id,
      m.department_id,
      1 as priority,
      m.status,
      m.updated_at
    from public.memberships m
    where p_group_member_id is not null
      and m.legacy_group_member_id = p_group_member_id

    union all

    select
      m.person_id,
      m.id as membership_id,
      m.group_id,
      m.department_id,
      2 as priority,
      m.status,
      m.updated_at
    from public.memberships m
    where p_directory_member_id is not null
      and m.legacy_member_directory_id = p_directory_member_id
      and (p_group_id is null or m.group_id = p_group_id)

    union all

    select
      m.person_id,
      m.id as membership_id,
      m.group_id,
      m.department_id,
      3 as priority,
      m.status,
      m.updated_at
    from public.memberships m
    where p_directory_member_id is not null
      and m.legacy_member_directory_id = p_directory_member_id
  ),
  best_membership as (
    select *
    from membership_candidates
    order by
      priority,
      case status when 'active' then 0 when 'inactive' then 1 else 2 end,
      updated_at desc
    limit 1
  ),
  profile_candidate as (
    select md.person_id from public.member_directory md
    where md.id = p_directory_member_id and md.person_id is not null
    union all
    select account.person_id from public.profiles account
    where p_directory_member_id is null and account.id = p_profile_id
      and account.person_id is not null
  )
  select
    coalesce(bm.person_id, pc.person_id) as person_id,
    bm.membership_id,
    coalesce(p_group_id, bm.group_id) as group_id,
    coalesce(bm.department_id, g.department_id) as department_id
  from (select 1) seed
  left join best_membership bm on true
  left join profile_candidate pc on true
  left join public.groups g on g.id = coalesce(p_group_id, bm.group_id);
$function$
;
COMMIT;
