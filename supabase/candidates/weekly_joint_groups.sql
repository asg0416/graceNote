-- Weekly joint-group recording candidate.
--
-- Scope contract:
-- * acting_group_id is the A group whose leader is covering the week.
-- * source_group_id is the B group whose roster and record ownership remain
--   attached to the historical rows.
-- * A joint row is valid for exactly one church, department, and week.
-- * This candidate intentionally does not alter the master schema or deploy
--   itself. Apply only after the RLS tests below pass on an isolated clone.

begin;

create table if not exists public.weekly_joint_groups (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id) on delete cascade,
  department_id uuid not null references public.departments(id) on delete cascade,
  week_id uuid not null references public.weeks(id) on delete cascade,
  acting_group_id uuid not null references public.groups(id) on delete cascade,
  source_group_id uuid not null references public.groups(id) on delete cascade,
  -- Keep the actor when the auth row still exists. Account erasure may clear
  -- this optional audit pointer without deleting the agreement or its records.
  created_by uuid default auth.uid()
    references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint weekly_joint_groups_different_groups
    check (acting_group_id <> source_group_id),
  constraint weekly_joint_groups_source_once
    unique (week_id, source_group_id),
  constraint weekly_joint_groups_pair_once
    unique (week_id, acting_group_id, source_group_id)
);

-- The scalar foreign keys above keep the candidate install compatible with
-- older clones. Current canonical schema also carries these composite unique
-- keys, so enforce the church relationship at the row level when available.
do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'weekly_joint_groups_acting_group_church_fkey'
      and conrelid = 'public.weekly_joint_groups'::regclass
  ) then
    alter table public.weekly_joint_groups
      add constraint weekly_joint_groups_acting_group_church_fkey
      foreign key (acting_group_id, church_id)
      references public.groups(id, church_id)
      on delete cascade;
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conname = 'weekly_joint_groups_source_group_church_fkey'
      and conrelid = 'public.weekly_joint_groups'::regclass
  ) then
    alter table public.weekly_joint_groups
      add constraint weekly_joint_groups_source_group_church_fkey
      foreign key (source_group_id, church_id)
      references public.groups(id, church_id)
      on delete cascade;
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conname = 'weekly_joint_groups_department_church_fkey'
      and conrelid = 'public.weekly_joint_groups'::regclass
  ) then
    alter table public.weekly_joint_groups
      add constraint weekly_joint_groups_department_church_fkey
      foreign key (department_id, church_id)
      references public.departments(id, church_id)
      on delete cascade;
  end if;
end;
$$;

create index if not exists idx_weekly_joint_groups_actor_week
  on public.weekly_joint_groups(acting_group_id, week_id);

create index if not exists idx_weekly_joint_groups_source_week
  on public.weekly_joint_groups(source_group_id, week_id);

create index if not exists idx_weekly_joint_groups_church_department_week
  on public.weekly_joint_groups(church_id, department_id, week_id);

alter table public.attendance
  add column if not exists weekly_joint_group_id uuid null;

alter table public.prayer_entries
  add column if not exists weekly_joint_group_id uuid null;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'attendance_weekly_joint_group_id_fkey'
      and conrelid = 'public.attendance'::regclass
  ) then
    alter table public.attendance
      add constraint attendance_weekly_joint_group_id_fkey
      foreign key (weekly_joint_group_id)
      references public.weekly_joint_groups(id)
      on delete restrict;
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conname = 'prayer_entries_weekly_joint_group_id_fkey'
      and conrelid = 'public.prayer_entries'::regclass
  ) then
    alter table public.prayer_entries
      add constraint prayer_entries_weekly_joint_group_id_fkey
      foreign key (weekly_joint_group_id)
      references public.weekly_joint_groups(id)
      on delete restrict;
  end if;
end;
$$;

create index if not exists idx_attendance_weekly_joint_group
  on public.attendance(weekly_joint_group_id)
  where weekly_joint_group_id is not null;

create index if not exists idx_prayer_entries_weekly_joint_group
  on public.prayer_entries(weekly_joint_group_id)
  where weekly_joint_group_id is not null;

-- Keep the server-side policies active even when this candidate is applied to
-- a clone whose baseline schema was assembled from an older dump.
alter table public.attendance enable row level security;
alter table public.prayer_entries enable row level security;

