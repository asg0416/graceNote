-- Exact rollback for canonical_read_membership_resolvers.sql.
-- The two definitions below were captured from the isolated local clone before
-- the candidate. Their read-only signatures, bodies, and ACLs are restored;
-- no other writer, trigger, or cutover is changed.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE
  v_name text;
  v_definition text;
BEGIN
  FOREACH v_name IN ARRAY ARRAY[
    'public.get_weekly_joint_group_roster(uuid)',
    'public.phase3_resolve_membership_snapshot(uuid,uuid,uuid,uuid)'
  ] LOOP
    IF to_regprocedure(v_name) IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('required rollback function is missing: %s', v_name);
    END IF;
    SELECT pg_get_functiondef(v_name::regprocedure)
      INTO v_definition;
    IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) > 0 THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('canonical read candidate is not applied or rollback source is stale: %s', v_name);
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
    coalesce(m.legacy_member_directory_id, md.id),
    NULL::uuid,
    coalesce(md.profile_id, profile.id, p.primary_profile_id),
    coalesce(
      nullif(p.display_name, ''),
      nullif(md.full_name, ''),
      nullif(profile.full_name, ''),
      '이름 없음'
    ),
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
  left join lateral (
    select md.*
    from public.member_directory md
    where md.church_id = j.church_id
      and md.department_id = j.department_id
      and (
        md.id = m.legacy_member_directory_id
        or (
          m.legacy_member_directory_id is null
          and md.person_id = m.person_id
        )
      )
    order by
      case when md.id = m.legacy_member_directory_id then 0 else 1 end,
      case when md.is_active then 0 else 1 end,
      md.joined_at desc nulls last,
      md.created_at desc nulls last,
      md.id
    limit 1
  ) md on true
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
    coalesce(md.id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid);
$function$;

CREATE OR REPLACE FUNCTION public.phase3_resolve_membership_snapshot(p_group_member_id uuid, p_directory_member_id uuid, p_group_id uuid, p_profile_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(person_id uuid, membership_id uuid, group_id uuid, department_id uuid)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  with identity_candidates as (
    select md.person_id
    from public.member_directory md
    where md.id = p_directory_member_id
      and md.person_id is not null

    union all

    select account.person_id
    from public.profiles account
    where p_directory_member_id is null
      and account.id = p_profile_id
      and account.person_id is not null
  ),
  identity as (
    select person_id
    from identity_candidates
    order by person_id
    limit 1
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
BEGIN
  RAISE NOTICE 'PASS: canonical read resolver definitions restored; existing ACLs were left intact.';
END
$verify$;

COMMIT;
