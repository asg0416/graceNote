-- Exact rollback for canonical_apply_regrouping_memberships.sql.
-- Captured from the isolated local definitions before this candidate.

DO $preflight$
BEGIN
  IF to_regprocedure('public.apply_regrouping_season(uuid)') IS NULL
     OR to_regprocedure('public.repair_applied_regrouping_live_state(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'season apply functions are required';
  END IF;
END
$preflight$;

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
$function$
;

ALTER FUNCTION public.apply_regrouping_season(uuid) OWNER TO postgres;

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
$function$
;

ALTER FUNCTION public.repair_applied_regrouping_live_state(uuid) OWNER TO postgres;