-- The group pair, week, church, and department are validated together rather
-- than relying on independent foreign keys, which cannot enforce this scope.
create or replace function public.weekly_joint_group_scope_is_valid(
  p_church_id uuid,
  p_department_id uuid,
  p_week_id uuid,
  p_acting_group_id uuid,
  p_source_group_id uuid
)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    p_church_id is not null
    and p_department_id is not null
    and p_week_id is not null
    and p_acting_group_id is not null
    and p_source_group_id is not null
    and p_acting_group_id <> p_source_group_id
    and exists (
      select 1
      from public.weeks w
      join public.departments d
        on d.id = p_department_id
       and d.church_id = p_church_id
      join public.groups acting_group
        on acting_group.id = p_acting_group_id
       and acting_group.church_id = p_church_id
       and acting_group.department_id = p_department_id
      join public.groups source_group
        on source_group.id = p_source_group_id
       and source_group.church_id = p_church_id
       and source_group.department_id = p_department_id
      where w.id = p_week_id
        and w.church_id = p_church_id
        and (acting_group.active_from is null
          or acting_group.active_from < w.week_date + 7)
        and (acting_group.ended_at is null
          or (acting_group.ended_at at time zone 'Asia/Seoul')::date >= w.week_date)
        and (source_group.active_from is null
          or source_group.active_from < w.week_date + 7)
        and (source_group.ended_at is null
          or (source_group.ended_at at time zone 'Asia/Seoul')::date >= w.week_date)
    ),
    false
  );
$$;

revoke all on function public.weekly_joint_group_scope_is_valid(
  uuid, uuid, uuid, uuid, uuid
) from public, anon;
grant execute on function public.weekly_joint_group_scope_is_valid(
  uuid, uuid, uuid, uuid, uuid
) to authenticated, service_role;

-- A can act only through an explicitly-created joint row for this B/week.
-- The existing membership-aware helper remains the source of leader truth.
create or replace function public.can_act_for_weekly_joint_source(
  p_source_group_id uuid,
  p_week_id uuid,
  p_church_id uuid
)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    exists (
      select 1
      from public.weekly_joint_groups j
      where j.source_group_id = p_source_group_id
        and j.week_id = p_week_id
        and j.church_id = p_church_id
        and public.weekly_joint_group_scope_is_valid(
          j.church_id,
          j.department_id,
          j.week_id,
          j.acting_group_id,
          j.source_group_id
        )
        and public.can_manage_group_week_record_submission(
          j.acting_group_id,
          j.week_id,
          j.church_id
        )
    ),
    false
  );
$$;

revoke all on function public.can_act_for_weekly_joint_source(uuid, uuid, uuid)
  from public, anon;
grant execute on function public.can_act_for_weekly_joint_source(uuid, uuid, uuid)
  to authenticated, service_role;

