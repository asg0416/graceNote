-- Bounded administrator-scope cutover candidate.
--
-- This candidate narrows is_admin_approved() to a current church-wide
-- account_admin_scopes row (or master), then connects only the department-owned
-- policies and weekly record readers listed in tmp/admin-scope-policy-contracts.txt
-- to can_manage_department(). Existing full-admin backfill rows are untouched.
--
-- Apply and test only on an isolated local clone. No remote or DEV mutation is
-- performed by this file. The rollback restores the captured local definitions.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE
  v_requirement record;
BEGIN
  IF to_regclass('public.account_admin_scopes') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'account_admin_scopes and can_manage_department must be installed first.';
  END IF;

  FOR v_requirement IN
    SELECT * FROM (VALUES
      ('attendance', 'Attendance church isolation', 'SELECT'),
      ('attendance', 'Attendance manage', 'ALL'),
      ('attendance_roster_snapshot_events', 'Attendance roster snapshot events select', 'SELECT'),
      ('attendance_roster_snapshot_members', 'Attendance roster snapshot members select', 'SELECT'),
      ('attendance_roster_snapshots', 'Attendance roster snapshots select', 'SELECT'),
      ('departments', 'Depts admin manage', 'ALL'),
      ('families', 'Families admin manage', 'ALL'),
      ('groups', 'Groups admin manage', 'ALL'),
      ('member_directory', 'Directory admin manage', 'ALL'),
      ('memberships', 'Phase2 memberships admin select', 'SELECT'),
      ('no_meeting_days', 'no_meeting_days_select', 'SELECT'),
      ('no_meeting_days', 'no_meeting_days_write', 'ALL'),
      ('notices', 'Notices admin manage', 'ALL'),
      ('person_department_details', 'person_department_details_read', 'SELECT'),
      ('prayer_entries', 'Prayers church isolation', 'SELECT'),
      ('prayer_entries', 'Prayers self/admin manage', 'ALL'),
      ('regrouping_plan_assignments', 'regrouping_plan_assignments_manage_admin', 'ALL'),
      ('regrouping_plan_assignments', 'regrouping_plan_assignments_select_same_church', 'SELECT'),
      ('regrouping_plan_groups', 'regrouping_plan_groups_manage_admin', 'ALL'),
      ('regrouping_plan_groups', 'regrouping_plan_groups_select_same_church', 'SELECT'),
      ('regrouping_seasons', 'regrouping_seasons_manage_admin', 'ALL'),
      ('regrouping_seasons', 'regrouping_seasons_select_same_church', 'SELECT'),
      ('weekly_joint_groups', 'weekly_joint_groups_insert', 'INSERT'),
      ('weekly_joint_groups', 'weekly_joint_groups_select', 'SELECT')
    ) AS required(tablename, policyname, cmd)
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_policies p
      WHERE p.schemaname = 'public'
        AND p.tablename = v_requirement.tablename
        AND p.policyname = v_requirement.policyname
        AND p.cmd = v_requirement.cmd
    ) THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('Required policy is missing: public.%s / %s (%s)',
          v_requirement.tablename, v_requirement.policyname, v_requirement.cmd);
    END IF;
  END LOOP;

  IF to_regprocedure('public.can_manage_group_week_record_submission(uuid,uuid,uuid)') IS NULL
     OR to_regprocedure('public.get_prayer_pending_drafts(uuid[])') IS NULL
     OR to_regprocedure('public.create_weekly_joint_group(uuid,uuid,uuid,uuid,uuid)') IS NULL
     OR to_regprocedure('public.save_weekly_joint_group_records(uuid,jsonb,jsonb)') IS NULL
     OR to_regprocedure('public.get_weekly_joint_group_roster(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'One or more scoped runtime functions are missing.';
  END IF;
END
$guard$;

-- Narrow legacy helper to full church scope or master.
CREATE OR REPLACE FUNCTION public.is_admin_approved(target_church_id uuid DEFAULT NULL::uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_church_id uuid := target_church_id;
BEGIN
  -- Trusted server calls retain their existing bypass. Client policies only
  -- target authenticated, and authenticated callers must pass the erasure
  -- guard before master or scope evaluation.
  IF coalesce(auth.role(), '') = 'service_role' THEN
    RETURN true;
  END IF;
  IF coalesce(auth.role(), '') <> 'authenticated' OR auth.uid() IS NULL THEN
    RETURN false;
  END IF;
  IF NOT coalesce(public.account_access_allowed(), false) THEN
    RETURN false;
  END IF;
  IF public.check_is_master() THEN
    RETURN true;
  END IF;

  IF v_church_id IS NULL THEN
    SELECT p.church_id
      INTO v_church_id
    FROM public.profiles p
    WHERE p.id = auth.uid()
    LIMIT 1;
  END IF;

  IF v_church_id IS NULL THEN
    RETURN false;
  END IF;

  -- NULL means the actor's current church-wide scope. A department-only
  -- scope intentionally does not satisfy this function.
  RETURN coalesce(public.can_manage_department(v_church_id, NULL::uuid), false);
END;
$function$;

-- Keep the harmless anonymous execute surface used by older lookup clients.
-- The narrowed function returns false for anon before touching any account
-- or scope row, so preserving this grant avoids a permission-error regression.
REVOKE ALL ON FUNCTION public.is_admin_approved(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_admin_approved(uuid) TO anon, authenticated, service_role;

-- Replace the five scoped runtime authorization readers.
CREATE OR REPLACE FUNCTION public.can_manage_group_week_record_submission(p_group_id uuid, p_week_id uuid, p_church_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH target_week AS (
    SELECT w.week_date
    FROM public.weeks w
    WHERE w.id = p_week_id
      AND w.church_id = p_church_id
    LIMIT 1
  ),
  target_group AS (
    SELECT g.department_id
    FROM public.groups g
    WHERE g.id = p_group_id
      AND g.church_id = p_church_id
    LIMIT 1
  ),
  current_profile AS (
    SELECT p.person_id
    FROM public.profiles p
    WHERE p.id = auth.uid()
    LIMIT 1
  )
  SELECT coalesce(
    coalesce(auth.role(), '') = 'service_role'
    OR coalesce(public.check_is_master(), false)
    OR EXISTS (
      SELECT 1
      FROM target_group tg
      WHERE public.can_manage_department(
        p_church_id,
        tg.department_id
      )
    )
    OR EXISTS (
      SELECT 1
      FROM public.memberships m
      JOIN current_profile cp
        ON cp.person_id = m.person_id
      JOIN target_week tw
        ON true
      JOIN target_group tg
        ON true
      WHERE m.church_id = p_church_id
        AND m.group_id = p_group_id
        AND m.department_id IS NOT DISTINCT FROM tg.department_id
        AND m.role IN ('leader', 'admin')
        AND m.status IN ('active', 'ended')
        -- Service weeks are KST [week_date, week_date + 7). A membership
        -- starting midweek still governs that week's records.
        AND (
          m.starts_at IS NULL
          OR m.starts_at < ((tw.week_date + 7)::timestamp AT TIME ZONE 'Asia/Seoul')
        )
        AND (
          m.ends_at IS NULL
          OR m.ends_at >= (tw.week_date::timestamp AT TIME ZONE 'Asia/Seoul')
        )
    ),
    false
  );
$function$;

CREATE OR REPLACE FUNCTION public.get_prayer_pending_drafts(p_prayer_ids uuid[])
 RETURNS TABLE(id uuid, draft_content text, draft_updated_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF auth.uid() IS NULL OR NOT coalesce(public.account_access_allowed(),false) THEN
    RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Active authenticated account required';
  END IF;
  IF coalesce(cardinality(p_prayer_ids),0)>500 THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='At most 500 prayer IDs per request';
  END IF;
  RETURN QUERY SELECT pe.id,pe.draft_content,pe.draft_updated_at
  FROM public.prayer_entries pe
  WHERE pe.id=ANY(coalesce(p_prayer_ids,'{}'::uuid[]))
    AND (
      pe.member_id=auth.uid()
      OR EXISTS (
        SELECT 1 FROM public.weeks w JOIN public.groups g
          ON g.id=coalesce(pe.recorded_group_id,pe.group_id) AND g.church_id=w.church_id
        WHERE w.id=pe.week_id AND (
          coalesce(public.check_is_master(),false)
          OR coalesce(public.can_manage_department(
            w.church_id,
            coalesce(pe.recorded_department_id,g.department_id)
          ),false)
          OR (
            (
              pe.recorded_department_id IS NULL
              OR pe.recorded_department_id = g.department_id
            )
            AND (
              coalesce(public.can_manage_group_week_record_submission(g.id,w.id,w.church_id),false)
              OR coalesce(public.can_act_for_weekly_joint_source(g.id,w.id,w.church_id),false)
            )
          )
        )
      )
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_weekly_joint_group(p_church_id uuid, p_department_id uuid, p_week_id uuid, p_acting_group_id uuid, p_source_group_id uuid)
 RETURNS TABLE(id uuid, church_id uuid, department_id uuid, week_id uuid, acting_group_id uuid, source_group_id uuid, created_by uuid, created_at timestamp with time zone)
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
    or public.can_manage_department(p_church_id, p_department_id)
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
$function$
;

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
$function$
;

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
$function$
;

REVOKE ALL ON FUNCTION public.can_manage_group_week_record_submission(uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_manage_group_week_record_submission(uuid, uuid, uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_prayer_pending_drafts(uuid[]) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_prayer_pending_drafts(uuid[]) TO authenticated;
REVOKE ALL ON FUNCTION public.create_weekly_joint_group(uuid, uuid, uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_weekly_joint_group(uuid, uuid, uuid, uuid, uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.save_weekly_joint_group_records(uuid, jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_weekly_joint_group_records(uuid, jsonb, jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_weekly_joint_group_roster(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_weekly_joint_group_roster(uuid) TO authenticated, service_role;

-- Department-owned policies use the explicit department scope.
ALTER POLICY "Attendance church isolation" ON public.attendance
USING (
  EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(attendance.recorded_group_id, attendance.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = attendance.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(attendance.recorded_department_id, g.department_id)
        )
        OR (
          (
            attendance.recorded_department_id IS NULL
            OR attendance.recorded_department_id = g.department_id
          )
          AND (
            public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
            OR public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
          )
        )
      )
  )
);

ALTER POLICY "Attendance manage" ON public.attendance
USING (
  EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(attendance.recorded_group_id, attendance.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = attendance.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(attendance.recorded_department_id, g.department_id)
        )
        OR (
          (
            attendance.recorded_department_id IS NULL
            OR attendance.recorded_department_id = g.department_id
          )
          AND (
            public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
            OR public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
          )
        )
      )
  )
)
WITH CHECK (
  EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(attendance.recorded_group_id, attendance.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = attendance.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(attendance.recorded_department_id, g.department_id)
        )
        OR (
          (
            attendance.recorded_department_id IS NULL
            OR attendance.recorded_department_id = g.department_id
          )
          AND public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        )
        OR public.can_write_weekly_joint_record(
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

ALTER POLICY "Attendance roster snapshot events select" ON public.attendance_roster_snapshot_events
USING (
  EXISTS (
    SELECT 1
    FROM public.attendance_roster_snapshots s
    WHERE s.id = attendance_roster_snapshot_events.snapshot_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(s.church_id, s.department_id)
        OR s.church_id = public.get_my_church_id()
      )
  )
);

ALTER POLICY "Attendance roster snapshot members select" ON public.attendance_roster_snapshot_members
USING (
  EXISTS (
    SELECT 1
    FROM public.attendance_roster_snapshots s
    WHERE s.id = attendance_roster_snapshot_members.snapshot_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(s.church_id, s.department_id)
        OR s.church_id = public.get_my_church_id()
      )
  )
);

ALTER POLICY "Attendance roster snapshots select" ON public.attendance_roster_snapshots
USING (
  public.check_is_master()
  OR public.can_manage_department(church_id, department_id)
  OR church_id = public.get_my_church_id()
);

ALTER POLICY "Depts admin manage" ON public.departments
USING (public.can_manage_department(church_id, id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, id) OR public.check_is_master());

ALTER POLICY "Families admin manage" ON public.families
USING (public.can_manage_department(church_id, department_id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, department_id) OR public.check_is_master());

ALTER POLICY "Groups admin manage" ON public.groups
USING (public.can_manage_department(church_id, department_id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, department_id) OR public.check_is_master());

ALTER POLICY "Directory admin manage" ON public.member_directory
USING (public.can_manage_department(church_id, department_id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, department_id) OR public.check_is_master());

ALTER POLICY "Phase2 memberships admin select" ON public.memberships
USING (
  public.check_is_master()
  OR public.can_manage_department(church_id, department_id)
  OR church_id = public.get_my_church_id()
);

ALTER POLICY "no_meeting_days_select" ON public.no_meeting_days
USING (
  public.check_is_master()
  OR public.can_manage_department(
    (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
    no_meeting_days.department_id
  )
  OR department_id IN (
    SELECT p.department_id
    FROM public.profiles p
    WHERE p.id = auth.uid()
      AND p.department_id IS NOT NULL
  )
);

ALTER POLICY "no_meeting_days_write" ON public.no_meeting_days
USING (
  public.check_is_master()
  OR public.can_manage_department(
    (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
    no_meeting_days.department_id
  )
)
WITH CHECK (
  public.check_is_master()
  OR public.can_manage_department(
    (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
    no_meeting_days.department_id
  )
);

ALTER POLICY "Notices admin manage" ON public.notices
USING (public.can_manage_department(church_id, department_id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, department_id) OR public.check_is_master());

ALTER POLICY person_department_details_read ON public.person_department_details
USING (
  public.check_is_master()
  OR EXISTS (
    SELECT 1
    FROM public.profiles viewer
    WHERE viewer.id = auth.uid()
      AND viewer.person_id = person_department_details.person_id
  )
  OR EXISTS (
    SELECT 1
    FROM public.departments department
    WHERE department.id = person_department_details.department_id
      AND public.can_manage_department(
        department.church_id,
        person_department_details.department_id
      )
  )
  OR EXISTS (
    SELECT 1
    FROM public.profiles viewer
    JOIN public.memberships leader
      ON leader.person_id = viewer.person_id
    JOIN public.departments department
      ON department.id = person_department_details.department_id
     AND department.id = leader.department_id
     AND department.church_id = leader.church_id
    WHERE viewer.id = auth.uid()
      AND leader.role = 'leader'
      AND leader.status = 'active'
      AND leader.starts_at <= now()
      AND (leader.ends_at IS NULL OR leader.ends_at > now())
      AND department.is_active IS NOT FALSE
      AND (department.ended_at IS NULL OR department.ended_at > now())
  )
);

ALTER POLICY "Prayers church isolation" ON public.prayer_entries
USING (
  EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(prayer_entries.recorded_group_id, prayer_entries.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = prayer_entries.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(prayer_entries.recorded_department_id, g.department_id)
        )
        OR prayer_entries.member_id = (SELECT auth.uid())
        OR (
          (
            prayer_entries.recorded_department_id IS NULL
            OR prayer_entries.recorded_department_id = g.department_id
          )
          AND (
            public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
            OR public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
          )
        )
        OR (
          prayer_entries.status = 'published'
          AND (
            prayer_entries.recorded_department_id IS NULL
            OR prayer_entries.recorded_department_id = g.department_id
          )
          AND EXISTS (
            SELECT 1
            FROM public.profiles viewer
            JOIN public.memberships viewer_membership
              ON viewer_membership.person_id = viewer.person_id
             AND viewer_membership.church_id = w.church_id
             AND viewer_membership.department_id = g.department_id
             AND viewer_membership.status = 'active'
             AND (viewer_membership.starts_at IS NULL
               OR viewer_membership.starts_at < ((w.week_date + 7)::timestamp AT TIME ZONE 'Asia/Seoul'))
             AND (viewer_membership.ends_at IS NULL
               OR viewer_membership.ends_at >= (w.week_date::timestamp AT TIME ZONE 'Asia/Seoul'))
            WHERE viewer.id = (SELECT auth.uid())
              AND (
                viewer_membership.role = 'leader'
                OR viewer_membership.group_id = g.id
              )
          )
        )
      )
  )
);

ALTER POLICY "Prayers self/admin manage" ON public.prayer_entries
USING (
  prayer_entries.member_id = (SELECT auth.uid())
  OR EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(prayer_entries.recorded_group_id, prayer_entries.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = prayer_entries.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(prayer_entries.recorded_department_id, g.department_id)
        )
        OR (
          (
            prayer_entries.recorded_department_id IS NULL
            OR prayer_entries.recorded_department_id = g.department_id
          )
          AND (
            public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
            OR public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
          )
        )
      )
  )
)
WITH CHECK (
  prayer_entries.member_id = (SELECT auth.uid())
  OR EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(prayer_entries.recorded_group_id, prayer_entries.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = prayer_entries.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(prayer_entries.recorded_department_id, g.department_id)
        )
        OR (
          (
            prayer_entries.recorded_department_id IS NULL
            OR prayer_entries.recorded_department_id = g.department_id
          )
          AND public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        )
        OR public.can_write_weekly_joint_record(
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

ALTER POLICY regrouping_plan_assignments_manage_admin ON public.regrouping_plan_assignments
USING (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_assignments.season_id
      AND (public.check_is_master() OR public.can_manage_department(s.church_id, s.department_id))
  )
)
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_assignments.season_id
      AND (public.check_is_master() OR public.can_manage_department(s.church_id, s.department_id))
  )
);

ALTER POLICY regrouping_plan_assignments_select_same_church ON public.regrouping_plan_assignments
USING (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_assignments.season_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(s.church_id, s.department_id)
        OR s.church_id = public.get_my_church_id()
      )
  )
);

ALTER POLICY regrouping_plan_groups_manage_admin ON public.regrouping_plan_groups
USING (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_groups.season_id
      AND (public.check_is_master() OR public.can_manage_department(s.church_id, s.department_id))
  )
)
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_groups.season_id
      AND (public.check_is_master() OR public.can_manage_department(s.church_id, s.department_id))
  )
);

ALTER POLICY regrouping_plan_groups_select_same_church ON public.regrouping_plan_groups
USING (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_groups.season_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(s.church_id, s.department_id)
        OR s.church_id = public.get_my_church_id()
      )
  )
);

