-- Canonical weekly joint record writers without direct member_directory reads.
--
-- This bounded candidate replaces only save_weekly_joint_group_records and
-- validate_weekly_joint_record_context. It keeps the RPC signatures, scope and
-- authority predicates, record-key upserts, B-owned historical group and
-- department identity, and draft/status checks. Memberships carry the only
-- compatibility pointer: a non-NULL legacy_member_directory_id must equal the
-- incoming row pointer, while canonical-only memberships require both pointers
-- to be NULL. Existing prayer rows are matched by canonical person_id and, for
-- legacy rows, by a non-NULL directory pointer so cross-group copy protection
-- remains effective without reading the retired directory.
--
-- Apply only on the isolated local clone. No DEV or remote database is touched.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE
  v_name text;
  v_definition text;
  v_kind "char";
  v_volatility "char";
  v_security boolean;
  v_md_occurrences integer;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.weekly_joint_groups') IS NULL
     OR to_regclass('public.weeks') IS NULL
     OR to_regclass('public.attendance') IS NULL
     OR to_regclass('public.prayer_entries') IS NULL
     OR to_regprocedure('public.save_weekly_joint_group_records(uuid,jsonb,jsonb)') IS NULL
     OR to_regprocedure('public.validate_weekly_joint_record_context()') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'weekly joint canonical sources, record tables, or target functions are missing';
  END IF;

  SELECT p.prokind, p.provolatile, p.prosecdef,
         pg_get_functiondef(p.oid),
         (length(lower(pg_get_functiondef(p.oid)))
           - length(replace(lower(pg_get_functiondef(p.oid)), 'public.member_directory', '')))
           / length('public.member_directory')
           INTO v_kind, v_volatility, v_security, v_definition, v_md_occurrences
  FROM pg_proc p
  WHERE p.oid = 'public.save_weekly_joint_group_records(uuid,jsonb,jsonb)'::regprocedure;
  IF v_kind <> 'f' OR v_volatility <> 'v' OR v_security THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'save writer security/volatility contract changed';
  END IF;
  IF v_md_occurrences <> 3
     OR position('public.weekly_joint_group_scope_is_valid' IN v_definition) = 0
     OR position('public.check_is_master' IN v_definition) = 0
     OR position('public.can_manage_group_week_record_submission' IN v_definition) = 0
     OR position('on conflict (week_id, person_id, recorded_group_id)' IN lower(v_definition)) = 0
     OR position('draft' IN lower(v_definition)) = 0
     OR position('published' IN lower(v_definition)) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'save writer source no longer matches the bounded canonical conversion contract';
  END IF;

  SELECT p.prokind, p.provolatile, p.prosecdef,
         pg_get_functiondef(p.oid),
         (length(lower(pg_get_functiondef(p.oid)))
           - length(replace(lower(pg_get_functiondef(p.oid)), 'public.member_directory', '')))
           / length('public.member_directory')
           INTO v_kind, v_volatility, v_security, v_definition, v_md_occurrences
  FROM pg_proc p
  WHERE p.oid = 'public.validate_weekly_joint_record_context()'::regprocedure;
  IF v_kind <> 'f' OR v_volatility <> 'v' OR v_security THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'joint context trigger security/volatility contract changed';
  END IF;
  IF v_md_occurrences <> 1
     OR position('weekly_joint_group_id' IN lower(v_definition)) = 0
     OR position('recorded_group_id' IN lower(v_definition)) = 0
     OR position('recorded_department_id' IN lower(v_definition)) = 0
     OR position('membership_id' IN lower(v_definition)) = 0
     OR position('legacy_member_directory_id' IN lower(v_definition)) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'joint context trigger source no longer matches the bounded canonical conversion contract';
  END IF;

  IF to_regclass('public.member_directory') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'legacy directory table is required by the existing record compatibility columns';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.save_weekly_joint_group_records(p_joint_group_id uuid, p_attendance jsonb, p_prayers jsonb DEFAULT '[]'::jsonb)
 RETURNS TABLE(joint_group_id uuid, attendance_count integer, prayer_count integer)
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
    or public.can_manage_department(v_joint.church_id, v_joint.department_id)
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
       and incoming.directory_member_id is null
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
  on conflict (week_id, person_id, recorded_group_id)
  do update set
    directory_member_id = coalesce(excluded.directory_member_id, public.attendance.directory_member_id),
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
      select distinct
        incoming.directory_member_id,
        incoming.person_id
      from jsonb_to_recordset(p_prayers) as incoming(
        directory_member_id uuid,
        person_id uuid,
        membership_id uuid,
        content text,
        status text
      )
    ) incoming
      on (
        incoming.person_id is not null
        and existing.person_id = incoming.person_id
      )
      or (
        incoming.directory_member_id is not null
        and existing.directory_member_id = incoming.directory_member_id
      )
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
       and incoming.directory_member_id is null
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
      coalesce(profile.id, p.primary_profile_id),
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
    where nullif(btrim(incoming.content), '') is not null
      and incoming.status in ('draft', 'published')
    on conflict (week_id, person_id, recorded_group_id)
    do update set
      directory_member_id = coalesce(excluded.directory_member_id, public.prayer_entries.directory_member_id),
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
$function$;