-- This predicate is used by attendance/prayer WITH CHECK policies. It is
-- deliberately stricter than can_act_for_weekly_joint_source: a new or
-- updated row must carry the B context and the exact joint row id.
create or replace function public.can_write_weekly_joint_record(
  p_joint_group_id uuid,
  p_group_id uuid,
  p_week_id uuid,
  p_church_id uuid,
  p_department_id uuid,
  p_recorded_group_id uuid,
  p_recorded_department_id uuid
)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    exists (
      select 1
      from public.weekly_joint_groups j
      where j.id = p_joint_group_id
        and j.church_id = p_church_id
        and j.department_id = p_department_id
        and j.week_id = p_week_id
        and j.source_group_id = p_group_id
        and p_recorded_group_id = j.source_group_id
        and p_recorded_department_id = j.department_id
        and public.weekly_joint_group_scope_is_valid(
          j.church_id,
          j.department_id,
          j.week_id,
          j.acting_group_id,
          j.source_group_id
        )
        and (
          public.can_manage_group_week_record_submission(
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
    ),
    false
  );
$$;

revoke all on function public.can_write_weekly_joint_record(
  uuid, uuid, uuid, uuid, uuid, uuid, uuid
) from public, anon;
grant execute on function public.can_write_weekly_joint_record(
  uuid, uuid, uuid, uuid, uuid, uuid, uuid
) to authenticated, service_role;

-- Record rows carrying a joint id cannot be moved to A (or any other group),
-- and their person/membership/directory identity must be the B membership.
create or replace function public.validate_weekly_joint_record_context()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_joint public.weekly_joint_groups%rowtype;
  v_membership public.memberships%rowtype;
  v_week_date date;
  v_directory_person_id uuid;
begin
  -- Once a row has been recorded through a joint agreement, neither A nor B
  -- may detach it from that agreement. This keeps A's post-submission read /
  -- edit path alive while still allowing B to edit the row contents.
  if tg_op = 'UPDATE'
      and old.weekly_joint_group_id is not null
      and new.weekly_joint_group_id is distinct from old.weekly_joint_group_id then
    raise exception using
      errcode = '23514',
      message = 'joint record context cannot be detached or replaced';
  end if;

  if new.weekly_joint_group_id is null then
    return new;
  end if;

  select *
    into v_joint
  from public.weekly_joint_groups j
  where j.id = new.weekly_joint_group_id;

  if v_joint.id is null then
    raise exception using
      errcode = '23514',
      message = 'weekly joint group context was not found';
  end if;

  select w.week_date
    into v_week_date
  from public.weeks w
  where w.id = v_joint.week_id
    and w.church_id = v_joint.church_id;

  if v_week_date is null then
    raise exception using
      errcode = '23514',
      message = 'weekly joint group week is outside its church';
  end if;

  if new.week_id is distinct from v_joint.week_id
      or new.group_id is distinct from v_joint.source_group_id
      or new.recorded_group_id is distinct from v_joint.source_group_id
      or new.recorded_department_id is distinct from v_joint.department_id then
    raise exception using
      errcode = '23514',
      message = 'joint records must retain the source group and department';
  end if;

  select *
    into v_membership
  from public.memberships m
  where m.id = new.membership_id
    and m.person_id = new.person_id
    and m.church_id = v_joint.church_id
    and m.department_id = v_joint.department_id
    and m.group_id = v_joint.source_group_id
    and m.status in ('active', 'ended')
    and (m.starts_at is null
      or m.starts_at < ((v_week_date + 7)::timestamp at time zone 'Asia/Seoul'))
    and (m.ends_at is null
      or m.ends_at >= (v_week_date::timestamp at time zone 'Asia/Seoul'))
  limit 1;

  if v_membership.id is null then
    raise exception using
      errcode = '23514',
      message = 'joint record membership must be the source group membership';
  end if;

  if v_membership.legacy_member_directory_id is not null then
    if new.directory_member_id is distinct from v_membership.legacy_member_directory_id then
      raise exception using
        errcode = '23514',
        message = 'joint record directory member must belong to the source membership';
    end if;
  else
    select md.person_id
      into v_directory_person_id
    from public.member_directory md
    where md.id = new.directory_member_id
      and md.person_id = v_membership.person_id
      and md.church_id = v_joint.church_id
      and md.department_id = v_joint.department_id
    limit 1;

    if v_directory_person_id is null then
      raise exception using
        errcode = '23514',
        message = 'joint record directory member must belong to the source person';
    end if;
  end if;

  return new;
end;
$$;

revoke all on function public.validate_weekly_joint_record_context() from public, anon;
grant execute on function public.validate_weekly_joint_record_context()
  to authenticated, service_role;

drop trigger if exists weekly_joint_record_context_attendance
  on public.attendance;
create trigger weekly_joint_record_context_attendance
before insert or update of
  week_id,
  group_id,
  directory_member_id,
  person_id,
  membership_id,
  recorded_group_id,
  recorded_department_id,
  weekly_joint_group_id
on public.attendance
for each row
execute function public.validate_weekly_joint_record_context();

drop trigger if exists weekly_joint_record_context_prayer
  on public.prayer_entries;
create trigger weekly_joint_record_context_prayer
before insert or update of
  week_id,
  group_id,
  directory_member_id,
  person_id,
  membership_id,
  recorded_group_id,
  recorded_department_id,
  weekly_joint_group_id
on public.prayer_entries
for each row
execute function public.validate_weekly_joint_record_context();

alter table public.weekly_joint_groups enable row level security;

drop policy if exists weekly_joint_groups_select on public.weekly_joint_groups;
create policy weekly_joint_groups_select
on public.weekly_joint_groups
for select
to authenticated
using (
  public.weekly_joint_group_scope_is_valid(
    church_id,
    department_id,
    week_id,
    acting_group_id,
    source_group_id
  )
  and (
    public.check_is_master()
    or public.is_admin_approved(church_id)
    or public.can_manage_group_week_record_submission(
      acting_group_id,
      week_id,
      church_id
    )
    or public.can_manage_group_week_record_submission(
      source_group_id,
      week_id,
      church_id
    )
  )
);

drop policy if exists weekly_joint_groups_insert on public.weekly_joint_groups;
create policy weekly_joint_groups_insert
on public.weekly_joint_groups
for insert
to authenticated
with check (
  created_by = (select auth.uid())
  and public.weekly_joint_group_scope_is_valid(
    church_id,
    department_id,
    week_id,
    acting_group_id,
    source_group_id
  )
  and (
    public.check_is_master()
    or public.is_admin_approved(church_id)
    or public.can_manage_group_week_record_submission(
      acting_group_id,
      week_id,
      church_id
    )
  )
);

-- Agreements are immutable to leaders. A and B retain record access because
-- the row remains present; administrators can use the service-side workflow
-- if a future product decision adds revocation.
revoke all on public.weekly_joint_groups from public, anon;
grant select, insert on public.weekly_joint_groups to authenticated;
grant all on public.weekly_joint_groups to service_role;

-- The RPC is invoker-security so attendance/prayer RLS remains in force.
create or replace function public.create_weekly_joint_group(
  p_church_id uuid,
  p_department_id uuid,
  p_week_id uuid,
  p_acting_group_id uuid,
  p_source_group_id uuid
)
returns table (
  id uuid,
  church_id uuid,
  department_id uuid,
  week_id uuid,
  acting_group_id uuid,
  source_group_id uuid,
  created_by uuid,
  created_at timestamptz
)
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_existing public.weekly_joint_groups%rowtype;
  v_created public.weekly_joint_groups%rowtype;
begin
  if not public.weekly_joint_group_scope_is_valid(
    p_church_id,
    p_department_id,
    p_week_id,
    p_acting_group_id,
    p_source_group_id
  ) then
    raise exception using
      errcode = '23514',
      message = 'weekly joint groups must share one church, department, and week';
  end if;

  if not (
    public.check_is_master()
    or public.is_admin_approved(p_church_id)
    or public.can_manage_group_week_record_submission(
      p_acting_group_id,
      p_week_id,
      p_church_id
    )
  ) then
    raise exception using
      errcode = '42501',
      message = 'the acting group leader is required to start a joint week';
  end if;

  select *
    into v_existing
  from public.weekly_joint_groups j
  where j.week_id = p_week_id
    and j.source_group_id = p_source_group_id
  limit 1;

  if v_existing.id is not null then
    if v_existing.acting_group_id <> p_acting_group_id
        or v_existing.church_id <> p_church_id
        or v_existing.department_id <> p_department_id then
      raise exception using
        errcode = '23505',
        message = 'the source group already has a joint actor for this week';
    end if;

    return query
    select v_existing.id,
      v_existing.church_id,
      v_existing.department_id,
      v_existing.week_id,
      v_existing.acting_group_id,
      v_existing.source_group_id,
      v_existing.created_by,
      v_existing.created_at;
    return;
  end if;

  insert into public.weekly_joint_groups (
    church_id,
    department_id,
    week_id,
    acting_group_id,
    source_group_id,
    created_by
  )
  values (
    p_church_id,
    p_department_id,
    p_week_id,
    p_acting_group_id,
    p_source_group_id,
    (select auth.uid())
  )
  returning * into v_created;

  return query
  select v_created.id,
    v_created.church_id,
    v_created.department_id,
    v_created.week_id,
    v_created.acting_group_id,
    v_created.source_group_id,
    v_created.created_by,
    v_created.created_at;
end;
$$;

revoke all on function public.create_weekly_joint_group(uuid, uuid, uuid, uuid, uuid)
  from public, anon;
grant execute on function public.create_weekly_joint_group(uuid, uuid, uuid, uuid, uuid)
  to authenticated, service_role;

-- Return only B's effective membership roster for the selected week.
create or replace function public.get_weekly_joint_group_roster(
  p_joint_group_id uuid
)
returns table (
  joint_group_id uuid,
  week_id uuid,
  group_id uuid,
  person_id uuid,
  membership_id uuid,
  directory_member_id uuid,
  group_member_id uuid,
  profile_id uuid,
  display_name text,
  role text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select distinct on (m.person_id)
    j.id,
    j.week_id,
    j.source_group_id,
    m.person_id,
    m.id,
    coalesce(m.legacy_member_directory_id, md.id),
    m.legacy_group_member_id,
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
      or public.is_admin_approved(j.church_id)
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
$$;

revoke all on function public.get_weekly_joint_group_roster(uuid) from public, anon;
grant execute on function public.get_weekly_joint_group_roster(uuid)
  to authenticated, service_role;

-- Atomically write B-owned attendance/prayer rows and the B submission marker.
-- JSON is accepted only as transport; all identity and scope values come from
-- the server-side B memberships and the joint row.
create or replace function public.save_weekly_joint_group_records(
  p_joint_group_id uuid,
  p_attendance jsonb,
  p_prayers jsonb default '[]'::jsonb
)
returns table (
  joint_group_id uuid,
  attendance_count integer,
  prayer_count integer
)
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_joint public.weekly_joint_groups%rowtype;
  v_week_date date;
  v_input_count integer;
  v_valid_count integer;
  v_attendance_count integer := 0;
  v_prayer_count integer := 0;
begin
  if p_attendance is null
      or p_prayers is null
      or jsonb_typeof(p_attendance) <> 'array'
      or jsonb_typeof(p_prayers) <> 'array' then
    raise exception using
      errcode = '22P02',
      message = 'joint attendance and prayer payloads must be JSON arrays';
  end if;

  if jsonb_array_length(p_attendance) = 0 then
    raise exception using
      errcode = '23514',
      message = 'the source roster must contain attendance records';
  end if;

  if jsonb_array_length(p_attendance) > 500
      or jsonb_array_length(p_prayers) > 500 then
    raise exception using
      errcode = '22023',
      message = 'weekly joint roster is too large';
  end if;

  select *
    into v_joint
  from public.weekly_joint_groups j
  where j.id = p_joint_group_id;

  if v_joint.id is null
      or not public.weekly_joint_group_scope_is_valid(
        v_joint.church_id,
        v_joint.department_id,
        v_joint.week_id,
        v_joint.acting_group_id,
        v_joint.source_group_id
      ) then
    raise exception using
      errcode = '42501',
      message = 'weekly joint group context is invalid';
  end if;

  if not (
    public.check_is_master()
    or public.is_admin_approved(v_joint.church_id)
    or public.can_manage_group_week_record_submission(
      v_joint.acting_group_id,
      v_joint.week_id,
      v_joint.church_id
    )
    or public.can_manage_group_week_record_submission(
      v_joint.source_group_id,
      v_joint.week_id,
      v_joint.church_id
    )
  ) then
    raise exception using
      errcode = '42501',
      message = 'a source or acting group leader is required';
  end if;

  select w.week_date
    into v_week_date
  from public.weeks w
  where w.id = v_joint.week_id
    and w.church_id = v_joint.church_id;

  if v_week_date is null then
    raise exception using
      errcode = '23514',
      message = 'weekly joint group week was not found';
  end if;

  select count(*)::integer
    into v_input_count
  from jsonb_to_recordset(p_attendance) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    status text
  );

  if exists (
    select 1
    from jsonb_to_recordset(p_attendance) as incoming(
      directory_member_id uuid,
      person_id uuid,
      membership_id uuid,
      status text
    )
    group by incoming.membership_id
    having incoming.membership_id is null or count(*) <> 1
  ) then
    raise exception using
      errcode = '23514',
      message = 'attendance payload contains duplicate or missing memberships';
  end if;

  select count(*)::integer
    into v_valid_count
  from jsonb_to_recordset(p_attendance) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    status text
  )
  join public.memberships m
    on m.id = incoming.membership_id
   and m.person_id = incoming.person_id
   and m.group_id = v_joint.source_group_id
   and m.church_id = v_joint.church_id
   and m.department_id = v_joint.department_id
   and m.status in ('active', 'ended')
   and (m.starts_at is null
     or m.starts_at < ((v_week_date + 7)::timestamp at time zone 'Asia/Seoul'))
   and (m.ends_at is null
     or m.ends_at >= (v_week_date::timestamp at time zone 'Asia/Seoul'))
   and (
     m.legacy_member_directory_id = incoming.directory_member_id
     or (
       m.legacy_member_directory_id is null
       and exists (
         select 1
         from public.member_directory md
         where md.id = incoming.directory_member_id
           and md.person_id = m.person_id
           and md.church_id = v_joint.church_id
           and md.department_id = v_joint.department_id
       )
     )
   )
  where incoming.status in ('present', 'absent', 'late', 'excused');

  if v_valid_count <> v_input_count then
    raise exception using
      errcode = '23514',
      message = 'attendance payload contains a non-source membership';
  end if;

  insert into public.attendance (
    week_id,
    group_id,
    group_member_id,
    directory_member_id,
    person_id,
    membership_id,
    recorded_group_id,
    recorded_department_id,
    weekly_joint_group_id,
    status,
    updated_at
  )
  select
    v_joint.week_id,
    v_joint.source_group_id,
    m.legacy_group_member_id,
    incoming.directory_member_id,
    m.person_id,
    m.id,
    v_joint.source_group_id,
    v_joint.department_id,
    v_joint.id,
    incoming.status,
    now()
  from jsonb_to_recordset(p_attendance) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    status text
  )
  join public.memberships m
    on m.id = incoming.membership_id
   and m.person_id = incoming.person_id
   and m.group_id = v_joint.source_group_id
   and m.church_id = v_joint.church_id
   and m.department_id = v_joint.department_id
   and m.status in ('active', 'ended')
   and (m.starts_at is null
     or m.starts_at < ((v_week_date + 7)::timestamp at time zone 'Asia/Seoul'))
   and (m.ends_at is null
     or m.ends_at >= (v_week_date::timestamp at time zone 'Asia/Seoul'))
  where incoming.status in ('present', 'absent', 'late', 'excused')
  on conflict (week_id, directory_member_id, group_id)
  do update set
    group_member_id = coalesce(
      excluded.group_member_id,
      public.attendance.group_member_id
    ),
    person_id = excluded.person_id,
    membership_id = excluded.membership_id,
    recorded_group_id = excluded.recorded_group_id,
    recorded_department_id = excluded.recorded_department_id,
    weekly_joint_group_id = excluded.weekly_joint_group_id,
    status = excluded.status,
    updated_at = now();

  get diagnostics v_attendance_count = row_count;

  select count(*)::integer
    into v_input_count
  from jsonb_to_recordset(p_prayers) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    content text,
    status text
  );

  if exists (
    select 1
    from public.prayer_entries existing
    join (
      select distinct incoming.directory_member_id
      from jsonb_to_recordset(p_prayers) as incoming(
        directory_member_id uuid,
        person_id uuid,
        membership_id uuid,
        content text,
        status text
      )
    ) incoming
      on incoming.directory_member_id = existing.directory_member_id
    where existing.week_id = v_joint.week_id
      and coalesce(existing.recorded_group_id, existing.group_id)
        is distinct from v_joint.source_group_id
  ) then
    raise exception using
      errcode = '23514',
      message = 'an existing prayer entry belongs to another group';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_prayers) as incoming(
      directory_member_id uuid,
      person_id uuid,
      membership_id uuid,
      content text,
      status text
    )
    group by incoming.membership_id
    having incoming.membership_id is null or count(*) <> 1
  ) then
    raise exception using
      errcode = '23514',
      message = 'prayer payload contains duplicate or missing memberships';
  end if;

  select count(*)::integer
    into v_valid_count
  from jsonb_to_recordset(p_prayers) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    content text,
    status text
  )
  join public.memberships m
    on m.id = incoming.membership_id
   and m.person_id = incoming.person_id
   and m.group_id = v_joint.source_group_id
   and m.church_id = v_joint.church_id
   and m.department_id = v_joint.department_id
   and m.status in ('active', 'ended')
   and (m.starts_at is null
     or m.starts_at < ((v_week_date + 7)::timestamp at time zone 'Asia/Seoul'))
   and (m.ends_at is null
     or m.ends_at >= (v_week_date::timestamp at time zone 'Asia/Seoul'))
   and (
     m.legacy_member_directory_id = incoming.directory_member_id
     or (
       m.legacy_member_directory_id is null
       and exists (
         select 1
         from public.member_directory md
         where md.id = incoming.directory_member_id
           and md.person_id = m.person_id
           and md.church_id = v_joint.church_id
           and md.department_id = v_joint.department_id
       )
     )
   )
  where nullif(btrim(incoming.content), '') is not null
    and incoming.status in ('draft', 'published');

  if v_valid_count <> v_input_count then
    raise exception using
      errcode = '23514',
      message = 'prayer payload contains a non-source membership or blank content';
  end if;

  if v_input_count > 0 then
    insert into public.prayer_entries (
      week_id,
      group_id,
      member_id,
      directory_member_id,
      content,
      status,
      person_id,
      membership_id,
      recorded_group_id,
      recorded_department_id,
      weekly_joint_group_id
    )
    select
      v_joint.week_id,
      v_joint.source_group_id,
      coalesce(profile.id, md.profile_id, p.primary_profile_id),
      incoming.directory_member_id,
      incoming.content,
      incoming.status,
      m.person_id,
      m.id,
      v_joint.source_group_id,
      v_joint.department_id,
      v_joint.id
    from jsonb_to_recordset(p_prayers) as incoming(
      directory_member_id uuid,
      person_id uuid,
      membership_id uuid,
      content text,
      status text
    )
    join public.memberships m
      on m.id = incoming.membership_id
     and m.person_id = incoming.person_id
     and m.group_id = v_joint.source_group_id
     and m.church_id = v_joint.church_id
     and m.department_id = v_joint.department_id
    join public.people p on p.id = m.person_id
    left join public.profiles profile on profile.person_id = m.person_id
    left join public.member_directory md
      on md.id = incoming.directory_member_id
    where nullif(btrim(incoming.content), '') is not null
      and incoming.status in ('draft', 'published')
    on conflict (week_id, directory_member_id)
    do update set
      group_id = excluded.group_id,
      member_id = coalesce(excluded.member_id, public.prayer_entries.member_id),
      content = excluded.content,
      status = excluded.status,
      person_id = excluded.person_id,
      membership_id = excluded.membership_id,
      recorded_group_id = excluded.recorded_group_id,
      recorded_department_id = excluded.recorded_department_id,
      weekly_joint_group_id = excluded.weekly_joint_group_id,
      updated_at = now();

    get diagnostics v_prayer_count = row_count;
  end if;

  insert into public.group_week_record_submissions (
    church_id,
    department_id,
    week_id,
    group_id,
    attendance_submitted_at,
    attendance_source,
    attendance_submission_kind,
    prayer_submitted_at,
    prayer_source,
    prayer_submission_kind
  )
  values (
    v_joint.church_id,
    v_joint.department_id,
    v_joint.week_id,
    v_joint.source_group_id,
    case when v_attendance_count > 0 then now() end,
    case when v_attendance_count > 0 then 'app' end,
    case when v_attendance_count > 0 then 'records' end,
    case when v_prayer_count > 0 then now() end,
    case when v_prayer_count > 0 then 'app' end,
    case when v_prayer_count > 0 then 'records' end
  )
  on conflict (week_id, group_id)
  do update set
    attendance_submitted_at = case
      when excluded.attendance_submitted_at is not null
        then excluded.attendance_submitted_at
      else public.group_week_record_submissions.attendance_submitted_at
    end,
    attendance_source = case
      when excluded.attendance_submitted_at is not null
        then excluded.attendance_source
      else public.group_week_record_submissions.attendance_source
    end,
    attendance_submission_kind = case
      when excluded.attendance_submitted_at is not null
        then excluded.attendance_submission_kind
      else public.group_week_record_submissions.attendance_submission_kind
    end,
    prayer_submitted_at = case
      when excluded.prayer_submitted_at is not null
        then excluded.prayer_submitted_at
      else public.group_week_record_submissions.prayer_submitted_at
    end,
    prayer_source = case
      when excluded.prayer_submitted_at is not null
        then excluded.prayer_source
      else public.group_week_record_submissions.prayer_source
    end,
    prayer_submission_kind = case
      when excluded.prayer_submitted_at is not null
        then excluded.prayer_submission_kind
      else public.group_week_record_submissions.prayer_submission_kind
    end,
    updated_at = now();

  return query
  select v_joint.id, v_attendance_count, v_prayer_count;
