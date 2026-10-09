-- Keep the current applied regrouping season in sync when a member is added
-- through the legacy member_directory write path.
--
-- Attendance/prayer roster reads use the applied season plan as their source
-- of truth. The Phase 2 compatibility triggers create the live membership,
-- but they do not add a matching regrouping_plan_assignments row. Run this
-- trigger after the existing compatibility triggers (the `zz_` prefix is
-- intentional) so the new member is visible in the current week's roster.

set check_function_bodies = off;

create or replace function public.sync_active_member_directory_to_current_season_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_current_week date;
  v_group_id uuid;
  v_membership_id uuid;
  v_next_sort_order integer;
  v_season public.regrouping_seasons%rowtype;
  v_plan_group public.regrouping_plan_groups%rowtype;
  v_target_assignment public.regrouping_plan_assignments%rowtype;
begin
  if new.is_active is not true
     or new.person_id is null
     or nullif(btrim(new.group_name), '') is null then
    return new;
  end if;

  v_current_week := public.phase3_week_start(
    (now() at time zone 'Asia/Seoul')::date
  );

  select g.id
  into v_group_id
  from public.groups g
  where g.church_id = new.church_id
    and g.department_id = new.department_id
    and g.name = new.group_name
    and g.is_active = true
    and (
      g.active_from is null
      or g.active_from <= v_current_week
    )
    and (
      g.ended_at is null
      or (g.ended_at at time zone 'Asia/Seoul')::date >= v_current_week
    )
  order by g.created_at desc nulls last, g.id
  limit 1;

  if v_group_id is null then
    return new;
  end if;

  select rs.*
  into v_season
  from public.regrouping_seasons rs
  where rs.church_id = new.church_id
    and rs.department_id = new.department_id
    and rs.status = 'applied'
    and rs.effective_week_date <= v_current_week
    and (rs.end_week_date is null or rs.end_week_date >= v_current_week)
  order by rs.effective_week_date desc, rs.applied_at desc nulls last, rs.id
  limit 1
  for update;

  if v_season.id is null then
    return new;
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
        and rpg.name = new.group_name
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
    return new;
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

  select m.id
  into v_membership_id
  from public.memberships m
  where m.church_id = new.church_id
    and m.department_id = new.department_id
    and m.person_id = new.person_id
    and m.group_id = v_group_id
    and m.status = 'active'
    and m.starts_at < ((v_current_week + 7)::timestamp at time zone 'Asia/Seoul')
    and (m.ends_at is null or m.ends_at >= (v_current_week::timestamp at time zone 'Asia/Seoul'))
  order by
    case when m.legacy_member_directory_id = new.id then 0 else 1 end,
    m.updated_at desc nulls last,
    m.created_at desc nulls last,
    m.id
  limit 1;

  if v_membership_id is null then
    raise exception 'The active membership was not created before season assignment sync.';
  end if;

  -- The same person can intentionally have additional memberships in other
  -- groups. Only deduplicate the exact target plan group.
  select rpa.*
  into v_target_assignment
  from public.regrouping_plan_assignments rpa
  where rpa.season_id = v_season.id
    and rpa.plan_group_id = v_plan_group.id
    and rpa.person_id = new.person_id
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
            when new.role_in_group = 'leader' then 'leader'
            else 'member'
          end,
          source_membership_id = v_membership_id,
          source_member_directory_id = new.id,
          updated_at = now()
      where id = v_target_assignment.id;

      return new;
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
    new.person_id,
    case when new.role_in_group = 'leader' then 'leader' else 'member' end,
    v_next_sort_order,
    'added',
    null,
    '추가 소속',
    v_membership_id,
    new.id,
    v_current_week,
    least(v_plan_group.ends_week_date, v_season.end_week_date)
  )
  on conflict (season_id, plan_group_id, person_id)
    where plan_group_id is not null
  do nothing;

  return new;
end;
$$;

revoke execute on function public.sync_active_member_directory_to_current_season_assignment()
from public, anon, authenticated, service_role;

drop trigger if exists zz_member_directory_insert_current_season_assignment_sync
on public.member_directory;

create trigger zz_member_directory_insert_current_season_assignment_sync
after insert
on public.member_directory
for each row
when (
  coalesce(new.is_active, true)
  and new.person_id is not null
  and nullif(btrim(new.group_name), '') is not null
)
execute function public.sync_active_member_directory_to_current_season_assignment();

-- The member write RPC is an authenticated app operation. Remove the default
-- PUBLIC/anon execution path while preserving the existing app/service roles.
revoke execute on function public.upsert_member_person_membership(
  uuid,
  uuid,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  date,
  date,
  text,
  text,
  uuid,
  uuid,
  boolean
) from public, anon;

grant execute on function public.upsert_member_person_membership(
  uuid,
  uuid,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  date,
  date,
  text,
  text,
  uuid,
  uuid,
  boolean
) to authenticated, service_role;
