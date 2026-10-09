-- Canonical read-only membership resolution without direct member_directory reads.
--
-- This bounded candidate replaces only two STABLE, SECURITY INVOKER read
-- functions. Writers, delete/erasure paths, triggers, and authority cutovers
-- are intentionally out of scope.
--
-- get_weekly_joint_group_roster keeps its existing church/group/week scope,
-- membership period, and leader ordering rules. It returns the nullable legacy
-- pointer from memberships and the basic display name from people.
-- phase3_resolve_membership_snapshot keeps its deprecated parameters and
-- priority contract, but resolves a supplied directory pointer through the
-- canonical memberships.legacy_member_directory_id field and verifies people.
-- Neither function has family/detail columns in its return contract; callers
-- needing department-owned family data must read person_department_details by
-- the exact department_id. No speculative join is added here because it would
-- alter cardinality and expose a different department's details.
--
-- Apply and test only on an isolated local clone. No DEV or remote database
-- access is performed by this file.

\set ON_ERROR_STOP on
BEGIN;
DO $guard$
DECLARE
  v_name text;
  v_definition text;
  v_kind "char";
  v_volatility "char";
  v_security boolean;
  v_expected_legacy_resolver boolean;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL
     OR to_regclass('public.weekly_joint_groups') IS NULL
     OR to_regclass('public.weeks') IS NULL
     OR to_regclass('public.groups') IS NULL
     OR to_regprocedure('public.weekly_joint_group_scope_is_valid(uuid,uuid,uuid,uuid,uuid)') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical read source, scope helper, or weekly joint group table is missing';
  END IF;

  FOREACH v_name IN ARRAY ARRAY[
    'public.get_weekly_joint_group_roster(uuid)',
    'public.phase3_resolve_membership_snapshot(uuid,uuid,uuid,uuid)'
  ] LOOP
    IF to_regprocedure(v_name) IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('required read-only function is missing: %s', v_name);
    END IF;
    SELECT p.prokind, p.provolatile, p.prosecdef, pg_get_functiondef(p.oid)
      INTO v_kind, v_volatility, v_security, v_definition
    FROM pg_proc p
    WHERE p.oid = v_name::regprocedure;
    v_expected_legacy_resolver :=
      v_name = 'public.phase3_resolve_membership_snapshot(uuid,uuid,uuid,uuid)'
      AND coalesce(v_definition, '') ~* 'public[.]member_profiles'
      AND coalesce(v_definition, '') !~* 'public[.]group_members'
      AND position('public.member_directory' IN lower(coalesce(v_definition, ''))) = 0;
    IF v_kind <> 'f' OR v_volatility <> 's' OR v_security THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('target is no longer a stable invoker read: %s', v_name);
    END IF;
    IF coalesce(v_definition, '') ~* 'public[.]member_profiles|public[.]group_members'
       AND NOT v_expected_legacy_resolver THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('target has a retired group/profile dependency: %s', v_name);
    END IF;
    IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) = 0
       AND NOT v_expected_legacy_resolver THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('read candidate has no expected direct member_directory source to replace: %s', v_name);
    END IF;
  END LOOP;
END
$guard$;

CREATE OR REPLACE FUNCTION public.get_weekly_joint_group_roster(p_joint_group_id uuid)
 RETURNS TABLE(joint_group_id uuid, week_id uuid, group_id uuid, person_id uuid, membership_id uuid, directory_member_id uuid, group_member_id uuid, profile_id uuid, display_name text, role text)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select distinct on (m.person_id)
    j.id,
    j.week_id,
    j.source_group_id,
    m.person_id,
    m.id,
    m.legacy_member_directory_id,
    NULL::uuid,
    coalesce(profile.id, p.primary_profile_id),
    coalesce(nullif(p.display_name, ''), '이름 없음'),
    m.role
  from public.weekly_joint_groups j
  join public.weeks w
    on w.id = j.week_id
   and w.church_id = j.church_id
  join public.groups source_group
    on source_group.id = j.source_group_id
   and source_group.church_id = j.church_id
   and source_group.department_id = j.department_id
  join public.memberships m
    on m.group_id = j.source_group_id
   and m.church_id = j.church_id
   and m.department_id = j.department_id
   and m.status in ('active', 'ended')
   and (m.starts_at is null
     or m.starts_at < ((w.week_date + 7)::timestamp at time zone 'Asia/Seoul'))
   and (m.ends_at is null
     or m.ends_at >= (w.week_date::timestamp at time zone 'Asia/Seoul'))
  join public.people p on p.id = m.person_id
  left join public.profiles profile on profile.person_id = m.person_id
  where j.id = p_joint_group_id
    and public.weekly_joint_group_scope_is_valid(
      j.church_id,
      j.department_id,
      j.week_id,
      j.acting_group_id,
      j.source_group_id
    )
    and (
      public.check_is_master()
      or public.can_manage_department(j.church_id, j.department_id)
      or public.can_manage_group_week_record_submission(
        j.acting_group_id,
        j.week_id,
        j.church_id
      )
      or public.can_manage_group_week_record_submission(
        j.source_group_id,
        j.week_id,
        j.church_id
      )
    )
  order by
    m.person_id,
    case when m.role = 'leader' then 0 else 1 end,
    case when m.status = 'active' then 0 else 1 end,
    m.starts_at desc nulls last,
    m.updated_at desc nulls last,
    coalesce(m.legacy_member_directory_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid);