end;
$$;

revoke all on function public.save_weekly_joint_group_records(uuid, jsonb, jsonb)
  from public, anon;
grant execute on function public.save_weekly_joint_group_records(uuid, jsonb, jsonb)
  to authenticated, service_role;

-- Replace the broad group-week submission policies so a joint actor can see
-- and update only the B/week row explicitly covered by the joint agreement.
drop policy if exists "group_week_record_submissions_select"
  on public.group_week_record_submissions;
drop policy if exists "group_week_record_submissions_insert"
  on public.group_week_record_submissions;
drop policy if exists "group_week_record_submissions_update"
  on public.group_week_record_submissions;

create policy "group_week_record_submissions_select"
on public.group_week_record_submissions
for select
to authenticated
using (
  public.can_manage_group_week_record_submission(group_id, week_id, church_id)
  or public.can_act_for_weekly_joint_source(group_id, week_id, church_id)
);

create policy "group_week_record_submissions_insert"
on public.group_week_record_submissions
for insert
to authenticated
with check (
  exists (
    select 1
    from public.groups g
    join public.departments d
      on d.id = g.department_id
     and d.church_id = g.church_id
    join public.weeks w
      on w.id = group_week_record_submissions.week_id
     and w.church_id = g.church_id
    where g.id = group_week_record_submissions.group_id
      and g.department_id = group_week_record_submissions.department_id
      and g.church_id = group_week_record_submissions.church_id
      and (
        public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        or public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
      )
  )
);