CREATE OR REPLACE FUNCTION public.validate_weekly_joint_record_context()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_joint public.weekly_joint_groups%rowtype;
  v_membership public.memberships%rowtype;
  v_week_date date;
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

  -- A legacy pointer is a compatibility value on the canonical membership.
  -- Canonical-only memberships intentionally carry NULL in both places; no
  -- directory row is consulted or synthesized for the historical record.
  if v_membership.legacy_member_directory_id is distinct from new.directory_member_id then
    raise exception using
      errcode = '23514',
      message = 'joint record directory member must belong to the source membership';
  end if;

  return new;
end;
$function$;

DO $verify$
DECLARE
  v_save text;
  v_validate text;
BEGIN
  SELECT pg_get_functiondef('public.save_weekly_joint_group_records(uuid,jsonb,jsonb)'::regprocedure)
    INTO v_save;
  SELECT pg_get_functiondef('public.validate_weekly_joint_record_context()'::regprocedure)
    INTO v_validate;

  IF position('public.member_directory' IN lower(v_save)) > 0
     OR position('public.member_directory' IN lower(v_validate)) > 0
     OR v_save ~* 'public[.]member_profiles|public[.]group_members'
     OR v_validate ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'weekly joint writer still directly reads a retired directory/group source';
  END IF;
  IF position('public.people' IN lower(v_save)) = 0
     OR position('public.memberships' IN lower(v_save)) = 0
     OR position('public.memberships' IN lower(v_validate)) = 0
     OR position('legacy_member_directory_id' IN lower(v_save)) = 0
     OR position('legacy_member_directory_id' IN lower(v_validate)) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'weekly joint writer lost canonical people/membership identity sources';
  END IF;
  IF position('incoming.directory_member_id is null' IN lower(v_save)) = 0
     OR position('is distinct from new.directory_member_id' IN lower(v_validate)) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical-only pointer handling is missing';
  END IF;
  IF position('existing.person_id = incoming.person_id' IN lower(v_save)) = 0
     OR position('existing.directory_member_id = incoming.directory_member_id' IN lower(v_save)) = 0
     OR position('is distinct from v_joint.source_group_id' IN lower(v_save)) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'cross-group prayer copy protection is missing';
  END IF;
  IF position('on conflict (week_id, person_id, recorded_group_id)' IN lower(v_save)) = 0
     OR position('recorded_group_id = excluded.recorded_group_id' IN lower(v_save)) = 0
     OR position('recorded_department_id = excluded.recorded_department_id' IN lower(v_save)) = 0
     OR position('weekly_joint_group_id = excluded.weekly_joint_group_id' IN lower(v_save)) = 0
     OR position('can_manage_group_week_record_submission' IN lower(v_save)) = 0
     OR position('draft' IN lower(v_save)) = 0
     OR position('published' IN lower(v_save)) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'weekly joint ownership, key, authority, or draft contract changed';
  END IF;
  RAISE NOTICE 'PASS: weekly joint writers use people/memberships legacy pointers and support canonical-only records without direct member_directory reads.';
END
$verify$;

COMMIT;
