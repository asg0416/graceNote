-- DEV candidate: graduation batches and same-church department handoff.
--
-- A graduation closes the selected person's current source-department
-- affiliation through the canonical lifecycle RPC. It never deletes or
-- rewrites people, memberships, attendance, or prayer rows. A later handoff
-- adds a new membership for the same person and records the destination
-- assignment on the transfer member row.
--
-- Apply this candidate only to an isolated development database after the
-- person/membership and lifecycle migrations are present. It deliberately
-- does not send notifications or touch an external account.

BEGIN;

set check_function_bodies = off;

create table if not exists public.department_transfers (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id) on delete cascade,
  source_department_id uuid not null references public.departments(id) on delete restrict,
  graduation_year integer not null check (graduation_year between 1900 and 2200),
  status text not null default 'pending' check (status in ('pending', 'partial', 'completed')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  handoff_by uuid references auth.users(id) on delete set null,
  handoff_at timestamptz not null default now(),
  completed_by uuid references auth.users(id) on delete set null,
  completed_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  constraint department_transfers_handoff_source_same_church
    foreign key (source_department_id, church_id)
    references public.departments(id, church_id)
    deferrable initially deferred
);

create table if not exists public.department_transfer_members (
  id uuid primary key default gen_random_uuid(),
  transfer_id uuid not null references public.department_transfers(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete restrict,
  source_lifecycle_event_id uuid references public.person_department_lifecycle_events(id) on delete set null,
  status text not null default 'pending' check (status in ('pending', 'accepted')),
  destination_department_id uuid references public.departments(id) on delete restrict,
  destination_group_id uuid references public.groups(id) on delete set null,
  destination_membership_id uuid references public.memberships(id) on delete set null,
  destination_member_directory_id uuid references public.member_directory(id) on delete set null,
  accepted_by uuid references auth.users(id) on delete set null,
  accepted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  metadata jsonb not null default '{}'::jsonb,
  constraint department_transfer_members_acceptance_state check (
    (status = 'pending' and accepted_by is null and accepted_at is null
      and destination_department_id is null and destination_membership_id is null)
    or
    -- accepted_by can become null when the actor's auth row is erased; the
    -- accepted timestamp and destination links remain the durable audit.
    (status = 'accepted' and accepted_at is not null
      and destination_department_id is not null)
  )
);

-- Keep rerunning the isolated candidate safe when the table was created by an
-- earlier draft of this file.
alter table public.department_transfer_members
  drop constraint if exists department_transfer_members_acceptance_state;
alter table public.department_transfer_members
  add constraint department_transfer_members_acceptance_state check (
    (status = 'pending' and accepted_by is null and accepted_at is null
      and destination_department_id is null and destination_membership_id is null)
    or
    (status = 'accepted' and accepted_at is not null
      and destination_department_id is not null)
  );

create unique index if not exists department_transfers_church_source_year_unique
  on public.department_transfers(church_id, source_department_id, graduation_year);

create unique index if not exists department_transfer_members_transfer_person_unique
  on public.department_transfer_members(transfer_id, person_id);

create index if not exists department_transfer_members_transfer_status_idx
  on public.department_transfer_members(transfer_id, status, person_id);

create index if not exists department_transfers_church_status_idx
  on public.department_transfers(church_id, status, graduation_year desc, created_at desc);

alter table public.department_transfers enable row level security;
alter table public.department_transfer_members enable row level security;

revoke all on table public.department_transfers from public, anon, authenticated;
revoke all on table public.department_transfer_members from public, anon, authenticated;
grant select on table public.department_transfers, public.department_transfer_members to authenticated;
grant all on table public.department_transfers, public.department_transfer_members to service_role;

drop policy if exists department_transfers_read_same_church
  on public.department_transfers;
create policy department_transfers_read_same_church
on public.department_transfers
for select
to authenticated
using (
  public.check_is_master()
  or public.is_admin_approved(department_transfers.church_id)
);

drop policy if exists department_transfer_members_read_same_church
  on public.department_transfer_members;
create policy department_transfer_members_read_same_church
on public.department_transfer_members
for select
to authenticated
using (
  exists (
    select 1
    from public.department_transfers t
    where t.id = department_transfer_members.transfer_id
      and (
        public.check_is_master()
        or public.is_admin_approved(t.church_id)
      )
  )
);

-- Graduation ends the source membership immediately. Keep the canonical
-- person row readable to the approved administrator while that person is in a
-- same-church transfer batch, so the handoff screen can show the minimum name
-- and contact fields without reopening the old department affiliation.
drop policy if exists people_department_transfer_read
  on public.people;
create policy people_department_transfer_read
on public.people
for select
to authenticated
using (
  public.check_is_master()
  or exists (
    select 1
    from public.department_transfer_members tm
    join public.department_transfers t on t.id = tm.transfer_id
    where tm.person_id = people.id
      and (
        public.check_is_master()
        or public.is_admin_approved(t.church_id)
      )
  )
);

-- Keep the authorization decision in the RPC as well as in RLS. The RPC is
-- security-definer because the public tables are intentionally read-only to
-- authenticated clients; the caller is still required to be an approved
-- administrator for the batch's church.
drop function if exists public.graduate_department_members(
  uuid,
  uuid,
  integer,
  uuid[],
  timestamptz
);

create or replace function public.graduate_department_members(
  p_church_id uuid,
  p_source_department_id uuid,
  p_graduation_year integer,
  p_person_ids uuid[] default null
)
returns table(
  transfer_id uuid,
  member_count integer,
  status text
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := now();
  v_transfer public.department_transfers%rowtype;
  v_source_department public.departments%rowtype;
  v_person public.people%rowtype;
  v_source_membership public.memberships%rowtype;
  v_existing_member public.department_transfer_members%rowtype;
  v_person_id uuid;
  v_archive_event_id uuid;
  v_member_count integer;
begin
  if p_church_id is null or p_source_department_id is null then
    raise exception using errcode = '23514', message = 'Church and source department are required.';
  end if;

  if p_graduation_year is null or p_graduation_year < 1900 or p_graduation_year > 2200 then
    raise exception using errcode = '23514', message = 'Graduation year must be between 1900 and 2200.';
  end if;

  if coalesce((select auth.jwt() ->> 'role'), '') <> 'service_role'
     and not (
       coalesce(public.check_is_master(), false)
       or coalesce(public.is_admin_approved(p_church_id), false)
     ) then
    raise exception using errcode = '42501', message = 'Approved church administrator required.';
  end if;

  -- Serialise the same church/source/year batch. The lock also makes retries
  -- deterministic when two administrators select the same graduating class.
  perform pg_advisory_xact_lock(
    hashtextextended(
      format('department-graduation:%s:%s:%s', p_church_id, p_source_department_id, p_graduation_year),
      0
    )
  );

  select *
  into v_source_department
  from public.departments d
  where d.id = p_source_department_id
    and d.church_id = p_church_id
    and d.is_active is not false
  for update;

  if not found then
    raise exception using errcode = '23514', message = 'Source department does not belong to this church.';
  end if;

  insert into public.department_transfers (
    church_id,
    source_department_id,
    graduation_year,
    status,
    created_by,
    handoff_by,
    handoff_at,
    metadata
  )
  values (
    p_church_id,
    p_source_department_id,
    p_graduation_year,
    'pending',
    auth.uid(),
    auth.uid(),
    v_now,
    jsonb_build_object('source', 'graduate_department_members')
  )
  on conflict (church_id, source_department_id, graduation_year) do nothing
  returning * into v_transfer;

  if not found then
    select *
    into v_transfer
    from public.department_transfers t
    where t.church_id = p_church_id
      and t.source_department_id = p_source_department_id
      and t.graduation_year = p_graduation_year
    for update;
  end if;

  if p_person_ids is not null and exists (
    select 1
    from unnest(p_person_ids) as requested(person_id)
    where requested.person_id is null
  ) then
    raise exception using errcode = '23514', message = 'Graduation person IDs cannot be null.';
  end if;

  if p_person_ids is not null and exists (
    select requested.person_id
    from unnest(p_person_ids) as requested(person_id)
    group by requested.person_id
    having count(*) > 1
  ) then
    raise exception using errcode = '23505', message = 'Duplicate graduation person IDs are not allowed.';
  end if;

  -- Lock source rows in person order before calling the existing lifecycle
  -- RPC. The RPC closes all active affiliations for one person and writes the
  -- canonical archive event used by the existing archive/restore screens.
  perform 1
  from public.memberships m
  where m.church_id = p_church_id
    and m.department_id = p_source_department_id
    and m.status = 'active'
  order by m.person_id, m.id
  for update;

  for v_person_id in
    select target.person_id
    from (
      select distinct requested.person_id
      from unnest(p_person_ids) as requested(person_id)
      where p_person_ids is not null
      union
      select distinct m.person_id
      from public.memberships m
      where p_person_ids is null
        and m.church_id = p_church_id
        and m.department_id = p_source_department_id
        and m.status = 'active'
        and m.starts_at <= v_now
        and (m.ends_at is null or m.ends_at > v_now)
    ) target
    order by target.person_id
  loop
    select *
    into v_existing_member
    from public.department_transfer_members tm
    where tm.transfer_id = v_transfer.id
      and tm.person_id = v_person_id
    for update;

    if found then
      -- Retrying a graduation is idempotent for members already recorded in
      -- this immutable class. Acceptance itself remains non-idempotent and is
      -- rejected by the acceptance RPC below.
      continue;
    end if;

    if v_transfer.status = 'completed' then
      raise exception using errcode = '55000', message = 'Graduation batch already completed.';
    end if;

    select *
    into v_person
    from public.people p
    where p.id = v_person_id
    for update;

    if not found then
      raise exception using errcode = '23503', message = 'Person not found.';
    end if;

    select *
    into v_source_membership
    from public.memberships m
    where m.person_id = v_person_id
      and m.church_id = p_church_id
      and m.department_id = p_source_department_id
      and m.status = 'active'
      and m.starts_at <= v_now
      and (m.ends_at is null or m.ends_at > v_now)
    order by m.starts_at desc, m.created_at desc, m.id
    limit 1
    for update;

    if not found then
      raise exception using errcode = '23514', message = 'Person is not an active member of the source department.';
    end if;

    perform public.set_person_department_active_status(
      v_person_id,
      p_church_id,
      p_source_department_id,
      false
    );

    select e.id
    into v_archive_event_id
    from public.person_department_lifecycle_events e
    where e.person_id = v_person_id
      and e.church_id = p_church_id
      and e.department_id = p_source_department_id
      and e.action = 'archive'
    order by e.occurred_at desc, e.id desc
    limit 1;

    if v_archive_event_id is null then
      raise exception using errcode = '23514', message = 'Canonical graduation archive event was not recorded.';
    end if;

    update public.person_department_lifecycle_events e
    set metadata = coalesce(e.metadata, '{}'::jsonb) || jsonb_build_object(
      'source', 'department_transfer',
      'department_transfer_id', v_transfer.id,
      'graduation_year', p_graduation_year,
      'graduated_at', v_now
    )
    where e.id = v_archive_event_id;

    insert into public.department_transfer_members (
      transfer_id,
      person_id,
      source_lifecycle_event_id,
      status,
      metadata
    )
    values (
      v_transfer.id,
      v_person_id,
      v_archive_event_id,
      'pending',
      jsonb_build_object(
        'source_membership_id', v_source_membership.id,
        'graduation_year', p_graduation_year
      )
    );
  end loop;

  select count(*)::integer
  into v_member_count
  from public.department_transfer_members tm
  where tm.transfer_id = v_transfer.id;

  update public.department_transfers t
  set updated_at = v_now
  where t.id = v_transfer.id;

  return query
  select t.id, v_member_count, t.status
  from public.department_transfers t
  where t.id = v_transfer.id;
end;
$$;

-- The destination start timestamp is an explicit handoff effective date. The
-- admin screen labels it as an history basis so future/previous membership
-- periods are intentional rather than an implicit graduation schedule.
create or replace function public.accept_department_transfer_members(
  p_transfer_id uuid,
  p_assignments jsonb,
  p_started_at timestamptz default null
)
returns table(
  person_id uuid,
  membership_id uuid,
  destination_department_id uuid,
  destination_group_id uuid
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := now();
  v_started_at timestamptz := coalesce(p_started_at, now());
  v_transfer public.department_transfers%rowtype;
  v_transfer_member public.department_transfer_members%rowtype;
  v_destination_department public.departments%rowtype;
  v_destination_group public.groups%rowtype;
  v_person public.people%rowtype;
  v_source_membership public.memberships%rowtype;
  v_source_directory public.member_directory%rowtype;
  v_directory_id uuid;
  v_membership_id uuid;
  v_full_name text;
  v_phone text;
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

    -- Resolve only the minimum display fields from an inactive directory row
    -- in the exact source church/person/department scope, and fall back to the
    -- canonical person. This read does not depend on retired group rows.
    v_source_membership := null;
    if (v_transfer_member.metadata ->> 'source_membership_id') is not null then
      select m.*
      into v_source_membership
      from public.memberships m
      join public.person_department_lifecycle_events e
        on e.id = v_transfer_member.source_lifecycle_event_id
       and e.person_id = v_transfer_member.person_id
       and e.church_id = m.church_id
       and e.department_id = m.department_id
       and e.action = 'archive'
      where m.id = (v_transfer_member.metadata ->> 'source_membership_id')::uuid
        and m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_transfer.source_department_id
        and m.archived_by_event_id = e.id
      limit 1;
    end if;

    select md.*
    into v_source_directory
    from public.member_directory md
    where md.church_id = v_transfer.church_id
      and md.department_id = v_transfer.source_department_id
      and md.person_id = v_person.id
      and md.is_active = false
    order by md.left_at desc nulls last, md.created_at desc
    limit 1;

    v_full_name := coalesce(nullif(btrim(v_source_directory.full_name), ''), v_person.display_name);
    v_phone := coalesce(v_source_directory.phone, v_person.normalized_phone);

    v_full_name := coalesce(nullif(btrim(v_full_name), ''), v_person.display_name, '성도');

    -- A new directory projection keeps the existing admin roster usable while
    -- preserving the source department row. Private source notes and account
    -- links are deliberately not copied to the new projection.
    insert into public.member_directory (
      church_id,
      department_id,
      full_name,
      phone,
      group_name,
      role_in_group,
      is_linked,
      notes,
      profile_id,
      is_active,
      joined_at,
      person_id
    )
    values (
      v_transfer.church_id,
      v_destination_department.id,
      v_full_name,
      v_phone,
      case when v_assignment.destination_group_id is null then null else v_destination_group.name end,
      'member',
      false,
      null,
      null,
      true,
      v_started_at,
      v_person.id
    )
    returning id into v_directory_id;

    -- Current deployments have the legacy-to-canonical trigger. Resolve that
    -- membership if it exists; the fallback keeps this candidate compatible
    -- with the later direct-canonical write switch.
    select m.id
    into v_membership_id
    from public.memberships m
    where m.person_id = v_person.id
      and m.church_id = v_transfer.church_id
      and m.department_id = v_destination_department.id
      and m.legacy_member_directory_id = v_directory_id
      and m.status = 'active'
    order by m.created_at desc, m.id
    limit 1
    for update;

    if v_membership_id is null then
      insert into public.memberships (
        person_id,
        church_id,
        department_id,
        group_id,
        role,
        status,
        starts_at,
        ends_at,
        legacy_member_directory_id
      )
      values (
        v_person.id,
        v_transfer.church_id,
        v_destination_department.id,
        v_assignment.destination_group_id,
        'member',
        'active',
        v_started_at,
        null,
        v_directory_id
      )
      returning id into v_membership_id;
    else
      update public.memberships m
      set department_id = v_destination_department.id,
          group_id = v_assignment.destination_group_id,
          role = 'member',
          status = 'active',
          starts_at = v_started_at,
          ends_at = null,
          updated_at = v_now
      where m.id = v_membership_id;
    end if;

    update public.department_transfer_members tm
    set status = 'accepted',
        destination_department_id = v_destination_department.id,
        destination_group_id = v_assignment.destination_group_id,
        destination_membership_id = v_membership_id,
        destination_member_directory_id = v_directory_id,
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
$$;

revoke all on function public.graduate_department_members(uuid, uuid, integer, uuid[])
  from public, anon;
grant execute on function public.graduate_department_members(uuid, uuid, integer, uuid[])
  to authenticated, service_role;

revoke all on function public.accept_department_transfer_members(uuid, jsonb, timestamptz)
  from public, anon;
grant execute on function public.accept_department_transfer_members(uuid, jsonb, timestamptz)
  to authenticated, service_role;

comment on table public.department_transfers is
  '같은 교회·출발 부서·졸업 연도별 졸업 대기 배치. 인계 주체·시점과 전체 상태를 보존한다.';
comment on table public.department_transfer_members is
  '졸업 배치의 사람별 대기·인수 상태. 인수 시 같은 person의 새 부서 memberships와 목적 조를 연결한다.';

commit;