create policy "group_week_record_submissions_update"
on public.group_week_record_submissions
for update
to authenticated
using (
  public.can_manage_group_week_record_submission(group_id, week_id, church_id)
  or public.can_act_for_weekly_joint_source(group_id, week_id, church_id)
)
with check (
  exists (
    select 1
    from public.groups g
    join public.departments d
      on d.id = g.department_id
     and d.church_id = g.church_id
    join public.weeks w
      on w.id = group_week_record_submissions.week_id
     and w.church_id = g.church_id
    where g.id = group_week_record_submissions.group_id
      and g.department_id = group_week_record_submissions.department_id
      and g.church_id = group_week_record_submissions.church_id
      and (
        public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        or public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
      )
  )
);

-- Attendance and prayer SELECT policies must be narrowed before adding the
-- joint actor branch; permissive policies are ORed by PostgreSQL.
drop policy if exists "Attendance church isolation" on public.attendance;
create policy "Attendance church isolation"
on public.attendance
for select
to authenticated
using (
  exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(attendance.recorded_group_id, attendance.group_id)
     and g.church_id = w.church_id
    where w.id = attendance.week_id
      and (
        public.check_is_master()
        or public.is_admin_approved(w.church_id)
        or public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        or public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
      )
  )
);

drop policy if exists "Attendance manage" on public.attendance;
create policy "Attendance manage"
on public.attendance
as permissive
for all
to authenticated
using (
  exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(attendance.recorded_group_id, attendance.group_id)
     and g.church_id = w.church_id
    where w.id = attendance.week_id
      and (
        public.check_is_master()
        or public.is_admin_approved(w.church_id)
        or public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        or public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
      )
  )
)
with check (
  exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(attendance.recorded_group_id, attendance.group_id)
     and g.church_id = w.church_id
    where w.id = attendance.week_id
      and (
        public.check_is_master()
        or public.is_admin_approved(w.church_id)
        or public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        or public.can_write_weekly_joint_record(
          attendance.weekly_joint_group_id,
          g.id,
          w.id,
          w.church_id,
          g.department_id,
          attendance.recorded_group_id,
          attendance.recorded_department_id
        )
      )
  )
);

