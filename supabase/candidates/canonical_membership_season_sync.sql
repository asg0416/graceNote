-- Internal canonical writer helper; no legacy directory insert is required.
BEGIN;
CREATE OR REPLACE FUNCTION public.sync_membership_to_current_season(p_membership_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_member public.memberships%rowtype;
  v_group_name text;
  v_current_week date;
  v_group_id uuid;
  v_membership_id uuid;
  v_next_sort_order integer;
  v_season public.regrouping_seasons%rowtype;
  v_plan_group public.regrouping_plan_groups%rowtype;
  v_target_assignment public.regrouping_plan_assignments%rowtype;
begin
  select * into v_member from public.memberships where id=p_membership_id for update;
  if not found then raise exception using errcode='23514',message='Membership not found'; end if;
  if v_member.status <> 'active' or v_member.group_id is null then return; end if;

  v_current_week := public.phase3_week_start(
    (now() at time zone 'Asia/Seoul')::date
  );

  select g.id, g.name
  into v_group_id, v_group_name
  from public.groups g
  where g.church_id = v_member.church_id
    and g.department_id = v_member.department_id
    and g.id = v_member.group_id
    and g.is_active = true
    and (
      g.active_from is null
      or public.phase3_week_start(g.active_from) <= v_current_week
    )
    and (
      g.ended_at is null
      or (g.ended_at at time zone 'Asia/Seoul')::date >= v_current_week
    )
  order by g.created_at desc nulls last, g.id
  limit 1;

  if v_group_id is null then
    return;
  end if;

  select rs.*
  into v_season
  from public.regrouping_seasons rs
  where rs.church_id = v_member.church_id
    and rs.department_id = v_member.department_id
    and rs.status = 'applied'
    and rs.effective_week_date <= v_current_week
    and (rs.end_week_date is null or rs.end_week_date >= v_current_week)
  order by rs.effective_week_date desc, rs.applied_at desc nulls last, rs.id
  limit 1
  for update;

  if v_season.id is null then
    return;
  end if;

  -- Follow the same exact-id then name fallback used by the app roster read.
  -- Serialise additions to the same plan group so sort_order remains stable.
  select rpg.*
  into v_plan_group
  from public.regrouping_plan_groups rpg
  where rpg.season_id = v_season.id
    and (
      rpg.source_group_id = v_group_id
      or (
        rpg.source_group_id is null
        and rpg.name = v_group_name
      )
    )
  order by
    case when rpg.source_group_id = v_group_id then 0 else 1 end,
    rpg.sort_order,
    rpg.name,
    rpg.id
  limit 1
  for update;

  if v_plan_group.id is null then
    return;
  end if;

  if coalesce(v_plan_group.plan_status, 'active') <> 'active'
     or coalesce(
       v_plan_group.starts_week_date,
       v_season.effective_week_date
     ) > v_current_week
     or (
       coalesce(v_plan_group.ends_week_date, v_season.end_week_date) is not null
       and coalesce(
         v_plan_group.ends_week_date,
         v_season.end_week_date
       ) < v_current_week
     ) then
    raise exception 'The current season plan group is not active for week %.',
      v_current_week;
  end if;

  if (v_member.starts_at is not null and v_member.starts_at >= ((v_current_week+7)::timestamp at time zone 'Asia/Seoul'))
     or (v_member.ends_at is not null and v_member.ends_at < (v_current_week::timestamp at time zone 'Asia/Seoul')) then
    return;
  end if;
  v_membership_id := v_member.id;

  -- The same person can intentionally have additional memberships in other
  -- groups. Only deduplicate the exact target plan group.
  select rpa.*
  into v_target_assignment
  from public.regrouping_plan_assignments rpa
  where rpa.season_id = v_season.id
    and rpa.plan_group_id = v_plan_group.id
    and rpa.person_id = v_member.person_id
  limit 1
  for update;

  if v_target_assignment.id is not null then
    if coalesce(v_target_assignment.change_type, '') <> 'removed'
       and v_target_assignment.starts_week_date <= v_current_week
       and (
         v_target_assignment.ends_week_date is null
         or v_target_assignment.ends_week_date >= v_current_week
       ) then
      update public.regrouping_plan_assignments
      set role_in_group = case
            when v_member.role = 'leader' then 'leader'
            else 'member'
          end,
          source_membership_id = v_membership_id,
          source_member_directory_id = v_member.legacy_member_directory_id,
          updated_at = now()
      where id = v_target_assignment.id;

      return;
    end if;

    raise exception
      'A previous assignment period already exists for this person and plan group.';
  end if;

  select coalesce(max(rpa.sort_order), -1) + 1
  into v_next_sort_order
  from public.regrouping_plan_assignments rpa
  where rpa.season_id = v_season.id
    and rpa.plan_group_id = v_plan_group.id;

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
    v_season.id,
    v_plan_group.id,
    v_member.person_id,
    case when v_member.role = 'leader' then 'leader' else 'member' end,
    v_next_sort_order,
    'added',
    null,
    '추가 소속',
    v_membership_id,
    v_member.legacy_member_directory_id,
    v_current_week,
    least(v_plan_group.ends_week_date, v_season.end_week_date)
  )
  on conflict (season_id, plan_group_id, person_id)
    where plan_group_id is not null
  do nothing;

  return;
end;
$function$;
ALTER FUNCTION public.sync_membership_to_current_season(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.sync_membership_to_current_season(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.sync_membership_to_current_season(uuid) TO service_role;
COMMIT;
