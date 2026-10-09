-- Canonical current-season registration without a member_directory read.
--
-- This bounded candidate replaces only the five-argument, SECURITY DEFINER
-- register_current_regrouping_season implementation.  The four-argument
-- wrapper, writers, triggers, deletion paths, and authority helpers remain
-- untouched.  Existing regrouping season/group/assignment IDs, periods,
-- ranking, legacy source pointer, and conflict behavior are preserved.
--
-- The assignment return/write contract has no family/detail columns.  The
-- canonical display source is people.display_name; department-owned details
-- remain in person_department_details and are intentionally not joined here.
-- A speculative detail join would change assignment cardinality and could
-- cross a department boundary.
--
-- Apply only to the isolated local clone.  This file does not access DEV or a
-- remote database.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE
  v_definition text;
  v_kind "char";
  v_volatility "char";
  v_security boolean;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL
     OR to_regclass('public.regrouping_seasons') IS NULL
     OR to_regclass('public.regrouping_plan_groups') IS NULL
     OR to_regclass('public.regrouping_plan_assignments') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL
     OR to_regprocedure('public.register_current_regrouping_season(uuid,uuid,text,date)') IS NULL
     OR to_regprocedure('public.register_current_regrouping_season(uuid,uuid,text,date,date)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical current-season source, authority helper, or overload is missing';
  END IF;

  SELECT p.prokind, p.provolatile, p.prosecdef, pg_get_functiondef(p.oid)
    INTO v_kind, v_volatility, v_security, v_definition
  FROM pg_proc p
  WHERE p.oid = 'public.register_current_regrouping_season(uuid,uuid,text,date,date)'::regprocedure;

  IF v_kind <> 'f' OR v_volatility <> 'v' OR NOT v_security THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'register_current_regrouping_season is no longer the expected SECURITY DEFINER writer';
  END IF;
  IF coalesce(v_definition, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'register_current_regrouping_season has a retired group/profile dependency';
  END IF;
  IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) = 0
     OR position('legacy_member_directory_id' IN lower(coalesce(v_definition, ''))) = 0
     OR position('md.full_name' IN lower(coalesce(v_definition, ''))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'expected legacy display fallback was not found; refusing to replace an unexpected function';
  END IF;
  IF position('can_manage_department(p_church_id, p_department_id)' IN coalesce(v_definition, '')) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical department authority guard is missing';
  END IF;
  IF position('source_member_directory_id' IN lower(coalesce(v_definition, ''))) = 0
     OR position('starts_week_date' IN lower(coalesce(v_definition, ''))) = 0
     OR position('ends_week_date' IN lower(coalesce(v_definition, ''))) = 0
     OR position('on conflict do nothing' IN lower(coalesce(v_definition, ''))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'current-season assignment period/source/conflict contract is not recognizable';
  END IF;
END
$guard$;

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
      coalesce(p.display_name, '') as display_name,
      greatest(coalesce(public.phase3_week_start(cm.starts_at::date), p_effective_week_date), p_effective_week_date) as starts_week_date
    from canonical_memberships cm
    left join public.regrouping_plan_groups rpg
      on rpg.season_id = v_season_id
     and rpg.source_group_id = cm.group_id
    left join public.people p on p.id = cm.person_id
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

DO $verify$
DECLARE
  v_definition text;
  v_wrapper text;
BEGIN
  SELECT pg_get_functiondef('public.register_current_regrouping_season(uuid,uuid,text,date,date)'::regprocedure)
    INTO v_definition;
  IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) > 0
     OR coalesce(v_definition, '') ~* 'public[.]member_profiles|public[.]group_members'
     OR position('md.full_name' IN lower(coalesce(v_definition, ''))) > 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'current-season registration still directly reads a retired directory/profile source';
  END IF;
  IF position('public.people p' IN lower(coalesce(v_definition, ''))) = 0
     OR position('public.memberships m' IN lower(coalesce(v_definition, ''))) = 0
     OR position('can_manage_department(p_church_id, p_department_id)' IN coalesce(v_definition, '')) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical people/membership source or department authority guard was lost';
  END IF;
  IF position('source_member_directory_id' IN lower(coalesce(v_definition, ''))) = 0
     OR position('legacy_member_directory_id' IN lower(coalesce(v_definition, ''))) = 0
     OR position('starts_week_date' IN lower(coalesce(v_definition, ''))) = 0
     OR position('ends_week_date' IN lower(coalesce(v_definition, ''))) = 0
     OR position('on conflict do nothing' IN lower(coalesce(v_definition, ''))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'current-season assignment contract changed unexpectedly';
  END IF;
  SELECT pg_get_functiondef('public.register_current_regrouping_season(uuid,uuid,text,date)'::regprocedure)
    INTO v_wrapper;
  IF position('public.register_current_regrouping_season(' IN lower(coalesce(v_wrapper, ''))) = 0
     OR position('null::date' IN lower(coalesce(v_wrapper, ''))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'four-argument current-season wrapper contract changed unexpectedly';
  END IF;
  RAISE NOTICE 'PASS: current-season registration uses people/memberships and retains canonical department authority and assignment periods.';
END
$verify$;

COMMIT;