drop policy if exists "Prayers church isolation" on public.prayer_entries;
create policy "Prayers church isolation"
on public.prayer_entries
for select
to authenticated
using (
  exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(
        prayer_entries.recorded_group_id,
        prayer_entries.group_id
      )
     and g.church_id = w.church_id
    where w.id = prayer_entries.week_id
      and (
        public.check_is_master()
        or public.is_admin_approved(w.church_id)
        or prayer_entries.member_id = (select auth.uid())
        or public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        or public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
        or (
          prayer_entries.status = 'published'
          and exists (
            select 1
            from public.profiles viewer
            join public.memberships viewer_membership
              on viewer_membership.person_id = viewer.person_id
             and viewer_membership.church_id = w.church_id
             and viewer_membership.department_id = g.department_id
             and viewer_membership.status = 'active'
             and (viewer_membership.starts_at is null
               or viewer_membership.starts_at < ((w.week_date + 7)::timestamp at time zone 'Asia/Seoul'))
             and (viewer_membership.ends_at is null
               or viewer_membership.ends_at >= (w.week_date::timestamp at time zone 'Asia/Seoul'))
            where viewer.id = (select auth.uid())
              and (
                viewer_membership.role in ('leader', 'admin')
                or viewer_membership.group_id = g.id
              )
          )
        )
      )
  )
);