$function$;

CREATE OR REPLACE FUNCTION public.phase3_resolve_membership_snapshot(p_group_member_id uuid, p_directory_member_id uuid, p_group_id uuid, p_profile_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(person_id uuid, membership_id uuid, group_id uuid, department_id uuid)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  with identity_candidates as (
    select m.person_id
    from public.memberships m
    join public.people p on p.id = m.person_id
    where p_directory_member_id is not null
      and m.legacy_member_directory_id = p_directory_member_id

    union all

    select account.person_id
    from public.profiles account
    join public.people p on p.id = account.person_id
    where p_directory_member_id is null
      and account.id = p_profile_id
      and account.person_id is not null
  ),
  identity as (
    select min(person_id::text)::uuid as person_id
    from identity_candidates
    having count(distinct person_id) = 1
  ),
  membership_candidates as (
    select
      m.person_id,
      m.id as membership_id,
      m.group_id,
      m.department_id,
      1 as priority,
      m.status,
      m.updated_at
    from public.memberships m
    join identity i on i.person_id = m.person_id
    where p_directory_member_id is not null
      and m.legacy_member_directory_id = p_directory_member_id
      and (p_group_id is null or m.group_id = p_group_id)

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
    join identity i on i.person_id = m.person_id
    where p_group_id is null or m.group_id = p_group_id
  ),
  best_membership as (
    select *
    from membership_candidates
    order by
      priority,
      case status when 'active' then 0 when 'inactive' then 1 else 2 end,
      updated_at desc nulls last,
      membership_id
    limit 1
  )
  select
    coalesce(bm.person_id, i.person_id) as person_id,
    bm.membership_id,
    coalesce(p_group_id, bm.group_id) as group_id,
    coalesce(bm.department_id, g.department_id) as department_id
  from (select 1) seed
  left join identity i on true
  left join best_membership bm on true
  left join public.groups g on g.id = coalesce(p_group_id, bm.group_id);
$function$;
DO $verify$
DECLARE
  v_name text;
  v_definition text;
BEGIN
  FOREACH v_name IN ARRAY ARRAY[
    'public.get_weekly_joint_group_roster(uuid)',
    'public.phase3_resolve_membership_snapshot(uuid,uuid,uuid,uuid)'
  ] LOOP
    SELECT pg_get_functiondef(v_name::regprocedure)
      INTO v_definition;
    IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) > 0
       OR coalesce(v_definition, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('read-only function still has a retired direct source: %s', v_name);
    END IF;
    IF position('public.people' IN lower(coalesce(v_definition, ''))) = 0
       OR position('public.memberships' IN lower(coalesce(v_definition, ''))) = 0 THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('read-only function is missing canonical people/membership source: %s', v_name);
    END IF;
  END LOOP;
  IF position('public.weekly_joint_group_scope_is_valid' IN lower(pg_get_functiondef('public.get_weekly_joint_group_roster(uuid)'::regprocedure))) = 0
     OR position('public.can_manage_department' IN lower(pg_get_functiondef('public.get_weekly_joint_group_roster(uuid)'::regprocedure))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'weekly roster scope contract was not preserved';
  END IF;
  IF position('legacy_member_directory_id' IN lower(pg_get_functiondef('public.phase3_resolve_membership_snapshot(uuid,uuid,uuid,uuid)'::regprocedure))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'snapshot resolver no longer uses the canonical membership legacy pointer';
  END IF;
  RAISE NOTICE 'PASS: read-only roster and snapshot resolver definitions now use people/memberships without direct member_directory reads.';
END
$verify$;

COMMIT;
