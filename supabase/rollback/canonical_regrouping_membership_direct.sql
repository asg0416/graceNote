-- Exact rollback for canonical_regrouping_membership_direct.sql.
-- The captured definitions are the pre-candidate unchecked overloads. No data
-- or public.member_directory rows are changed by this rollback.
BEGIN;

DROP FUNCTION IF EXISTS public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb);
DROP FUNCTION IF EXISTS public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb,date);
DROP FUNCTION IF EXISTS private.save_regrouping_memberships_direct_core(uuid,uuid,jsonb,jsonb,date);

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships_unchecked(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamp with time zone := now();
  v_group jsonb;
  v_assignment jsonb;
  v_assignment_index bigint;
  v_map record;
  v_client_group_id text;
  v_group_id uuid;
  v_group_name text;
  v_group_color text;
  v_member_directory_id uuid;
  v_source_membership_id uuid;
  v_source_member_directory_id uuid;
  v_resolved_membership_id uuid;
  v_resolved_person_id uuid;
  v_resolved_legacy_id uuid;
  v_raw_id uuid;
  v_identity_count integer;
  v_role_in_group text;
  v_person_id uuid;
  v_person public.people%rowtype;
  v_person_found boolean;
  v_department_detail public.person_department_details%rowtype;
  v_detail_found boolean;
  v_saved public.member_directory%rowtype;
  v_full_name text;
  v_phone text;
  v_birth_date date;
  v_wedding_anniversary date;
  v_avatar_url text;
  v_family_name text;
  v_spouse_name text;
  v_children_info text;
  v_notes text;
  v_updated_count integer;
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  create temporary table if not exists pg_temp.regrouping_group_map (
    client_group_id text primary key,
    group_id uuid not null,
    group_name text not null
  ) on commit drop;

  create temporary table if not exists pg_temp.regrouping_assignment_map (
    assignment_index bigint primary key,
    client_member_id text,
    member_directory_id uuid,
    source_membership_id uuid,
    source_member_directory_id uuid,
    person_id uuid,
    group_id uuid,
    group_name text,
    full_name text,
    phone text
  ) on commit drop;

  truncate table pg_temp.regrouping_group_map;
  truncate table pg_temp.regrouping_assignment_map;

  for v_group in select * from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb))
  loop
    v_client_group_id := nullif(v_group->>'id', '');
    v_group_name := nullif(btrim(v_group->>'name'), '');
    v_group_color := nullif(v_group->>'color_hex', '');

    if v_group_name is null then
      continue;
    end if;

    if public.phase3_is_uuid(v_client_group_id) then
      update public.groups
      set name = v_group_name,
          color_hex = coalesce(v_group_color, color_hex),
          department_id = p_department_id,
          church_id = p_church_id,
          is_active = true,
          ended_at = null
      where id = v_client_group_id::uuid
        and church_id = p_church_id
      returning id into v_group_id;
    else
      v_group_id := null;
    end if;

    if v_group_id is null then
      insert into public.groups (
        church_id,
        department_id,
        name,
        color_hex,
        is_active,
        ended_at
      )
      values (
        p_church_id,
        p_department_id,
        v_group_name,
        coalesce(v_group_color, '#4f46e5'),
        true,
        null
      )
      on conflict (church_id, department_id, name) do update
      set color_hex = coalesce(excluded.color_hex, public.groups.color_hex),
          is_active = true,
          ended_at = null
      returning id into v_group_id;
    end if;

    insert into pg_temp.regrouping_group_map (client_group_id, group_id, group_name)
    values (coalesce(v_client_group_id, v_group_id::text), v_group_id, v_group_name)
    on conflict (client_group_id) do update
    set group_id = excluded.group_id,
        group_name = excluded.group_name;
  end loop;

  update public.groups g
  set is_active = false,
      ended_at = coalesce(g.ended_at, v_now)
  where g.church_id = p_church_id
    and g.department_id = p_department_id
    and g.is_active = true
    and not exists (
      select 1
      from pg_temp.regrouping_group_map gm
      where gm.group_id = g.id
    );

  for v_assignment, v_assignment_index in
    select value, ordinality
    from jsonb_array_elements(coalesce(p_assignments, '[]'::jsonb)) with ordinality
  loop
    v_client_group_id := nullif(v_assignment->>'group_id', '');
    v_group_id := null;
    v_group_name := null;

    if v_client_group_id is not null then
      select gm.group_id, gm.group_name
      into v_group_id, v_group_name
      from pg_temp.regrouping_group_map gm
      where gm.client_group_id = v_client_group_id
         or gm.group_id::text = v_client_group_id
      limit 1;
    end if;

    v_member_directory_id := null;
    if public.phase3_is_uuid(nullif(v_assignment->>'id', '')) then
      v_member_directory_id := (v_assignment->>'id')::uuid;
    end if;

    insert into pg_temp.regrouping_assignment_map (
      assignment_index,
      client_member_id,
      member_directory_id,
      source_membership_id,
      source_member_directory_id,
      person_id,
      group_id,
      group_name,
      full_name,
      phone
    )
    values (
      v_assignment_index,
      nullif(v_assignment->>'id', ''),
      v_member_directory_id,
      case
        when public.phase3_is_uuid(nullif(coalesce(
          v_assignment->>'source_membership_id',
          v_assignment->>'phase2_membership_id',
          v_assignment->>'membership_id'
        ), ''))
          then nullif(coalesce(
            v_assignment->>'source_membership_id',
            v_assignment->>'phase2_membership_id',
            v_assignment->>'membership_id'
          ), '')::uuid
        else null
      end,
      case
        when public.phase3_is_uuid(nullif(v_assignment->>'source_member_directory_id', ''))
          then nullif(v_assignment->>'source_member_directory_id', '')::uuid
        else null
      end,
      case when public.phase3_is_uuid(nullif(coalesce(v_assignment->>'person_id', v_assignment->>'phase2_person_id'), ''))
        then nullif(coalesce(v_assignment->>'person_id', v_assignment->>'phase2_person_id'), '')::uuid
        else null
      end,
      v_group_id,
      v_group_name,
      nullif(btrim(v_assignment->>'full_name'), ''),
      public.phase2_normalize_phone(v_assignment->>'phone')
    );
  end loop;

  -- Resolve every optional legacy pointer through canonical memberships. The
  -- directory projection is never consulted for identity, name, or phone.
  for v_map in
    select *
    from pg_temp.regrouping_assignment_map
    order by assignment_index
  loop
    v_raw_id := v_map.member_directory_id;
    v_source_membership_id := v_map.source_membership_id;
    v_source_member_directory_id := v_map.source_member_directory_id;
    v_resolved_membership_id := null;
    v_resolved_person_id := null;
    v_resolved_legacy_id := null;

    -- Older callers put a UUID in id. Treat it as a canonical membership ID
    -- when one exists; otherwise it is only an explicit legacy projection
    -- pointer. It is never matched by display fields.
    if v_source_membership_id is null
       and v_source_member_directory_id is null
       and v_raw_id is not null
    then
      if exists (select 1 from public.memberships m where m.id = v_raw_id) then
        v_source_membership_id := v_raw_id;
      else
        v_source_member_directory_id := v_raw_id;
      end if;
    end if;

    if v_source_membership_id is not null then
      select m.id, m.person_id, m.legacy_member_directory_id
      into v_resolved_membership_id, v_resolved_person_id, v_resolved_legacy_id
      from public.memberships m
      where m.id = v_source_membership_id
        and m.church_id = p_church_id
        and m.department_id = p_department_id;

      if v_resolved_membership_id is null then
        raise exception 'Canonical source membership is outside the target church or department.';
      end if;

      if v_map.person_id is not null
         and v_map.person_id <> v_resolved_person_id
      then
        raise exception 'Canonical source membership and person do not match.';
      end if;
    elsif v_source_member_directory_id is not null then
      select count(distinct m.person_id),
             (array_agg(distinct m.person_id order by m.person_id))[1]
      into v_identity_count, v_resolved_person_id
      from public.memberships m
      where m.church_id = p_church_id
        and m.department_id = p_department_id
        and m.legacy_member_directory_id = v_source_member_directory_id;

      if v_identity_count = 0 then
        raise exception 'Canonical membership for source directory pointer was not found.';
      end if;
      if v_identity_count > 1 then
        raise exception 'Source directory pointer resolves to multiple canonical people.';
      end if;
      if v_map.person_id is not null
         and v_map.person_id <> v_resolved_person_id
      then
        raise exception 'Source directory pointer and person do not match.';
      end if;

      select m.id, m.person_id, m.legacy_member_directory_id
      into v_resolved_membership_id, v_resolved_person_id, v_resolved_legacy_id
      from public.memberships m
      where m.church_id = p_church_id
        and m.department_id = p_department_id
        and m.legacy_member_directory_id = v_source_member_directory_id
        and (
          (v_map.group_id is null and m.group_id is null)
          or (v_map.group_id is not null and m.group_id = v_map.group_id)
        )
      order by
        case when m.status = 'active' then 0 else 1 end,
        m.updated_at desc nulls last,
        m.starts_at desc nulls last,
        m.id
      limit 1;

      if v_resolved_membership_id is null then
        select m.id, m.person_id, m.legacy_member_directory_id
        into v_resolved_membership_id, v_resolved_person_id, v_resolved_legacy_id
        from public.memberships m
        where m.church_id = p_church_id
          and m.department_id = p_department_id
          and m.legacy_member_directory_id = v_source_member_directory_id
        order by
          case when m.status = 'active' then 0 else 1 end,
          m.updated_at desc nulls last,
          m.starts_at desc nulls last,
          m.id
        limit 1;
      end if;
    elsif v_map.person_id is not null then
      select m.id, m.person_id, m.legacy_member_directory_id
      into v_resolved_membership_id, v_resolved_person_id, v_resolved_legacy_id
      from public.memberships m
      where m.church_id = p_church_id
        and m.department_id = p_department_id
        and m.person_id = v_map.person_id
        and (
          (v_map.group_id is null and m.group_id is null)
          or (v_map.group_id is not null and m.group_id = v_map.group_id)
        )
      order by
        case when m.status = 'active' then 0 else 1 end,
        m.updated_at desc nulls last,
        m.starts_at desc nulls last,
        m.id
      limit 1;
      v_resolved_person_id := coalesce(v_resolved_person_id, v_map.person_id);
    end if;

    if v_resolved_person_id is null then
      v_resolved_person_id := v_map.person_id;
    end if;

    if v_source_membership_id is not null
       and v_resolved_membership_id is null
    then
      raise exception 'Canonical source membership could not be resolved.';
    end if;
    if v_source_member_directory_id is not null
       and v_resolved_membership_id is null
    then
      raise exception 'Canonical source directory pointer could not be resolved.';
    end if;

    if v_resolved_person_id is not null
       and not exists (
         select 1
         from public.people p
         where p.id = v_resolved_person_id
           and p.church_id = p_church_id
       )
    then
      raise exception 'Canonical person is missing from the target church.';
    end if;

    update pg_temp.regrouping_assignment_map a
    set source_membership_id = coalesce(v_resolved_membership_id, a.source_membership_id),
        source_member_directory_id = coalesce(v_source_member_directory_id, a.source_member_directory_id),
        person_id = v_resolved_person_id,
        member_directory_id = coalesce(v_resolved_legacy_id, v_source_member_directory_id)
    where a.assignment_index = v_map.assignment_index;
  end loop;

  if exists (
    select 1
    from pg_temp.regrouping_assignment_map a
    where a.group_id is not null
    group by a.group_id, coalesce(a.person_id::text, a.full_name || '|' || coalesce(a.phone, ''))
    having count(*) > 1
  ) then
    raise exception '같은 조에 같은 성도가 중복 편성되어 있습니다.';
  end if;

  update public.member_directory md
  set is_active = false,
      left_at = coalesce(md.left_at, v_now)
  where md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active is not false
    and not exists (
      select 1
      from pg_temp.regrouping_assignment_map a
      where a.member_directory_id = md.id
    );

  for v_map in
    select *
    from pg_temp.regrouping_assignment_map
    order by assignment_index
  loop
    v_assignment := coalesce(p_assignments, '[]'::jsonb) -> (v_map.assignment_index - 1)::integer;
    v_group_id := v_map.group_id;
    v_group_name := v_map.group_name;
    v_member_directory_id := v_map.member_directory_id;
    v_person_id := v_map.person_id;
    v_role_in_group := coalesce(nullif(v_assignment->>'role_in_group', ''), 'member');

    -- Resolve person-wide values from people and department detail values
    -- from the destination key. Assignment JSON is not a source-detail
    -- fallback.
    v_person_found := false;
    v_detail_found := false;
    v_person := null;
    v_department_detail := null;
    v_full_name := nullif(btrim(v_assignment->>'full_name'), '');
    v_phone := public.phase2_normalize_phone(v_assignment->>'phone');
    v_birth_date := case
      when nullif(v_assignment->>'birth_date', '') is not null then (v_assignment->>'birth_date')::date
      else null
    end;
    v_wedding_anniversary := case
      when nullif(v_assignment->>'wedding_anniversary', '') is not null then (v_assignment->>'wedding_anniversary')::date
      else null
    end;
    v_avatar_url := nullif(v_assignment->>'avatar_url', '');
    v_family_name := null;
    v_spouse_name := null;
    v_children_info := null;
    v_notes := null;

    if v_person_id is not null then
      select *
      into v_person
      from public.people
      where id = v_person_id
        and church_id = p_church_id;
      v_person_found := found;

      if not v_person_found then
        raise exception 'Canonical person is missing from the target church.';
      end if;

      v_full_name := coalesce(nullif(btrim(v_person.display_name), ''), v_full_name);
      v_phone := coalesce(v_person.normalized_phone, v_phone);
      v_birth_date := v_person.birth_date;
      v_wedding_anniversary := v_person.wedding_anniversary;
      v_avatar_url := v_person.avatar_url;

      select pdd.*
      into v_department_detail
      from public.person_department_details AS pdd
      where pdd.person_id = v_person_id
        and pdd.department_id = p_department_id;
      v_detail_found := found;

      if v_detail_found then
        v_family_name := v_department_detail.family_name;
        v_spouse_name := v_department_detail.spouse_name;
        v_children_info := v_department_detail.children_info;
        v_notes := v_department_detail.notes;
      end if;
    end if;

    -- An existing projection is updated only after its canonical membership
    -- pointer has established church, department, and person identity. No
    -- projection fields are read for matching.
    if v_member_directory_id is not null then
      update public.member_directory md
      set department_id = p_department_id,
          group_name = v_group_name,
          role_in_group = v_role_in_group,
          is_active = true,
          left_at = null
      where md.id = v_member_directory_id
        and md.church_id = p_church_id
        and md.department_id = p_department_id
        and (v_person_id is null or md.person_id = v_person_id);
      get diagnostics v_updated_count = row_count;

      if v_updated_count <> 1 then
        raise exception 'Canonical source directory pointer is unavailable or does not match the person.';
      end if;

      if v_person_id is not null then
        insert into public.person_department_details (
          person_id,
          department_id
        )
        values (
          v_person_id,
          p_department_id
        )
        on conflict on constraint person_department_details_pkey do nothing;
      end if;

      member_directory_id := v_member_directory_id;
      return next;
      continue;
    end if;

    v_saved := public.upsert_member_person_membership(
      null,
      p_church_id,
      p_department_id,
      v_full_name,
      v_phone,
      v_group_name,
      v_role_in_group,
      v_family_name,
      v_spouse_name,
      v_children_info,
      v_birth_date,
      v_wedding_anniversary,
      v_notes,
      v_avatar_url,
      case when public.phase3_is_uuid(nullif(v_assignment->>'profile_id', '')) then (v_assignment->>'profile_id')::uuid else null end,
      v_person_id,
      true
    );

    member_directory_id := v_saved.id;
    return next;
  end loop;
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships_unchecked(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb, p_effective_week_date date)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_called_at timestamp with time zone := now();
  v_assignment jsonb;
  v_assignment_index bigint;
  v_map record;
  v_source_membership_id uuid;
  v_source_member_directory_id uuid;
  v_resolved_membership_id uuid;
  v_resolved_person_id uuid;
  v_resolved_legacy_id uuid;
  v_raw_id uuid;
  v_identity_count integer;
  v_effective_start date := coalesce(p_effective_week_date, current_date);
  v_effective_end timestamp with time zone := (coalesce(p_effective_week_date, current_date)::timestamp - interval '1 second');
  v_current_week date := public.phase3_week_start(current_date);
  v_clamp_starts_to_effective_week boolean := false;
  v_active_groups jsonb;
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  create temporary table if not exists pg_temp.regrouping_effective_saved (
    member_directory_id uuid primary key
  ) on commit drop;

  create temporary table if not exists pg_temp.regrouping_effective_groups (
    client_group_id text,
    group_id uuid,
    group_name text,
    plan_status text,
    starts_week_date date,
    ends_week_date date
  ) on commit drop;

  create temporary table if not exists pg_temp.regrouping_effective_assignments (
    assignment_index bigint primary key,
    client_member_id text,
    member_directory_id uuid,
    source_membership_id uuid,
    source_member_directory_id uuid,
    person_id uuid,
    group_id uuid,
    group_name text,
    full_name text,
    phone text,
    starts_week_date date,
    ends_week_date date
  ) on commit drop;

  create temporary table if not exists pg_temp.regrouping_effective_membership_targets (
    membership_id uuid primary key
  ) on commit drop;

  truncate table pg_temp.regrouping_effective_saved;
  truncate table pg_temp.regrouping_effective_groups;
  truncate table pg_temp.regrouping_effective_assignments;
  truncate table pg_temp.regrouping_effective_membership_targets;

  select exists (
    select 1
    from public.regrouping_seasons s
    where s.church_id = p_church_id
      and s.department_id = p_department_id
      and s.status = 'applied'
      and s.effective_week_date <= v_current_week
      and (s.end_week_date is null or s.end_week_date >= v_current_week)
  )
  into v_clamp_starts_to_effective_week;

  if v_clamp_starts_to_effective_week
     and v_effective_start > v_current_week then
    v_effective_start := v_current_week;
    v_effective_end := v_current_week::timestamp - interval '1 second';
  end if;

  select coalesce(jsonb_agg(group_row.value), '[]'::jsonb)
  into v_active_groups
  from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb)) as group_row(value)
  where coalesce(nullif(group_row.value->>'plan_status', ''), 'active') <> 'ended';

  insert into pg_temp.regrouping_effective_saved (member_directory_id)
  select s.member_directory_id
  from public.save_regrouping_memberships(
    p_church_id,
    p_department_id,
    v_active_groups,
    p_assignments
  ) s
  where s.member_directory_id is not null
  on conflict do nothing;

  insert into pg_temp.regrouping_effective_groups (
    client_group_id,
    group_id,
    group_name,
    plan_status,
    starts_week_date,
    ends_week_date
  )
  select
    nullif(g.value->>'id', ''),
    resolved.id,
    nullif(btrim(g.value->>'name'), ''),
    coalesce(nullif(g.value->>'plan_status', ''), 'active'),
    coalesce(
      case
        when nullif(g.value->>'starts_week_date', '') is not null
          then (g.value->>'starts_week_date')::date
        else null
      end,
      v_effective_start
    ),
    case
      when nullif(g.value->>'ends_week_date', '') is not null
        then (g.value->>'ends_week_date')::date
      else null
    end
  from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb)) as g(value)
  left join public.groups resolved
    on resolved.church_id = p_church_id
   and resolved.department_id = p_department_id
   and (
     (
       public.phase3_is_uuid(nullif(g.value->>'id', ''))
       and resolved.id = nullif(g.value->>'id', '')::uuid
     )
     or (
       resolved.name = nullif(btrim(g.value->>'name'), '')
     )
   )
  where nullif(btrim(g.value->>'name'), '') is not null;

  if v_clamp_starts_to_effective_week then
    update pg_temp.regrouping_effective_groups
    set starts_week_date = least(starts_week_date, v_effective_start)
    where starts_week_date is not null
      and starts_week_date > v_effective_start;
  end if;

  insert into pg_temp.regrouping_effective_assignments (
    assignment_index,
    client_member_id,
    member_directory_id,
    source_membership_id,
    source_member_directory_id,
    person_id,
    group_id,
    group_name,
    full_name,
    phone,
    starts_week_date,
    ends_week_date
  )
  select
    a.ordinality,
    nullif(a.value->>'id', ''),
    case
      when public.phase3_is_uuid(nullif(a.value->>'id', ''))
        then nullif(a.value->>'id', '')::uuid
      else null
    end,
    case
      when public.phase3_is_uuid(nullif(coalesce(
        a.value->>'source_membership_id',
        a.value->>'phase2_membership_id',
        a.value->>'membership_id'
      ), ''))
        then nullif(coalesce(
          a.value->>'source_membership_id',
          a.value->>'phase2_membership_id',
          a.value->>'membership_id'
        ), '')::uuid
      else null
    end,
    case
      when public.phase3_is_uuid(nullif(a.value->>'source_member_directory_id', ''))
        then nullif(a.value->>'source_member_directory_id', '')::uuid
      else null
    end,
    case
      when public.phase3_is_uuid(nullif(coalesce(a.value->>'person_id', a.value->>'phase2_person_id'), ''))
        then nullif(coalesce(a.value->>'person_id', a.value->>'phase2_person_id'), '')::uuid
      else null
    end,
    eg.group_id,
    eg.group_name,
    nullif(btrim(a.value->>'full_name'), ''),
    public.phase2_normalize_phone(a.value->>'phone'),
    greatest(
      coalesce(
        eg.starts_week_date,
        v_effective_start
      ),
      coalesce(
        case
          when nullif(a.value->>'starts_week_date', '') is not null
            then (a.value->>'starts_week_date')::date
          else null
        end,
        v_effective_start
      )
    ),
    case
      when eg.ends_week_date is not null then least(
        coalesce(
          case
            when nullif(a.value->>'ends_week_date', '') is not null
              then (a.value->>'ends_week_date')::date
            else null
          end,
          eg.ends_week_date
        ),
        eg.ends_week_date
      )
      when nullif(a.value->>'ends_week_date', '') is not null
        then (a.value->>'ends_week_date')::date
      else null
    end
  from jsonb_array_elements(coalesce(p_assignments, '[]'::jsonb)) with ordinality as a(value, ordinality)
  left join pg_temp.regrouping_effective_groups eg
    on eg.client_group_id = nullif(a.value->>'group_id', '')
    or eg.group_id::text = nullif(a.value->>'group_id', '');

  if v_clamp_starts_to_effective_week then
    update pg_temp.regrouping_effective_assignments
    set starts_week_date = least(starts_week_date, v_effective_start)
    where starts_week_date is not null
      and starts_week_date > v_effective_start;
  end if;

  update pg_temp.regrouping_effective_assignments
  set starts_week_date = ends_week_date
  where ends_week_date is not null
    and starts_week_date > ends_week_date;

  -- Resolve optional legacy pointers through canonical memberships. The
  -- directory projection is never consulted for identity, name, or phone.
  for v_map in
    select *
    from pg_temp.regrouping_effective_assignments
    order by assignment_index
  loop
    v_raw_id := v_map.member_directory_id;
    v_source_membership_id := v_map.source_membership_id;
    v_source_member_directory_id := v_map.source_member_directory_id;
    v_resolved_membership_id := null;
    v_resolved_person_id := null;
    v_resolved_legacy_id := null;

    -- Older callers put a UUID in id. Treat it as a canonical membership ID
    -- when one exists; otherwise it is only an explicit legacy projection
    -- pointer. It is never matched by display fields.
    if v_source_membership_id is null
       and v_source_member_directory_id is null
       and v_raw_id is not null
    then
      if exists (select 1 from public.memberships m where m.id = v_raw_id) then
        v_source_membership_id := v_raw_id;
      else
        v_source_member_directory_id := v_raw_id;
      end if;
    end if;

    if v_source_membership_id is not null then
      select m.id, m.person_id, m.legacy_member_directory_id
      into v_resolved_membership_id, v_resolved_person_id, v_resolved_legacy_id
      from public.memberships m
      where m.id = v_source_membership_id
        and m.church_id = p_church_id
        and m.department_id = p_department_id;

      if v_resolved_membership_id is null then
        raise exception 'Canonical source membership is outside the target church or department.';
      end if;

      if v_map.person_id is not null
         and v_map.person_id <> v_resolved_person_id
      then
        raise exception 'Canonical source membership and person do not match.';
      end if;
    elsif v_source_member_directory_id is not null then
      select count(distinct m.person_id),
             (array_agg(distinct m.person_id order by m.person_id))[1]
      into v_identity_count, v_resolved_person_id
      from public.memberships m
      where m.church_id = p_church_id
        and m.department_id = p_department_id
        and m.legacy_member_directory_id = v_source_member_directory_id;

      if v_identity_count = 0 then
        raise exception 'Canonical membership for source directory pointer was not found.';
      end if;
      if v_identity_count > 1 then
        raise exception 'Source directory pointer resolves to multiple canonical people.';
      end if;
      if v_map.person_id is not null
         and v_map.person_id <> v_resolved_person_id
      then
        raise exception 'Source directory pointer and person do not match.';
      end if;

      select m.id, m.person_id, m.legacy_member_directory_id
      into v_resolved_membership_id, v_resolved_person_id, v_resolved_legacy_id
      from public.memberships m
      where m.church_id = p_church_id
        and m.department_id = p_department_id
        and m.legacy_member_directory_id = v_source_member_directory_id
        and (
          (v_map.group_id is null and m.group_id is null)
          or (v_map.group_id is not null and m.group_id = v_map.group_id)
        )
      order by
        case when m.status = 'active' then 0 else 1 end,
        m.updated_at desc nulls last,
        m.starts_at desc nulls last,
        m.id
      limit 1;

      if v_resolved_membership_id is null then
        select m.id, m.person_id, m.legacy_member_directory_id
        into v_resolved_membership_id, v_resolved_person_id, v_resolved_legacy_id
        from public.memberships m
        where m.church_id = p_church_id
          and m.department_id = p_department_id
          and m.legacy_member_directory_id = v_source_member_directory_id
        order by
          case when m.status = 'active' then 0 else 1 end,
          m.updated_at desc nulls last,
          m.starts_at desc nulls last,
          m.id
        limit 1;
      end if;
    elsif v_map.person_id is not null then
      select m.id, m.person_id, m.legacy_member_directory_id
      into v_resolved_membership_id, v_resolved_person_id, v_resolved_legacy_id
      from public.memberships m
      where m.church_id = p_church_id
        and m.department_id = p_department_id
        and m.person_id = v_map.person_id
        and (
          (v_map.group_id is null and m.group_id is null)
          or (v_map.group_id is not null and m.group_id = v_map.group_id)
        )
      order by
        case when m.status = 'active' then 0 else 1 end,
        m.updated_at desc nulls last,
        m.starts_at desc nulls last,
        m.id
      limit 1;
      v_resolved_person_id := coalesce(v_resolved_person_id, v_map.person_id);
    end if;

    if v_resolved_person_id is null then
      v_resolved_person_id := v_map.person_id;
    end if;

    if v_source_membership_id is not null
       and v_resolved_membership_id is null
    then
      raise exception 'Canonical source membership could not be resolved.';
    end if;
    if v_source_member_directory_id is not null
       and v_resolved_membership_id is null
    then
      raise exception 'Canonical source directory pointer could not be resolved.';
    end if;

    if v_resolved_person_id is not null
       and not exists (
         select 1
         from public.people p
         where p.id = v_resolved_person_id
           and p.church_id = p_church_id
       )
    then
      raise exception 'Canonical person is missing from the target church.';
    end if;

    update pg_temp.regrouping_effective_assignments ea
    set source_membership_id = coalesce(v_resolved_membership_id, ea.source_membership_id),
        source_member_directory_id = coalesce(v_source_member_directory_id, ea.source_member_directory_id),
        person_id = v_resolved_person_id,
        member_directory_id = coalesce(v_resolved_legacy_id, v_source_member_directory_id)
    where ea.assignment_index = v_map.assignment_index;
  end loop;

  -- Keep membership periods inside their group activity window. A group has a
  -- single active window within a season; person/group rows should not display
  -- outside that window even if older legacy aliases contain wider dates.
  update pg_temp.regrouping_effective_assignments ea
  set starts_week_date = greatest(ea.starts_week_date, eg.starts_week_date),
      ends_week_date = case
        when eg.ends_week_date is null then ea.ends_week_date
        else least(coalesce(ea.ends_week_date, eg.ends_week_date), eg.ends_week_date)
      end
  from pg_temp.regrouping_effective_groups eg
  where eg.group_id = ea.group_id
    and eg.starts_week_date is not null;

  -- Newly created or previously period-less groups should inherit the period
  -- selected in the current-season editor. Existing older groups keep their
  -- earlier active_from so past history is not moved forward accidentally.
  update public.groups g
  set active_from = case
        when g.active_from is null then eg.starts_week_date
        when g.created_at >= v_called_at - interval '5 seconds' then eg.starts_week_date
        when public.phase3_week_start(g.active_from) > eg.starts_week_date then eg.starts_week_date
        else g.active_from
      end
  from pg_temp.regrouping_effective_groups eg
  where eg.group_id = g.id
    and g.church_id = p_church_id
    and g.department_id = p_department_id
    and eg.plan_status <> 'ended'
    and eg.starts_week_date is not null;

  update public.groups g
  set is_active = false,
      ended_at = eg.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
  from pg_temp.regrouping_effective_groups eg
  where eg.group_id = g.id
    and g.church_id = p_church_id
    and g.department_id = p_department_id
    and eg.plan_status = 'ended'
    and eg.ends_week_date is not null;

  -- The 4-arg compatibility RPC soft-ends removed groups at save time. Move
  -- only those just-ended rows to the selected effective boundary.
  update public.groups g
  set ended_at = v_effective_end
  where g.church_id = p_church_id
    and g.department_id = p_department_id
    and g.is_active = false
    and g.ended_at >= v_called_at - interval '5 seconds'
    and not exists (
      select 1
      from pg_temp.regrouping_effective_groups eg
      where eg.group_id = g.id
    );

  update public.member_directory md
  set left_at = v_effective_end
  where md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = false
    and md.left_at >= v_called_at - interval '5 seconds'
    and not exists (
      select 1
      from pg_temp.regrouping_effective_saved saved
      where saved.member_directory_id = md.id
    );

  update public.memberships m
  set ends_at = greatest(v_effective_end, coalesce(m.starts_at, v_effective_end)),
      updated_at = now()
  where m.department_id = p_department_id
    and m.status = 'ended'
    and m.ends_at >= v_called_at - interval '5 seconds';

  -- Multiple legacy alias rows can point to the same person/group. Only one
  -- membership row may be active for a person/group pair, so choose a single
  -- target row per submitted assignment before applying period/status updates.
  insert into pg_temp.regrouping_effective_membership_targets (membership_id)
  select ranked.membership_id
  from (
    select
      m.id as membership_id,
      row_number() over (
        partition by m.person_id, m.group_id
        order by
          case when m.status = 'active' then 0 else 1 end,
          case when ea.source_membership_id is not null and m.id = ea.source_membership_id then 0 else 1 end,
          case when ea.source_member_directory_id is not null and m.legacy_member_directory_id = ea.source_member_directory_id then 0 else 1 end,
          case when ea.member_directory_id is not null and m.legacy_member_directory_id = ea.member_directory_id then 0 else 1 end,
          m.updated_at desc nulls last,
          m.starts_at desc nulls last,
          m.id
      ) as rn
    from public.memberships m
    join pg_temp.regrouping_effective_assignments ea
      on ea.person_id is not null
     and ea.person_id = m.person_id
     and (
       (ea.group_id is null and m.group_id is null)
       or ea.group_id = m.group_id
     )
    where m.church_id = p_church_id
      and m.department_id = p_department_id
  ) ranked
  where ranked.rn = 1
  on conflict do nothing;

  update public.memberships m
  set starts_at = case
        when ea.starts_week_date is not null
          then ea.starts_week_date::timestamp with time zone
        else m.starts_at
      end,
      ends_at = case
        when ea.ends_week_date is not null
             and ea.ends_week_date < coalesce(ea.starts_week_date, v_effective_start)
          then m.ends_at
        when ea.ends_week_date is not null
          then (ea.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second')
        else m.ends_at
      end,
      status = case
        when ea.ends_week_date is not null
             and (ea.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second') < now()
          then 'ended'
        else 'active'
      end,
      updated_at = now()
  from (
    select distinct on (target.membership_id)
      target.membership_id,
      candidate.starts_week_date,
      candidate.ends_week_date
    from pg_temp.regrouping_effective_membership_targets target
    join public.memberships target_membership
      on target_membership.id = target.membership_id
    join pg_temp.regrouping_effective_assignments candidate
      on candidate.person_id = target_membership.person_id
     and (
       (candidate.group_id is null and target_membership.group_id is null)
       or candidate.group_id = target_membership.group_id
     )
    order by
      target.membership_id,
      case when candidate.source_membership_id = target_membership.id then 0 else 1 end,
      case when candidate.source_member_directory_id is not null
                 and target_membership.legacy_member_directory_id = candidate.source_member_directory_id
             then 0 else 1 end,
      candidate.assignment_index
  ) ea
  where ea.membership_id = m.id
    and m.department_id = p_department_id
    and m.church_id = p_church_id;

  -- If an assignment moved from one source membership/group into another group,
  -- close the source membership at the week before the new assignment starts.
  update public.memberships source_membership
  set status = 'ended',
      ends_at = least(
        coalesce(source_membership.ends_at, '9999-12-31'::timestamp with time zone),
        ea.starts_week_date::timestamp with time zone - interval '1 second'
      ),
      updated_at = now()
  from pg_temp.regrouping_effective_assignments ea
  where source_membership.id = ea.source_membership_id
    and ea.starts_week_date is not null
    and source_membership.church_id = p_church_id
    and source_membership.department_id = p_department_id
    and source_membership.person_id = ea.person_id
    and (
      (source_membership.group_id is null and ea.group_id is not null)
      or (source_membership.group_id is not null and ea.group_id is null)
      or source_membership.group_id is distinct from ea.group_id
    )
    and not exists (
      select 1
      from pg_temp.regrouping_effective_assignments kept
      where kept.person_id = source_membership.person_id
        and (
          (kept.group_id is null and source_membership.group_id is null)
          or kept.group_id = source_membership.group_id
        )
    )
    and source_membership.starts_at <= ea.starts_week_date::timestamp with time zone - interval '1 second';

  -- End memberships that belong to groups explicitly ended in the current
  -- season at the group's selected final active week. Every person/group row
  -- for that group is clamped into the group's season window so legacy alias
  -- rows cannot display outside the corrected group period.
  update public.memberships m
  set status = 'ended',
      starts_at = greatest(
        eg.starts_week_date::timestamp with time zone,
        least(
          coalesce(m.starts_at, eg.starts_week_date::timestamp with time zone),
          eg.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
        )
      ),
      ends_at = greatest(
        eg.starts_week_date::timestamp with time zone,
        least(
          coalesce(m.ends_at, eg.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'),
          eg.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
        )
      ),
      updated_at = now()
  from pg_temp.regrouping_effective_groups eg
  where eg.plan_status = 'ended'
    and eg.group_id = m.group_id
    and eg.ends_week_date is not null
    and eg.starts_week_date is not null
    and m.church_id = p_church_id
    and m.department_id = p_department_id;

  -- After the season editor saves the full current board, any still-active
  -- membership row that is not represented by the submitted person/group
  -- assignment set is stale. This preserves legitimate multi-group membership
  -- rows because each active group row is present in p_assignments, while
  -- allowing an explicit unassigned row to end all old group memberships.
  update public.memberships m
  set status = 'ended',
      ends_at = greatest(
        coalesce(m.starts_at, v_effective_end),
        least(
          coalesce(m.ends_at, '9999-12-31'::timestamp with time zone),
          v_effective_end
        )
      ),
      updated_at = now()
  where m.church_id = p_church_id
    and m.department_id = p_department_id
    and m.status = 'active'
    and not exists (
      select 1
      from pg_temp.regrouping_effective_assignments ea
      where ea.person_id is not null
        and ea.person_id = m.person_id
        and (
          (ea.group_id is null and m.group_id is null)
          or ea.group_id = m.group_id
        )
    );
  -- Intentionally keep member_directory rows active.\n  -- Group assignment end dates are membership history, not department deactivation.
  return query
  select saved.member_directory_id
  from pg_temp.regrouping_effective_saved saved;
end;
$function$;


ALTER FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb) OWNER TO postgres;
ALTER FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date)
  TO service_role;

COMMIT;
