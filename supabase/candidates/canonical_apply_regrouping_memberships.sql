-- Apply a regrouping season through the canonical membership writer.
--
-- This candidate changes only the season-application RPC. It removes the
-- nullable legacy result from the write/count path and supplies canonical
-- person, membership, group, and period inputs to
-- save_regrouping_memberships_canonical. The season RPC remains atomic: a
-- failed canonical write prevents the season from becoming applied.

DO $preflight$
BEGIN
  IF to_regprocedure('public.apply_regrouping_season(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'apply_regrouping_season(uuid) is required';
  END IF;

  IF to_regprocedure('public.repair_applied_regrouping_live_state(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'repair_applied_regrouping_live_state(uuid) is required';
  END IF;

  IF to_regprocedure('public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb,date)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical regrouping membership writer is required';
  END IF;

  IF to_regprocedure('private.resolve_person_write_church(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical person church resolver is required';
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
    coalesce(auth.role(), '') = 'service_role'
    or (
      auth.uid() is not null
      and (
        coalesce(public.check_is_master(), false)
        or coalesce(public.can_manage_department(v_season.church_id, v_season.department_id), false)
      )
    )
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

  -- Do not let an inner join silently drop a planned person. Every assignment
  -- must resolve to exactly this church before any group or membership write.
  if exists (
    select 1
    from public.regrouping_plan_assignments rpa
    left join public.people p
      on p.id = rpa.person_id
    where rpa.season_id = p_season_id
      and (
        p.id is null
        or private.resolve_person_write_church(p.id) is distinct from v_season.church_id
      )
  ) then
    raise exception using errcode = '23514',
      message = 'Regrouping plan contains a missing or cross-church canonical person.';
  end if;

  -- Group IDs are canonical group IDs for existing groups and stable plan keys
  -- for new groups. Period metadata is passed through so a mid-season apply
  -- cannot collapse an existing group history into the current date.
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', coalesce(rpg.source_group_id::text, 'plan-' || rpg.id::text),
      'source_group_id', rpg.source_group_id,
      'name', rpg.name,
      'color_hex', rpg.color_hex,
      'sort_order', rpg.sort_order,
      'leader_person_id', rpg.leader_person_id,
      'is_new_member_group', rpg.is_new_member_group,
      'climbing_threshold', rpg.climbing_threshold,
      'starts_week_date', coalesce(rpg.starts_week_date, v_season.effective_week_date),
      'ends_week_date', rpg.ends_week_date,
      'plan_status', rpg.plan_status
    )
    order by rpg.sort_order, rpg.name
  ), '[]'::jsonb)
  into v_groups
  from public.regrouping_plan_groups rpg
  where rpg.season_id = p_season_id
    and rpg.plan_status = 'active';

  -- Plan assignments already carry canonical person and source-membership
  -- references. Do not resolve identity through the retired directory or the
  -- people primary-profile cache; people and department details are only used
  -- for canonical display/seed values. The old directory ID is deliberately
  -- omitted from this payload.
  select coalesce(jsonb_agg(
    jsonb_build_object(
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
      'source_membership_id', rpa.source_membership_id,
      'phase2_membership_id', rpa.source_membership_id,
      'sort_order', rpa.sort_order,
      'starts_week_date', coalesce(rpa.starts_week_date, rpg.starts_week_date, v_season.effective_week_date),
      'ends_week_date', coalesce(rpa.ends_week_date, rpg.ends_week_date)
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
   and private.resolve_person_write_church(p.id) = v_season.church_id
  left join public.person_department_details pd
    on pd.person_id = p.id
   and pd.department_id = v_season.department_id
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

  -- The canonical result is intentionally counted by membership_id. The
  -- nullable legacy pointer is not a write acknowledgement and is never used
  -- to decide whether this season can be marked applied.
  with saved as (
    select membership_id
    from public.save_regrouping_memberships_canonical(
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

ALTER FUNCTION public.apply_regrouping_season(uuid) OWNER TO postgres;

-- The applied-season trigger invokes this helper after the season status
-- changes. It now synchronizes only plan-to-group identity and display
-- metadata. Membership periods are already materialized by the canonical
-- writer above and are deliberately left untouched, so an after-trigger cannot
-- rewrite KST boundaries or historical role periods.
CREATE OR REPLACE FUNCTION public.repair_applied_regrouping_live_state(p_season_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    coalesce(auth.role(), '') = 'service_role'
    or (
      auth.uid() is not null
      and (
        coalesce(public.check_is_master(), false)
        or coalesce(public.can_manage_department(v_season.church_id, v_season.department_id), false)
      )
    )
  ) then
    raise exception 'not allowed to repair applied regrouping season.';
  end if;

  create temporary table if not exists pg_temp.regrouping_canonical_group_resolution (
    plan_group_id uuid primary key,
    live_group_id uuid not null
  ) on commit drop;
  truncate table pg_temp.regrouping_canonical_group_resolution;

  -- Resolve by an explicit canonical group ID first, otherwise by an exact
  -- name only when that name identifies one group in this department.
  insert into pg_temp.regrouping_canonical_group_resolution (plan_group_id, live_group_id)
  select rpg.id, min(g.id::text)::uuid
  from public.regrouping_plan_groups rpg
  join public.groups g
    on g.church_id = v_season.church_id
   and g.department_id = v_season.department_id
   and (
     (rpg.source_group_id is not null and g.id = rpg.source_group_id)
     or (rpg.source_group_id is null and g.name = rpg.name)
   )
  where rpg.season_id = p_season_id
  group by rpg.id
  having count(*) = 1;

  if exists (
    select 1
    from public.regrouping_plan_groups rpg
    where rpg.season_id = p_season_id
      and rpg.plan_status = 'active'
      and not exists (
        select 1
        from pg_temp.regrouping_canonical_group_resolution resolved
        where resolved.plan_group_id = rpg.id
      )
  ) then
    raise exception using errcode = '23514',
      message = 'Applied season has an ambiguous or missing canonical group.';
  end if;

  -- Keep the plan pointer canonical without changing any membership period.
  update public.regrouping_plan_groups rpg
  set source_group_id = resolved.live_group_id
  from pg_temp.regrouping_canonical_group_resolution resolved
  where rpg.id = resolved.plan_group_id
    and rpg.source_group_id is distinct from resolved.live_group_id;

  update public.groups g
  set is_new_member_group = rpg.is_new_member_group,
      climbing_threshold = case
        when rpg.is_new_member_group then coalesce(rpg.climbing_threshold, 4)
        else null
      end
  from public.regrouping_plan_groups rpg
  join pg_temp.regrouping_canonical_group_resolution resolved
    on resolved.plan_group_id = rpg.id
  where g.id = resolved.live_group_id
    and rpg.plan_status = 'active'
    and g.church_id = v_season.church_id
    and g.department_id = v_season.department_id;
end;
$function$;

ALTER FUNCTION public.repair_applied_regrouping_live_state(uuid) OWNER TO postgres;
