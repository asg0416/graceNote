-- 졸업자 인수: 정본 소속에 직접 저장하며 중복 명부를 생성하지 않는다.
CREATE OR REPLACE FUNCTION public.accept_department_transfer_members(p_transfer_id uuid, p_assignments jsonb, p_started_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS TABLE(person_id uuid, membership_id uuid, destination_department_id uuid, destination_group_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamptz := now();
  v_started_at timestamptz := coalesce(p_started_at, now());
  v_transfer public.department_transfers%rowtype;
  v_transfer_member public.department_transfer_members%rowtype;
  v_destination_department public.departments%rowtype;
  v_destination_group public.groups%rowtype;
  v_person public.people%rowtype;
  v_membership_id uuid;
  v_assignment record;
  v_assignment_count integer;
  v_pending_count integer;
  v_accepted_count integer;
begin
  if p_transfer_id is null then
    raise exception using errcode = '23514', message = 'Transfer ID is required.';
  end if;

  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array' then
    raise exception using errcode = '23514', message = 'Transfer assignments must be a JSON array.';
  end if;

  select count(*)::integer
  into v_assignment_count
  from jsonb_array_elements(p_assignments);

  if v_assignment_count = 0 or v_assignment_count > 1000 then
    raise exception using errcode = '23514', message = 'One to one thousand transfer assignments are required.';
  end if;

  if exists (
    select 1
    from jsonb_array_elements(p_assignments) as element(value)
    where jsonb_typeof(element.value) <> 'object'
  ) then
    raise exception using errcode = '23514', message = 'Each transfer assignment must be an object.';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    where assignment.person_id is null
      or assignment.destination_department_id is null
  ) then
    raise exception using errcode = '23514', message = 'Person and destination department are required.';
  end if;

  if exists (
    select assignment.person_id
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    group by assignment.person_id
    having count(*) > 1
  ) then
    raise exception using errcode = '23505', message = 'Duplicate transfer assignment.';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(format('department-transfer:%s', p_transfer_id), 0)
  );

  select *
  into v_transfer
  from public.department_transfers t
  where t.id = p_transfer_id
  for update;

  if not found then
    raise exception using errcode = 'P0002', message = 'Transfer not found.';
  end if;

  if coalesce((select auth.jwt() ->> 'role'), '') <> 'service_role'
     and not (
       coalesce(public.check_is_master(), false)
       or coalesce(public.is_admin_approved(v_transfer.church_id), false)
       or (jsonb_array_length(p_assignments) > 0 AND NOT EXISTS (
         SELECT 1 FROM jsonb_to_recordset(p_assignments) AS requested(destination_department_id uuid)
         WHERE NOT coalesce(public.can_manage_department(v_transfer.church_id, requested.destination_department_id), false)
       ))
     ) then
    raise exception using errcode = '42501', message = 'Approved church administrator required.';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    where not exists (
      select 1
      from public.department_transfer_members tm
      where tm.transfer_id = v_transfer.id
        and tm.person_id = assignment.person_id
    )
  ) then
    raise exception using errcode = '23514', message = 'Person is not in this graduation batch.';
  end if;

  -- Lock transfer-member rows in the same order for every caller. This makes
  -- concurrent partial acceptance calls wait instead of interleaving state.
  perform 1
  from public.department_transfer_members tm
  join jsonb_to_recordset(p_assignments) as assignment(
    person_id uuid,
    destination_department_id uuid,
    destination_group_id uuid
  ) on assignment.person_id = tm.person_id
  where tm.transfer_id = v_transfer.id
  order by tm.person_id
  for update;

  if exists (
    select 1
    from public.department_transfer_members tm
    join jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    ) on assignment.person_id = tm.person_id
    where tm.transfer_id = v_transfer.id
      and tm.status <> 'pending'
  ) then
    raise exception using errcode = '23505', message = 'Transfer member already accepted.';
  end if;

  -- Person locks and destination validation happen before each write. Any
  -- invalid assignment aborts the entire RPC, so a partial handoff cannot be
  -- committed accidentally.
  for v_assignment in
    select assignment.person_id,
           assignment.destination_department_id,
           assignment.destination_group_id
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    order by assignment.person_id
  loop
    select *
    into v_transfer_member
    from public.department_transfer_members tm
    where tm.transfer_id = v_transfer.id
      and tm.person_id = v_assignment.person_id
    for update;

    if v_transfer_member.status <> 'pending' then
      raise exception using errcode = '23505', message = 'Transfer member already accepted.';
    end if;

    select *
    into v_person
    from public.people p
    where p.id = v_assignment.person_id
    for update;

    if not found then
      raise exception using errcode = '23503', message = 'Person not found.';
    end if;

    if v_assignment.destination_department_id = v_transfer.source_department_id then
      raise exception using errcode = '23514', message = 'Destination department must differ from source department.';
    end if;

    select *
    into v_destination_department
    from public.departments d
    where d.id = v_assignment.destination_department_id
      and d.church_id = v_transfer.church_id
      and d.is_active is not false
    for share;

    if not found then
      raise exception using errcode = '23514', message = 'Destination department is not active in this church.';
    end if;

    if v_assignment.destination_group_id is not null then
      select *
      into v_destination_group
      from public.groups g
      where g.id = v_assignment.destination_group_id
        and g.church_id = v_transfer.church_id
        and g.department_id = v_destination_department.id
        and g.is_active is not false
        and (g.ended_at is null or g.ended_at >= v_started_at)
      for share;

      if not found then
        raise exception using errcode = '23514', message = 'Destination group is not active in the destination department.';
      end if;
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id <> v_transfer.church_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23514', message = 'A different church period overlaps the destination period.';
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_transfer.source_department_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23514', message = 'Source department affiliation is still active.';
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_destination_department.id
        and m.group_id is not distinct from v_assignment.destination_group_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23505', message = 'Person already has an active membership in this destination group.';
    end if;

    -- Destination details belong to the destination department. Preserve an
    -- existing canonical row; a new department starts with an empty detail row.
    insert into public.person_department_details (
      person_id,
      department_id
    )
    values (
      v_person.id,
      v_destination_department.id
    )
    on conflict on constraint person_department_details_pkey do nothing;

    -- Expired rows retain their dates; close their status before re-entry.
    update public.memberships m
    set status = 'ended', updated_at = v_now
    where m.person_id = v_person.id
      and m.church_id = v_transfer.church_id
      and m.department_id = v_destination_department.id
      and m.group_id is not distinct from v_assignment.destination_group_id
      and m.status = 'active' and m.ends_at <= v_now;

    insert into public.memberships (
      person_id, church_id, department_id, group_id, role, status, starts_at
    ) values (
      v_person.id, v_transfer.church_id, v_destination_department.id,
      v_assignment.destination_group_id, 'member', 'active', v_started_at
    ) returning id into v_membership_id;

    perform public.sync_membership_to_current_season(v_membership_id);

    update public.department_transfer_members tm
    set status = 'accepted',
        destination_department_id = v_destination_department.id,
        destination_group_id = v_assignment.destination_group_id,
        destination_membership_id = v_membership_id,
        destination_member_directory_id = null,
        accepted_by = auth.uid(),
        accepted_at = v_now,
        updated_at = v_now,
        metadata = coalesce(tm.metadata, '{}'::jsonb) || jsonb_build_object(
          'source', 'accept_department_transfer_members'
        )
    where tm.id = v_transfer_member.id;

    person_id := v_person.id;
    membership_id := v_membership_id;
    destination_department_id := v_destination_department.id;
    destination_group_id := v_assignment.destination_group_id;
    return next;
  end loop;

  select
    count(*) filter (where tm.status = 'pending')::integer,
    count(*) filter (where tm.status = 'accepted')::integer
  into v_pending_count, v_accepted_count
  from public.department_transfer_members tm
  where tm.transfer_id = v_transfer.id;

  update public.department_transfers t
  set status = case
        when v_pending_count = 0 then 'completed'
        when v_accepted_count = 0 then 'pending'
        else 'partial'
      end,
      handoff_by = auth.uid(),
      handoff_at = v_now,
      completed_by = case when v_pending_count = 0 then auth.uid() else null end,
      completed_at = case when v_pending_count = 0 then v_now else null end,
      updated_at = v_now
  where t.id = v_transfer.id;
end;
$function$;