drop policy if exists "Prayers self/admin manage" on public.prayer_entries;
create policy "Prayers self/admin manage"
on public.prayer_entries
as permissive
for all
to authenticated
using (
  prayer_entries.member_id = (select auth.uid())
  or exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(
        prayer_entries.recorded_group_id,
        prayer_entries.group_id
      )
     and g.church_id = w.church_id
    where w.id = prayer_entries.week_id
      and (
        public.check_is_master()
        or public.is_admin_approved(w.church_id)
        or public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        or public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
      )
  )
)
with check (
  prayer_entries.member_id = (select auth.uid())
  or exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(
        prayer_entries.recorded_group_id,
        prayer_entries.group_id
      )
     and g.church_id = w.church_id
    where w.id = prayer_entries.week_id
      and (
        public.check_is_master()
        or public.is_admin_approved(w.church_id)
        or public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        or public.can_write_weekly_joint_record(
          prayer_entries.weekly_joint_group_id,
          g.id,
          w.id,
          w.church_id,
          g.department_id,
          prayer_entries.recorded_group_id,
          prayer_entries.recorded_department_id
        )
      )
  )
);

grant select, insert, update on public.attendance to authenticated;
grant select, insert, update on public.prayer_entries to authenticated;

comment on table public.weekly_joint_groups is
  'One explicit A-acts-for-B agreement for one church, department, and service week. B remains the record owner.';
comment on column public.attendance.weekly_joint_group_id is
  'Optional A-acts-for-B context; when set, group and recorded_group stay B.';
comment on column public.prayer_entries.weekly_joint_group_id is
  'Optional A-acts-for-B context; when set, group and recorded_group stay B.';

commit;
