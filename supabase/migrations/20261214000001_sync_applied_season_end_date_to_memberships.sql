-- Sync live memberships.ends_at and groups.ended_at when an already-applied
-- regrouping season's period is updated via update_regrouping_season().
-- Previously, updating an applied season only updated regrouping_seasons,
-- regrouping_plan_groups, and regrouping_plan_assignments, leaving live
-- memberships expired at the old end date.

CREATE OR REPLACE FUNCTION public.update_regrouping_season(
  p_season_id uuid,
  p_title text,
  p_effective_week_date date,
  p_end_week_date date
)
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
  v_new_ends_at timestamptz;
  v_new_group_ended_at date;
  v_old_end_date date;
  v_default_old_end_date date;
  v_season_start_at timestamptz;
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

  -- When an already-applied season's end date is updated, synchronize live
  -- active memberships and active season groups so members do not remain
  -- stuck in an expired/inactive state.
  if v_season.status = 'applied' then
    v_new_group_ended_at := case
      when p_end_week_date is null then null
      else p_end_week_date + 6
    end;
    v_new_ends_at := case
      when p_end_week_date is null then null
      else ((p_end_week_date + 6)::timestamp + interval '23 hours 59 minutes 59 seconds') at time zone 'Asia/Seoul'
    end;
    v_old_end_date := case
      when v_old_end_week_date is null then null
      else v_old_end_week_date + 6
    end;
    v_default_old_end_date := case
      when v_default_plan_group_end is null then null
      else v_default_plan_group_end + 6
    end;
    v_season_start_at := (least(v_old_effective_week_date, p_effective_week_date)::timestamp at time zone 'Asia/Seoul') - interval '1 day';

    -- 1) Sync live groups belonging to this applied season
    update public.groups g
    set ended_at = v_new_group_ended_at
    where g.church_id = v_season.church_id
      and g.department_id = v_season.department_id
      and exists (
        select 1
        from public.regrouping_plan_groups rpg
        where rpg.season_id = p_season_id
          and rpg.source_group_id = g.id
          and coalesce(rpg.plan_status, 'active') <> 'ended'
      )
      and (
        g.ended_at is not distinct from v_old_end_date
        or (v_default_old_end_date is not null and g.ended_at is not distinct from v_default_old_end_date)
        or (v_new_group_ended_at is not null and g.ended_at is not null and g.ended_at < v_new_group_ended_at)
      );

    -- 2) Sync live active memberships created for this applied season
    update public.memberships m
    set ends_at = v_new_ends_at,
        updated_at = now()
    where m.church_id = v_season.church_id
      and m.department_id = v_season.department_id
      and m.status = 'active'
      and m.starts_at >= v_season_start_at
      and (
        (v_old_end_date is not null and (m.ends_at at time zone 'Asia/Seoul')::date = v_old_end_date)
        or (v_default_old_end_date is not null and (m.ends_at at time zone 'Asia/Seoul')::date = v_default_old_end_date)
        or (
          m.ends_at is not null
          and (v_new_ends_at is null or m.ends_at < v_new_ends_at)
          and exists (
            select 1
            from public.regrouping_plan_assignments rpa
            join public.regrouping_plan_groups rpg on rpg.id = rpa.plan_group_id
            where rpa.season_id = p_season_id
              and rpa.person_id = m.person_id
              and rpg.source_group_id = m.group_id
              and coalesce(rpa.change_type, '') <> 'removed'
          )
        )
      );
  end if;
end;
$function$;