ALTER POLICY regrouping_seasons_manage_admin ON public.regrouping_seasons
USING (public.check_is_master() OR public.can_manage_department(church_id, department_id))
WITH CHECK (public.check_is_master() OR public.can_manage_department(church_id, department_id));

ALTER POLICY regrouping_seasons_select_same_church ON public.regrouping_seasons
USING (
  public.check_is_master()
  OR public.can_manage_department(church_id, department_id)
  OR church_id = public.get_my_church_id()
);

ALTER POLICY weekly_joint_groups_insert ON public.weekly_joint_groups
WITH CHECK (
  created_by = (SELECT auth.uid())
  AND public.weekly_joint_group_scope_is_valid(
    church_id, department_id, week_id, acting_group_id, source_group_id
  )
  AND (
    public.check_is_master()
    OR public.can_manage_department(church_id, department_id)
    OR public.can_manage_group_week_record_submission(acting_group_id, week_id, church_id)
  )
);

ALTER POLICY weekly_joint_groups_select ON public.weekly_joint_groups
USING (
  public.weekly_joint_group_scope_is_valid(
    church_id, department_id, week_id, acting_group_id, source_group_id
  )
  AND (
    public.check_is_master()
    OR public.can_manage_department(church_id, department_id)
    OR public.can_manage_group_week_record_submission(acting_group_id, week_id, church_id)
    OR public.can_manage_group_week_record_submission(source_group_id, week_id, church_id)
  )
);

DO $verify$
BEGIN
  IF public.is_admin_approved(NULL::uuid) IS NULL THEN
    RAISE EXCEPTION 'FAIL: narrowed is_admin_approved returned NULL';
  END IF;
  RAISE NOTICE 'PASS: administrator scope policy cutover definitions installed.';
END
$verify$;

COMMIT;
