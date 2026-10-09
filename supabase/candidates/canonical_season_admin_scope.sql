-- Department scope for existing season management RPCs. Requires account_admin_scopes.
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
    or public.can_manage_department(v_season.church_id, v_season.department_id)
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
      'full_name', coalesce(nullif(p.display_name, ''), '이름 없음'),
      'phone', coalesce(nullif(p.normalized_phone, ''), ''),
      'role_in_group', case when rpa.role_in_group = 'leader' then 'leader' else 'member' end,
      'family_name', pd.family_name,
      'spouse_name', pd.spouse_name,
      'children_info', pd.children_info,
      'birth_date', p.birth_date,
      'wedding_anniversary', p.wedding_anniversary,
      'notes', pd.notes,
      'avatar_url', p.avatar_url,
      'person_id', rpa.person_id,
      'phase2_person_id', rpa.person_id,
      'phase2_membership_id', rpa.source_membership_id,
      'profile_id', account.id,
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
  left join public.person_department_details pd
    on pd.person_id = p.id and pd.department_id = v_season.department_id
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
$function$;

CREATE OR REPLACE FUNCTION public.delete_pending_regrouping_season(p_season_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
begin
  if p_season_id is null then
    raise exception 'season_id is required.';
  end if;

  select *
    into v_season
    from public.regrouping_seasons
   where id = p_season_id
   for update;

  if not found then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to delete regrouping season.';
  end if;

  if v_season.status not in ('draft', 'ready') then
    raise exception 'only pending regrouping seasons can be deleted.';
  end if;

  delete from public.regrouping_plan_assignments
   where season_id = p_season_id;

  delete from public.regrouping_plan_groups
   where season_id = p_season_id;

  delete from public.regrouping_seasons
   where id = p_season_id;

  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION public.repair_applied_regrouping_live_state(p_season_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_today date := (now() at time zone 'Asia/Seoul')::date;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    session_user in ('postgres', 'service_role', 'supabase_admin')
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to repair applied regrouping season.';
  end if;

  create temporary table if not exists pg_temp.regrouping_live_group_resolution (
    plan_group_id uuid primary key,
    live_group_id uuid not null,
    plan_status text,
    starts_week_date date,
    ends_week_date date,
    is_new_member_group boolean,
    climbing_threshold integer
  ) on commit drop;

  truncate table pg_temp.regrouping_live_group_resolution;

  insert into pg_temp.regrouping_live_group_resolution (
    plan_group_id,
    live_group_id,
    plan_status,
    starts_week_date,
    ends_week_date,
    is_new_member_group,
    climbing_threshold
  )
  select
    rpg.id,
    coalesce(rpg.source_group_id, live_group.id),
    coalesce(nullif(rpg.plan_status, ''), 'active'),
    greatest(coalesce(rpg.starts_week_date, v_season.effective_week_date), v_season.effective_week_date),
    case
      when rpg.ends_week_date is not null and rpg.ends_week_date < v_season.effective_week_date
        then v_season.end_week_date
      else coalesce(rpg.ends_week_date, v_season.end_week_date)
    end,
    coalesce(rpg.is_new_member_group, false),
    case
      when coalesce(rpg.is_new_member_group, false) then coalesce(rpg.climbing_threshold, 4)
      else null
    end
  from public.regrouping_plan_groups rpg
  left join public.groups live_group
    on live_group.church_id = v_season.church_id
   and live_group.department_id = v_season.department_id
   and live_group.name = rpg.name
  where rpg.season_id = p_season_id
    and coalesce(rpg.source_group_id, live_group.id) is not null
  on conflict (plan_group_id) do update
  set live_group_id = excluded.live_group_id,
      plan_status = excluded.plan_status,
      starts_week_date = excluded.starts_week_date,
      ends_week_date = excluded.ends_week_date,
      is_new_member_group = excluded.is_new_member_group,
      climbing_threshold = excluded.climbing_threshold;

  update public.regrouping_plan_groups rpg
  set source_group_id = resolved.live_group_id,
      starts_week_date = resolved.starts_week_date,
      ends_week_date = resolved.ends_week_date
  from pg_temp.regrouping_live_group_resolution resolved
  where rpg.id = resolved.plan_group_id
    and (
      rpg.source_group_id is distinct from resolved.live_group_id
      or rpg.starts_week_date is distinct from resolved.starts_week_date
      or rpg.ends_week_date is distinct from resolved.ends_week_date
    );

  update public.groups g
  set is_new_member_group = resolved.is_new_member_group,
      climbing_threshold = resolved.climbing_threshold,
      active_from = case
        when resolved.plan_status = 'active' then resolved.starts_week_date
        when g.active_from is null then resolved.starts_week_date
        else greatest(g.active_from, v_season.effective_week_date)
      end,
      is_active = (resolved.plan_status = 'active'),
      ended_at = case
        when resolved.plan_status = 'ended' and resolved.ends_week_date is not null
          then resolved.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
        when resolved.plan_status = 'active' then null
        else g.ended_at
      end
  from pg_temp.regrouping_live_group_resolution resolved
  where g.id = resolved.live_group_id
    and g.church_id = v_season.church_id
    and g.department_id = v_season.department_id;

  create temporary table if not exists pg_temp.regrouping_live_membership_targets (
    membership_id uuid primary key,
    starts_week_date date not null,
    ends_week_date date
  ) on commit drop;

  truncate table pg_temp.regrouping_live_membership_targets;

  insert into pg_temp.regrouping_live_membership_targets (
    membership_id,
    starts_week_date,
    ends_week_date
  )
  select
    normalized.membership_id,
    normalized.starts_week_date,
    normalized.ends_week_date
  from (
    select
      ranked.membership_id,
      greatest(ranked.raw_starts_week_date, v_season.effective_week_date) as starts_week_date,
      case
        when ranked.raw_ends_week_date is not null
          and ranked.raw_ends_week_date < greatest(ranked.raw_starts_week_date, v_season.effective_week_date)
          then v_season.end_week_date
        else ranked.raw_ends_week_date
      end as ends_week_date
    from (
      select
        m.id as membership_id,
        coalesce(rpa.starts_week_date, resolved.starts_week_date, v_season.effective_week_date) as raw_starts_week_date,
        coalesce(rpa.ends_week_date, resolved.ends_week_date, v_season.end_week_date) as raw_ends_week_date,
        row_number() over (
          partition by rpa.id
          order by
            case
              when m.legacy_member_directory_id = coalesce(rpa.source_member_directory_id, source_membership.legacy_member_directory_id) then 0
              else 1
            end,
            case when m.person_id = rpa.person_id then 0 else 1 end,
            case when m.status = 'active' then 0 else 1 end,
            m.updated_at desc nulls last,
            m.starts_at desc nulls last,
            m.id
        ) as rn
      from public.regrouping_plan_assignments rpa
      join pg_temp.regrouping_live_group_resolution resolved
        on resolved.plan_group_id = rpa.plan_group_id
       and resolved.plan_status = 'active'
      left join public.memberships source_membership
        on source_membership.id = rpa.source_membership_id
      join public.memberships m
        on m.church_id = v_season.church_id
       and m.department_id = v_season.department_id
       and m.group_id = resolved.live_group_id
       and (
         (
           rpa.person_id is not null
           and m.person_id = rpa.person_id
         )
         or (
           coalesce(rpa.source_member_directory_id, source_membership.legacy_member_directory_id) is not null
           and m.legacy_member_directory_id = coalesce(rpa.source_member_directory_id, source_membership.legacy_member_directory_id)
         )
       )
      where rpa.season_id = p_season_id
        and rpa.plan_group_id is not null
    ) ranked
    where ranked.rn = 1
  ) normalized
  on conflict (membership_id) do update
  set starts_week_date = excluded.starts_week_date,
      ends_week_date = excluded.ends_week_date;

  update public.memberships m
  set starts_at = targets.starts_week_date::timestamp with time zone,
      ends_at = case
        when targets.ends_week_date is not null
          then targets.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
        else null
      end,
      status = case
        when targets.ends_week_date is not null
          and targets.ends_week_date < public.phase3_week_start(v_today)
          then 'ended'
        else 'active'
      end,
      updated_at = now()
  from pg_temp.regrouping_live_membership_targets targets
  where m.id = targets.membership_id;

  update public.memberships m
  set status = 'ended',
      ends_at = least(
        coalesce(m.ends_at, v_season.effective_week_date::timestamp with time zone - interval '1 second'),
        v_season.effective_week_date::timestamp with time zone - interval '1 second'
      ),
      updated_at = now()
  where m.church_id = v_season.church_id
    and m.department_id = v_season.department_id
    and m.status = 'active'
    and m.ends_at is not null
    and m.ends_at < v_season.effective_week_date::timestamp with time zone
    and not exists (
      select 1
      from pg_temp.regrouping_live_membership_targets targets
      where targets.membership_id = m.id
    );
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_regrouping_season_draft(p_season_id uuid, p_groups jsonb, p_assignments jsonb)
 RETURNS TABLE(plan_group_count integer, assignment_count integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_group jsonb;
  v_group_id uuid;
  v_source_group_id uuid;
  v_leader_person_id uuid;
  v_group_name text;
  v_group_status text;
  v_group_starts_week date;
  v_group_ends_week date;
  v_is_new_member_group boolean;
  v_climbing_threshold integer;
  v_assignment jsonb;
  v_plan_group_id uuid;
  v_person_id uuid;
  v_source_membership_id uuid;
  v_source_member_directory_id uuid;
  v_previous_source_group_id uuid;
  v_assignment_starts_week date;
  v_assignment_ends_week date;
  v_role text;
  v_change_type text;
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
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to save regrouping season.';
  end if;

  if not (
    v_season.status in ('draft', 'ready')
    or (
      v_season.status = 'applied'
      and public.phase3_regrouping_season_is_current(
        v_season.effective_week_date,
        v_season.end_week_date
      )
    )
  ) then
    raise exception 'only draft, ready, or current applied regrouping seasons are editable.';
  end if;

  create temporary table if not exists pg_temp.regrouping_plan_group_input (
    client_group_id text primary key,
    plan_group_id uuid not null
  ) on commit drop;

  truncate table pg_temp.regrouping_plan_group_input;

  delete from public.regrouping_plan_assignments
  where season_id = p_season_id;

  delete from public.regrouping_plan_groups
  where season_id = p_season_id;

  for v_group in
    select value
    from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb)) as g(value)
  loop
    v_group_name := nullif(btrim(v_group->>'name'), '');
    if v_group_name is null then
      continue;
    end if;

    v_group_id := case
      when public.phase3_is_uuid(nullif(v_group->>'plan_group_id', ''))
        then nullif(v_group->>'plan_group_id', '')::uuid
      else gen_random_uuid()
    end;

    v_source_group_id := case
      when public.phase3_is_uuid(nullif(v_group->>'source_group_id', ''))
        then nullif(v_group->>'source_group_id', '')::uuid
      when public.phase3_is_uuid(nullif(v_group->>'id', ''))
           and not public.phase3_is_uuid(nullif(v_group->>'plan_group_id', ''))
        then nullif(v_group->>'id', '')::uuid
      else null
    end;

    v_leader_person_id := case
      when public.phase3_is_uuid(nullif(v_group->>'leader_person_id', ''))
        then nullif(v_group->>'leader_person_id', '')::uuid
      else null
    end;

    v_group_status := case
      when v_group->>'plan_status' = 'ended' then 'ended'
      else 'active'
    end;
    v_is_new_member_group := coalesce((v_group->>'is_new_member_group')::boolean, false);
    v_climbing_threshold := case
      when v_is_new_member_group then coalesce(nullif(v_group->>'climbing_threshold', '')::integer, 4)
      else null
    end;

    v_group_starts_week := coalesce(
      public.phase3_week_start(nullif(v_group->>'starts_week_date', '')::date),
      v_season.effective_week_date
    );
    v_group_ends_week := coalesce(
      public.phase3_week_start(nullif(v_group->>'ends_week_date', '')::date),
      v_season.end_week_date
    );

    if v_group_status = 'ended' and v_group_ends_week is null then
      v_group_ends_week := coalesce(v_season.end_week_date, public.phase3_week_start(current_date));
    end if;

    if v_group_ends_week is not null and v_group_ends_week < v_group_starts_week then
      raise exception 'group end week must be on or after start week.';
    end if;

    insert into public.regrouping_plan_groups (
      id,
      season_id,
      source_group_id,
      name,
      color_hex,
      sort_order,
      leader_person_id,
      starts_week_date,
      ends_week_date,
      plan_status,
      is_new_member_group,
      climbing_threshold
    )
    values (
      v_group_id,
      p_season_id,
      v_source_group_id,
      v_group_name,
      nullif(v_group->>'color_hex', ''),
      coalesce(nullif(v_group->>'sort_order', '')::integer, 0),
      v_leader_person_id,
      v_group_starts_week,
      v_group_ends_week,
      v_group_status,
      v_is_new_member_group,
      v_climbing_threshold
    );

    if nullif(v_group->>'id', '') is not null then
      insert into pg_temp.regrouping_plan_group_input (client_group_id, plan_group_id)
      values (v_group->>'id', v_group_id)
      on conflict (client_group_id) do update
      set plan_group_id = excluded.plan_group_id;
    end if;

    insert into pg_temp.regrouping_plan_group_input (client_group_id, plan_group_id)
    values (v_group_id::text, v_group_id)
    on conflict (client_group_id) do update
    set plan_group_id = excluded.plan_group_id;
  end loop;

  for v_assignment in
    select value
    from jsonb_array_elements(coalesce(p_assignments, '[]'::jsonb)) as a(value)
  loop
    v_person_id := case
      when public.phase3_is_uuid(nullif(coalesce(v_assignment->>'person_id', v_assignment->>'phase2_person_id'), ''))
        then nullif(coalesce(v_assignment->>'person_id', v_assignment->>'phase2_person_id'), '')::uuid
      else null
    end;

    if v_person_id is null then
      continue;
    end if;

    v_plan_group_id := case
      when public.phase3_is_uuid(nullif(v_assignment->>'plan_group_id', ''))
        then nullif(v_assignment->>'plan_group_id', '')::uuid
      when nullif(v_assignment->>'group_id', '') is not null
        then (
          select m.plan_group_id
          from pg_temp.regrouping_plan_group_input m
          where m.client_group_id = v_assignment->>'group_id'
          limit 1
        )
      else null
    end;

    v_source_membership_id := case
      when public.phase3_is_uuid(nullif(v_assignment->>'source_membership_id', ''))
        then nullif(v_assignment->>'source_membership_id', '')::uuid
      when public.phase3_is_uuid(nullif(v_assignment->>'membership_id', ''))
        then nullif(v_assignment->>'membership_id', '')::uuid
      else null
    end;

    v_source_member_directory_id := case
      when public.phase3_is_uuid(nullif(v_assignment->>'source_member_directory_id', ''))
        then nullif(v_assignment->>'source_member_directory_id', '')::uuid
      when public.phase3_is_uuid(nullif(v_assignment->>'id', ''))
        then nullif(v_assignment->>'id', '')::uuid
      else null
    end;

    v_previous_source_group_id := case
      when public.phase3_is_uuid(nullif(v_assignment->>'previous_source_group_id', ''))
        then nullif(v_assignment->>'previous_source_group_id', '')::uuid
      else null
    end;

    v_assignment_starts_week := coalesce(
      public.phase3_week_start(nullif(v_assignment->>'starts_week_date', '')::date),
      v_season.effective_week_date
    );
    v_assignment_ends_week := coalesce(
      public.phase3_week_start(nullif(v_assignment->>'ends_week_date', '')::date),
      v_season.end_week_date
    );

    if v_assignment_ends_week is not null and v_assignment_ends_week < v_assignment_starts_week then
      raise exception 'assignment end week must be on or after start week.';
    end if;

    v_role := coalesce(nullif(v_assignment->>'role_in_group', ''), nullif(v_assignment->>'role', ''), 'member');
    if v_role not in ('leader', 'member', 'admin', 'sub_leader') then
      v_role := 'member';
    end if;

    v_change_type := nullif(v_assignment->>'change_type', '');
    if v_change_type not in ('moved', 'added', 'removed', 'period') then
      v_change_type := null;
    end if;

    insert into public.regrouping_plan_assignments (
      season_id,
      plan_group_id,
      person_id,
      role_in_group,
      sort_order,
      change_type,
      previous_source_group_id,
      previous_group_name,
      source_membership_id,
      source_member_directory_id,
      starts_week_date,
      ends_week_date
    )
    values (
      p_season_id,
      v_plan_group_id,
      v_person_id,
      v_role,
      coalesce(nullif(v_assignment->>'sort_order', '')::integer, 0),
      v_change_type,
      v_previous_source_group_id,
      nullif(btrim(v_assignment->>'previous_group_name'), ''),
      v_source_membership_id,
      v_source_member_directory_id,
      v_assignment_starts_week,
      v_assignment_ends_week
    )
    on conflict do nothing;
  end loop;

  update public.regrouping_seasons
  set updated_at = now()
  where id = p_season_id;

  return query
  select
    (select count(*)::integer from public.regrouping_plan_groups where season_id = p_season_id),
    (select count(*)::integer from public.regrouping_plan_assignments where season_id = p_season_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_current_regrouping_season_plan_from_live(p_season_id uuid)
 RETURNS TABLE(plan_group_count integer, assignment_count integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_season_end_date date;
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
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to sync regrouping season.';
  end if;

  if v_season.status <> 'applied'
     or not public.phase3_regrouping_season_is_current(
       v_season.effective_week_date,
       v_season.end_week_date
     ) then
    raise exception 'only current applied regrouping seasons can sync live plan rows.';
  end if;

  v_season_end_date := coalesce(v_season.end_week_date + 6, '9999-12-31'::date);

  delete from public.regrouping_plan_assignments
  where season_id = p_season_id;

  delete from public.regrouping_plan_groups
  where season_id = p_season_id;

  insert into public.regrouping_plan_groups (
    season_id,
    source_group_id,
    name,
    color_hex,
    sort_order,
    leader_person_id,
    starts_week_date,
    ends_week_date,
    plan_status
  )
  with eligible_groups as (
    select
      g.*,
      greatest(
        coalesce(public.phase3_week_start(g.active_from), v_season.effective_week_date),
        v_season.effective_week_date
      ) as plan_starts_week,
      case
        when g.is_active is false and g.ended_at is not null
          then greatest(public.phase3_week_start(g.ended_at::date), v_season.effective_week_date)
        else v_season.end_week_date
      end as plan_ends_week,
      case when g.is_active is false then 'ended' else 'active' end as plan_status
    from public.groups g
    where g.church_id = v_season.church_id
      and g.department_id = v_season.department_id
      and (
        g.is_active is not false
        or (
          g.ended_at is not null
          and g.ended_at::date >= v_season.effective_week_date
          and g.ended_at::date <= v_season_end_date
        )
      )
  )
  select
    p_season_id,
    eg.id,
    eg.name,
    eg.color_hex,
    row_number() over (order by case when eg.plan_status = 'ended' then 1 else 0 end, lower(eg.name), eg.created_at, eg.id)::integer - 1,
    (
      select lm.person_id
      from public.memberships lm
      where lm.church_id = v_season.church_id
        and lm.department_id = v_season.department_id
        and lm.group_id = eg.id
        and lm.status = 'active'
        and lm.role = 'leader'
      order by lm.updated_at desc nulls last, lm.starts_at desc nulls last, lm.id
      limit 1
    ),
    eg.plan_starts_week,
    eg.plan_ends_week,
    eg.plan_status
  from eligible_groups eg
  where eg.plan_starts_week <= coalesce(eg.plan_ends_week, eg.plan_starts_week)
  order by case when eg.plan_status = 'ended' then 1 else 0 end, lower(eg.name), eg.created_at, eg.id;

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
    where m.church_id = v_season.church_id
      and m.department_id = v_season.department_id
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
      coalesce(p.display_name, '') as display_name,
      greatest(
        coalesce(public.phase3_week_start(cm.starts_at::date), v_season.effective_week_date),
        v_season.effective_week_date
      ) as starts_week_date
    from canonical_memberships cm
    left join public.regrouping_plan_groups rpg
      on rpg.season_id = p_season_id
     and rpg.source_group_id = cm.group_id
     and rpg.plan_status = 'active'
    left join public.people p on p.id = cm.person_id
    where cm.group_id is null
       or rpg.id is not null
  )
  select
    p_season_id,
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
    v_season.end_week_date
  from mapped_memberships mapped
  where mapped.person_id is not null
    and mapped.starts_week_date <= coalesce(v_season.end_week_date, mapped.starts_week_date)
  on conflict do nothing;

  update public.regrouping_seasons
  set updated_at = now()
  where id = p_season_id;

  return query
  select
    (select count(*)::integer from public.regrouping_plan_groups where season_id = p_season_id),
    (select count(*)::integer from public.regrouping_plan_assignments where season_id = p_season_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.update_current_regrouping_group_periods(p_season_id uuid, p_groups jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_group jsonb;
  v_source_group_id uuid;
  v_status text;
  v_current_week date := public.phase3_week_start((now() at time zone 'Asia/Seoul')::date);
  v_starts_week date;
  v_ends_week date;
  v_updated_count integer := 0;
  v_row_count integer := 0;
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
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to update current regrouping group periods.';
  end if;

  if v_season.status <> 'applied'
     or not public.phase3_regrouping_season_is_current(
       v_season.effective_week_date,
       v_season.end_week_date
     ) then
    raise exception 'only current applied regrouping seasons can update live group periods.';
  end if;

  for v_group in
    select value
    from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb)) as g(value)
  loop
    v_source_group_id := case
      when public.phase3_is_uuid(nullif(v_group->>'source_group_id', ''))
        then nullif(v_group->>'source_group_id', '')::uuid
      else null
    end;

    if v_source_group_id is null then
      continue;
    end if;

    v_status := case
      when v_group->>'plan_status' = 'ended' then 'ended'
      else 'active'
    end;

    v_starts_week := coalesce(
      public.phase3_week_start(nullif(v_group->>'starts_week_date', '')::date),
      v_season.effective_week_date
    );
    if v_starts_week > v_current_week then
      v_starts_week := v_current_week;
    end if;
    if v_starts_week < v_season.effective_week_date then
      v_starts_week := v_season.effective_week_date;
    end if;

    v_ends_week := coalesce(
      public.phase3_week_start(nullif(v_group->>'ends_week_date', '')::date),
      v_season.end_week_date,
      v_current_week
    );

    if v_ends_week < v_starts_week then
      raise exception 'group end week must be on or after start week.';
    end if;

    update public.groups g
    set active_from = v_starts_week,
        is_active = (v_status = 'active'),
        ended_at = case
          when v_status = 'ended'
            then ((v_ends_week + 7)::timestamp - interval '1 second')
          else null
        end
    where g.id = v_source_group_id
      and g.church_id = v_season.church_id
      and g.department_id = v_season.department_id;

    get diagnostics v_row_count = row_count;
    v_updated_count := v_updated_count + v_row_count;
  end loop;

  return v_updated_count;
end;
$function$;

CREATE OR REPLACE FUNCTION public.update_regrouping_season(p_season_id uuid, p_title text, p_effective_week_date date, p_end_week_date date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_title text := nullif(btrim(p_title), '');
  v_old_effective_week_date date;
  v_old_end_week_date date;
  v_active_plan_group_count integer := 0;
  v_default_plan_group_count integer := 0;
  v_default_plan_group_start date;
  v_default_plan_group_end date;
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
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to update regrouping season.';
  end if;

  if v_season.status not in ('draft', 'ready', 'applied') then
    raise exception 'only draft, ready, or applied regrouping season periods are editable.';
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

  v_old_effective_week_date := v_season.effective_week_date;
  v_old_end_week_date := v_season.end_week_date;

  select count(*)::integer
  into v_active_plan_group_count
  from public.regrouping_plan_groups
  where season_id = p_season_id
    and coalesce(plan_status, 'active') <> 'ended';

  select starts_week_date, ends_week_date, count(*)::integer
  into v_default_plan_group_start, v_default_plan_group_end, v_default_plan_group_count
  from public.regrouping_plan_groups
  where season_id = p_season_id
    and coalesce(plan_status, 'active') <> 'ended'
  group by starts_week_date, ends_week_date
  order by count(*) desc
  limit 1;

  if v_default_plan_group_count < greatest(2, ceil(v_active_plan_group_count::numeric * 0.6)::integer) then
    v_default_plan_group_start := null;
    v_default_plan_group_end := null;
  end if;

  update public.regrouping_plan_groups rpg
  set starts_week_date = p_effective_week_date,
      ends_week_date = p_end_week_date,
      updated_at = now()
  where rpg.season_id = p_season_id
    and (
      (
        rpg.starts_week_date is not distinct from v_old_effective_week_date
        and rpg.ends_week_date is not distinct from v_old_end_week_date
      )
      or (
        v_default_plan_group_start is not null
        and rpg.starts_week_date is not distinct from v_default_plan_group_start
        and rpg.ends_week_date is not distinct from v_default_plan_group_end
      )
    );

  update public.regrouping_plan_assignments rpa
  set starts_week_date = p_effective_week_date,
      ends_week_date = p_end_week_date,
      updated_at = now()
  where rpa.season_id = p_season_id
    and (
      (
        rpa.starts_week_date is not distinct from v_old_effective_week_date
        and rpa.ends_week_date is not distinct from v_old_end_week_date
      )
      or (
        v_default_plan_group_start is not null
        and rpa.starts_week_date is not distinct from v_default_plan_group_start
        and rpa.ends_week_date is not distinct from v_default_plan_group_end
      )
    )
    and (
      rpa.plan_group_id is null
      or exists (
        select 1
        from public.regrouping_plan_groups updated_rpg
        where updated_rpg.id = rpa.plan_group_id
          and updated_rpg.season_id = p_season_id
          and updated_rpg.starts_week_date is not distinct from p_effective_week_date
          and updated_rpg.ends_week_date is not distinct from p_end_week_date
      )
    );

  update public.regrouping_seasons
  set title = v_title,
      effective_week_date = p_effective_week_date,
      end_week_date = p_end_week_date,
      updated_at = now()
  where id = p_season_id;
end;
$function$;

COMMIT;
