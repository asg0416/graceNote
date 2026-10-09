-- Preserve installed DEV clients until their explicit legacy-ID cutover.
-- JSON access is absent-safe after the column is removed; the cutover replaces this function.
BEGIN;
CREATE OR REPLACE FUNCTION public.phase3_resolve_membership_snapshot(p_group_member_id uuid, p_directory_member_id uuid, p_group_id uuid, p_profile_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(person_id uuid, membership_id uuid, group_id uuid, department_id uuid)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  with identity_candidates as (
    select m.person_id
    from public.memberships m
    join public.people p on p.id=m.person_id
    where p_group_member_id is not null
      and to_jsonb(m)->>'legacy_group_member_id'=p_group_member_id::text

    union all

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
    select m.person_id, m.id as membership_id, m.group_id, m.department_id,
      0 as priority, m.status, m.updated_at
    from public.memberships m
    join identity i on i.person_id=m.person_id
    where p_group_member_id is not null
      and to_jsonb(m)->>'legacy_group_member_id'=p_group_member_id::text
      and (p_group_id is null or m.group_id=p_group_id)

    union all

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
COMMIT;
