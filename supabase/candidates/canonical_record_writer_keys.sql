-- Requires canonical_record_keys.sql.
BEGIN;
CREATE OR REPLACE FUNCTION public.mark_new_member_group_no_meeting(p_church_id uuid, p_department_id uuid, p_week_id uuid, p_group_id uuid, p_reason text DEFAULT '새가족 모임 없음'::text)
 RETURNS TABLE(group_id uuid, week_id uuid, absent_member_count integer, attendance_submission_kind text, prayer_submission_kind text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_group public.groups%rowtype;
  v_week public.weeks%rowtype;
  v_plan_group_id uuid;
  v_absent_count integer := 0;
begin
  select *
  into v_group
  from public.groups
  where id = p_group_id
    and church_id = p_church_id
    and department_id = p_department_id;

  if not found then
    raise exception 'target group was not found.';
  end if;

  if coalesce(v_group.is_new_member_group, false) is not true then
    raise exception 'only new member groups can submit no-meeting records.';
  end if;

  select *
  into v_week
  from public.weeks
  where id = p_week_id
    and church_id = p_church_id;

  if not found then
    raise exception 'target week was not found.';
  end if;

  if not public.can_manage_group_week_record_submission(
    p_group_id,
    p_week_id,
    p_church_id
  ) then
    raise exception 'not allowed to submit new member group no-meeting records.';
  end if;

  if exists (
    select 1
    from public.attendance a
    where a.week_id = p_week_id
      and coalesce(a.recorded_group_id, a.group_id) = p_group_id
      and a.status in ('present', 'late')
  ) then
    raise exception 'cannot mark no meeting after present attendance was recorded.';
  end if;

  if exists (
    select 1
    from public.prayer_entries pe
    where pe.week_id = p_week_id
      and coalesce(pe.recorded_group_id, pe.group_id) = p_group_id
      and pe.status = 'published'
  ) then
    raise exception 'cannot mark no meeting after published prayers were recorded.';
  end if;

  select rpg.id
  into v_plan_group_id
  from public.regrouping_seasons rs
  join public.regrouping_plan_groups rpg
    on rpg.season_id = rs.id
   and rpg.source_group_id = p_group_id
  where rs.department_id = p_department_id
    and rs.status = 'applied'
    and rs.effective_week_date <= v_week.week_date
    and (rs.end_week_date is null or rs.end_week_date >= v_week.week_date)
    and coalesce(rpg.plan_status, 'active') <> 'ended'
    and coalesce(rpg.starts_week_date, rs.effective_week_date) <= v_week.week_date
    and (rpg.ends_week_date is null or rpg.ends_week_date >= v_week.week_date)
  order by rs.effective_week_date desc, rs.updated_at desc
  limit 1;

  if v_plan_group_id is not null then
    with target_members as (
      select distinct on (rpa.person_id, rpa.source_member_directory_id)
        rpa.source_member_directory_id as directory_member_id,
        rpa.person_id,
        rpa.source_membership_id as membership_id
      from public.regrouping_plan_assignments rpa
      where rpa.plan_group_id = v_plan_group_id
        and rpa.role_in_group = 'member'
        and rpa.source_member_directory_id is not null
        and rpa.starts_week_date <= v_week.week_date
        and (rpa.ends_week_date is null or rpa.ends_week_date >= v_week.week_date)
      order by rpa.person_id, rpa.source_member_directory_id, rpa.sort_order, rpa.updated_at desc
    ),
    upserted as (
      insert into public.attendance (
        week_id,
        group_id,
        directory_member_id,
        person_id,
        membership_id,
        recorded_group_id,
        recorded_department_id,
        status,
        updated_at
      )
      select
        p_week_id,
        p_group_id,
        target_members.directory_member_id,
        target_members.person_id,
        target_members.membership_id,
        p_group_id,
        p_department_id,
        'absent',
        now()
      from target_members
      on conflict (week_id, person_id, recorded_group_id)
      do update
      set directory_member_id = coalesce(excluded.directory_member_id, public.attendance.directory_member_id),
          status = 'absent',
          person_id = coalesce(excluded.person_id, public.attendance.person_id),
          membership_id = coalesce(excluded.membership_id, public.attendance.membership_id),
          recorded_group_id = excluded.recorded_group_id,
          recorded_department_id = excluded.recorded_department_id,
          updated_at = now()
      returning 1
    )
    select count(*)::integer
    into v_absent_count
    from upserted;
  else
    with target_members as (
      select distinct on (m.person_id, m.legacy_member_directory_id)
        m.legacy_member_directory_id as directory_member_id,
        m.person_id,
        m.id as membership_id
      from public.memberships m
      where m.group_id = p_group_id
        and m.department_id = p_department_id
        and m.role = 'member'
        and m.legacy_member_directory_id is not null
        and m.status in ('active', 'ended')
        and (m.starts_at is null or m.starts_at::date <= v_week.week_date)
        and (m.ends_at is null or m.ends_at::date >= v_week.week_date)
      order by m.person_id, m.legacy_member_directory_id, m.updated_at desc, m.starts_at desc nulls last
    ),
    upserted as (
      insert into public.attendance (
        week_id,
        group_id,
        directory_member_id,
        person_id,
        membership_id,
        recorded_group_id,
        recorded_department_id,
        status,
        updated_at
      )
      select
        p_week_id,
        p_group_id,
        target_members.directory_member_id,
        target_members.person_id,
        target_members.membership_id,
        p_group_id,
        p_department_id,
        'absent',
        now()
      from target_members
      on conflict (week_id, person_id, recorded_group_id)
      do update
      set directory_member_id = coalesce(excluded.directory_member_id, public.attendance.directory_member_id),
          status = 'absent',
          person_id = coalesce(excluded.person_id, public.attendance.person_id),
          membership_id = coalesce(excluded.membership_id, public.attendance.membership_id),
          recorded_group_id = excluded.recorded_group_id,
          recorded_department_id = excluded.recorded_department_id,
          updated_at = now()
      returning 1
    )
    select count(*)::integer
    into v_absent_count
    from upserted;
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
    prayer_submission_kind,
    submission_note
  )
  values (
    p_church_id,
    p_department_id,
    p_week_id,
    p_group_id,
    now(),
    'app',
    'no_meeting',
    now(),
    'app',
    'no_meeting',
    nullif(trim(coalesce(p_reason, '')), '')
  )
  on conflict on constraint group_week_record_submissions_week_group_unique
  do update
  set attendance_submitted_at = now(),
      attendance_source = 'app',
      attendance_submission_kind = 'no_meeting',
      prayer_submitted_at = now(),
      prayer_source = 'app',
      prayer_submission_kind = 'no_meeting',
      submission_note = excluded.submission_note,
      updated_at = now();

  return query
  select
    p_group_id,
    p_week_id,
    v_absent_count,
    'no_meeting'::text,
    'no_meeting'::text;
end;
$function$;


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
  on conflict (week_id, person_id, recorded_group_id)
  do update set
    directory_member_id = coalesce(excluded.directory_member_id, public.attendance.directory_member_id),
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

COMMIT;
