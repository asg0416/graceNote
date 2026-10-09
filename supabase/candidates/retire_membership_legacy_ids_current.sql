-- Current DEV cutover: preserves all subsequent canonical/security fixes.
-- Retire the duplicate legacy group-membership identifiers after canonical
-- person/membership and attendance record keys are live.
-- DB application is intentionally separate from this candidate artifact.
-- The private backups retain ID mappings for guarded rollback on the same DB.
\set ON_ERROR_STOP on

BEGIN;

LOCK TABLE public.memberships, public.attendance IN ACCESS EXCLUSIVE MODE;

DO $guard$
BEGIN
  IF to_regclass('public.memberships') IS NULL
     OR to_regclass('public.attendance') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42P01',
      MESSAGE = 'Canonical memberships and attendance tables are required.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'public.memberships'::regclass
      AND attname = 'legacy_group_member_id'
      AND NOT attisdropped
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'legacy_group_member_id is already retired or missing.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'public.attendance'::regclass
      AND attname = 'group_member_id'
      AND NOT attisdropped
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'attendance.group_member_id is already retired or missing.';
  END IF;
  IF to_regclass('private.retired_membership_legacy_group_member_id_backup') IS NOT NULL
     OR to_regclass('private.retired_attendance_group_member_id_backup') IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Legacy-ID retirement backups already exist; inspect before retrying.';
  END IF;
  IF to_regclass('private.retired_group_members_backup') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'The existing private retired group-member mapping is required.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.memberships m
    LEFT JOIN private.retired_group_members_backup old_row
      ON old_row.id = m.legacy_group_member_id
    WHERE m.legacy_group_member_id IS NOT NULL
      AND old_row.id IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'A membership legacy ID has no private retired-row mapping.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.attendance a
    LEFT JOIN public.memberships m
      ON m.legacy_group_member_id = a.group_member_id
    WHERE a.group_member_id IS NOT NULL
      AND m.id IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'An attendance legacy ID has no canonical membership mapping.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.attendance a
    JOIN public.memberships m
      ON m.legacy_group_member_id = a.group_member_id
    WHERE a.group_member_id IS NOT NULL
      AND (a.person_id IS NULL OR a.recorded_group_id IS NULL)
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Attendance legacy rows must already have canonical person/group snapshots.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.attendance a
    JOIN public.memberships m
      ON m.legacy_group_member_id = a.group_member_id
    WHERE a.group_member_id IS NOT NULL
      AND a.person_id IS DISTINCT FROM m.person_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Attendance legacy and canonical person identity disagree.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION private.guard_erasing_actor()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE row_data jsonb;
BEGIN
 IF coalesce(auth.role(),'')='authenticated' AND NOT public.account_access_allowed() THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Account deletion is processing; writes are disabled.';
 END IF;
 IF coalesce(auth.role(),'')='authenticated' THEN
  row_data:=CASE WHEN TG_OP='DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
  IF EXISTS(SELECT 1 FROM private.account_erasure_jobs j WHERE
    j.user_id::text IN(row_data->>'profile_id',row_data->>'user_id',row_data->>'member_id')
    OR (TG_TABLE_NAME='profiles' AND j.user_id::text=row_data->>'id')
    OR j.person_id::text=row_data->>'person_id'
    OR EXISTS(SELECT 1 FROM unnest(j.directory_ids) d WHERE d::text IN(row_data->>'member_directory_id',row_data->>'directory_member_id',row_data->>'legacy_member_directory_id'))
  ) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='This person is being erased; related writes are disabled.'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.erase_account_database(p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE job private.account_erasure_jobs; family uuid; v_transfer_id uuid;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Erasure worker only.'; END IF;
 SELECT * INTO job FROM private.account_erasure_jobs WHERE request_id=p_request_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Prepared erasure job required.'; END IF;
 IF job.phase<>'prepared' THEN RETURN to_jsonb(job); END IF;
 IF EXISTS(SELECT 1 FROM auth.sessions WHERE user_id=job.user_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Revoke all sessions before erasure.';
 END IF;
 IF EXISTS(SELECT 1 FROM storage.objects WHERE owner_id=job.user_id::text OR owner=job.user_id OR (bucket_id='avatars' AND starts_with(name,job.user_id::text||'_')))
 OR EXISTS(SELECT 1 FROM storage.objects o JOIN jsonb_to_recordset(job.storage_objects) AS planned(bucket_id text,name text) ON planned.bucket_id=o.bucket_id AND planned.name=o.name) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove Storage objects through Storage API before erasure.';
 END IF;
 PERFORM 1 FROM public.profiles WHERE id=job.user_id FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.profiles WHERE id=job.user_id AND (coalesce(is_master,false) OR role::text IN ('admin','master'))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Administrator handoff required.';
 END IF;
 IF EXISTS(SELECT 1 FROM public.profiles WHERE person_id=job.person_id AND id<>job.user_id)
 OR EXISTS(SELECT 1 FROM public.people WHERE id=job.person_id AND primary_profile_id IS NOT NULL AND primary_profile_id<>job.user_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person ownership changed; review required.';
 END IF;
 SELECT family_id INTO family FROM public.profiles WHERE id=job.user_id;
 -- Delete the subject's records; prayers authored for other people stay intact.
 DELETE FROM public.prayer_entries WHERE person_id=job.person_id
   OR (person_id IS NULL AND (member_id=job.user_id OR directory_member_id=ANY(job.directory_ids)));
 DELETE FROM public.attendance WHERE person_id=job.person_id
   OR (person_id IS NULL AND directory_member_id=ANY(job.directory_ids));
 DELETE FROM public.attendance_roster_snapshot_events WHERE person_id=job.person_id
   OR "before"->>'person_id'=job.person_id::text OR "after"->>'person_id'=job.person_id::text;
 DELETE FROM public.attendance_roster_snapshot_members WHERE person_id=job.person_id;
 UPDATE public.attendance_roster_snapshot_events SET created_by=NULL WHERE created_by=job.user_id;

 -- Remove the withdrawing person's graduation links explicitly. The person FK
 -- remains RESTRICT so ordinary person deletion cannot silently erase handoffs.
 FOR v_transfer_id IN
  DELETE FROM public.department_transfer_members WHERE person_id=job.person_id
  RETURNING transfer_id
 LOOP
  DELETE FROM public.department_transfers b WHERE b.id=v_transfer_id
   AND NOT EXISTS(SELECT 1 FROM public.department_transfer_members t WHERE t.transfer_id=b.id);
  UPDATE public.department_transfers b SET
   status=CASE
    WHEN NOT EXISTS(SELECT 1 FROM public.department_transfer_members t WHERE t.transfer_id=b.id AND t.status='pending') THEN 'completed'
    WHEN EXISTS(SELECT 1 FROM public.department_transfer_members t WHERE t.transfer_id=b.id AND t.status='accepted') THEN 'partial'
    ELSE 'pending' END,
   completed_at=CASE
    WHEN NOT EXISTS(SELECT 1 FROM public.department_transfer_members t WHERE t.transfer_id=b.id AND t.status='pending') THEN coalesce(b.completed_at,clock_timestamp())
    ELSE NULL END,
   updated_at=clock_timestamp()
  WHERE b.id=v_transfer_id;
 END LOOP;
 DELETE FROM public.member_directory WHERE id=ANY(job.directory_ids);
 DELETE FROM public.memberships WHERE person_id=job.person_id;
 DELETE FROM private.person_church_transfer_events WHERE person_id=job.person_id;
 UPDATE private.person_church_transfer_events SET actor_id=NULL WHERE actor_id=job.user_id;
 DELETE FROM public.fcm_tokens WHERE user_id=job.user_id;
 UPDATE public.no_meeting_days SET created_by=NULL WHERE created_by=job.user_id;
 -- Prevent profile FK updates from rehydrating a person while erasing it.
 DELETE FROM public.profiles WHERE id=job.user_id;
 DELETE FROM public.people WHERE id=job.person_id;
 IF family IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.profiles WHERE family_id=family) THEN
  DELETE FROM public.families f WHERE f.id=family AND NOT EXISTS(SELECT 1
    FROM public.person_department_details pdd
    JOIN public.departments d ON d.id=pdd.department_id
    WHERE pdd.family_name=f.name AND d.church_id=f.church_id);
 END IF;
 DELETE FROM public.phone_verifications WHERE user_id=job.user_id;
 DELETE FROM private.verified_phone_claims WHERE user_id=job.user_id;
 DELETE FROM public.user_policy_consents WHERE user_id=job.user_id;
 UPDATE private.account_erasure_jobs SET phase='database_erased',updated_at=clock_timestamp() WHERE request_id=job.request_id RETURNING * INTO job;
 RETURN to_jsonb(job);
END;
$function$;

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

CREATE OR REPLACE FUNCTION public.guard_directory_person_boundary()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_person public.people%rowtype;
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.person_id IS NOT NULL AND NEW.person_id IS DISTINCT FROM OLD.person_id THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Existing directory identity cannot be replaced by an update.';
  END IF;
  IF NEW.department_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.departments d WHERE d.id = NEW.department_id AND d.church_id = NEW.church_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Department belongs to another church.';
  END IF;
  IF NEW.profile_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.id = NEW.profile_id AND p.church_id = NEW.church_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Profile belongs to another church.';
  END IF;
  SELECT * INTO v_person FROM public.people WHERE id = NEW.person_id FOR UPDATE;
  IF FOUND THEN
    IF private.resolve_person_write_church(NEW.person_id) IS DISTINCT FROM NEW.church_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Church transfer requires a dedicated workflow.';
    END IF;
    IF coalesce(auth.role(), '') = 'authenticated'
       AND NOT coalesce(public.can_manage_department(NEW.church_id, NEW.department_id), false)
       AND v_person.primary_profile_id IS DISTINCT FROM auth.uid()
       AND NOT coalesce(private.can_claim_verified_person(NEW.person_id, NEW.profile_id, NEW.full_name, NEW.phone), false)
       AND NOT EXISTS (
         SELECT 1 FROM public.memberships m
         LEFT JOIN public.groups g ON g.id=m.group_id AND g.church_id=m.church_id
         WHERE m.person_id = NEW.person_id AND m.church_id = NEW.church_id
           AND public.check_group_leader_permission(m.church_id, m.department_id, g.name)
       )
       AND NOT EXISTS (
         -- Only a server-created affiliation for this exact pending directory.
         -- Authenticated clients have no membership write policy.
         SELECT 1 FROM public.memberships m
         WHERE TG_OP='INSERT' AND m.legacy_member_directory_id=NEW.id
           AND m.person_id=NEW.person_id AND m.church_id=NEW.church_id
           AND m.department_id IS NOT DISTINCT FROM NEW.department_id
           AND public.check_group_leader_permission(NEW.church_id,NEW.department_id,NEW.group_name)
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Person is outside your management scope.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.move_member_directory_to_group_unchecked(p_member_directory_id uuid, p_source_group_id uuid, p_target_group_id uuid, p_effective_week_date date)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_member public.member_directory%rowtype;
  v_saved public.member_directory%rowtype;
  v_source_group public.groups%rowtype;
  v_target_group public.groups%rowtype;
  v_current_season public.regrouping_seasons%rowtype;
  v_requested_week date := public.phase3_week_start(coalesce(p_effective_week_date, current_date));
  v_today_week date := public.phase3_week_start(current_date);
  v_effective_week date;
  v_effective_start timestamp with time zone;
  v_source_end timestamp with time zone;
  v_person_id uuid;
  v_target_membership_id uuid;
  v_source_plan_group_id uuid;
  v_target_plan_group_id uuid;
  v_source_assignment_id uuid;
  v_target_assignment_id uuid;
  v_source_assignment_start_week date;
  v_source_assignment_end_week date;
  v_source_group_name text;
  v_membership_role text;
  v_assignment_role text;
  v_next_sort_order integer;
begin
  if p_member_directory_id is null then
    raise exception 'member_directory_id is required.';
  end if;

  if p_target_group_id is null then
    raise exception 'target_group_id is required.';
  end if;

  select *
  into v_member
  from public.member_directory
  where id = p_member_directory_id;

  if not found then
    raise exception 'Member directory row % does not exist.', p_member_directory_id;
  end if;

  select *
  into v_target_group
  from public.groups
  where id = p_target_group_id;

  if not found then
    raise exception 'Target group % does not exist.', p_target_group_id;
  end if;

  if v_target_group.church_id <> v_member.church_id
     or v_target_group.department_id <> v_member.department_id then
    raise exception 'Target group belongs to another church or department.';
  end if;

  if p_source_group_id is not null then
    select *
    into v_source_group
    from public.groups
    where id = p_source_group_id;
  end if;

  v_effective_week := v_requested_week;

  select *
  into v_current_season
  from public.regrouping_seasons s
  where s.church_id = v_member.church_id
    and s.department_id = v_member.department_id
    and s.status = 'applied'
    and s.effective_week_date <= v_today_week
    and (s.end_week_date is null or s.end_week_date >= v_today_week)
  order by s.effective_week_date desc, s.created_at desc
  limit 1;

  if v_current_season.id is null then
    select *
    into v_current_season
    from public.regrouping_seasons s
    where s.church_id = v_member.church_id
      and s.department_id = v_member.department_id
      and s.status = 'applied'
      and s.effective_week_date <= v_requested_week
      and (s.end_week_date is null or s.end_week_date >= v_requested_week)
    order by s.effective_week_date desc, s.created_at desc
    limit 1;
  end if;

  if v_current_season.id is not null then
    if v_effective_week < v_current_season.effective_week_date then
      v_effective_week := v_current_season.effective_week_date;
    end if;

    if v_current_season.end_week_date is not null
       and v_effective_week > v_current_season.end_week_date then
      v_effective_week := v_current_season.end_week_date;
    end if;

    if v_effective_week > v_today_week then
      v_effective_week := v_today_week;
    end if;

    if v_effective_week < v_current_season.effective_week_date then
      v_effective_week := v_current_season.effective_week_date;
    end if;
  end if;

  v_effective_start := v_effective_week::timestamp with time zone;
  v_source_end := v_effective_start - interval '1 second';
  v_membership_role := case when v_member.role_in_group = 'leader' then 'leader' else 'member' end;
  v_assignment_role := case
    when v_member.role_in_group in ('leader', 'admin', 'sub_leader') then v_member.role_in_group
    else 'member'
  end;

  v_person_id := public.phase2_upsert_person(
    v_member.church_id,
    v_member.person_id,
    v_member.profile_id,
    v_member.id,
    v_member.full_name,
    v_member.phone
  );

  if v_person_id is not null then
    perform pg_advisory_xact_lock(
      hashtextextended(
        format('directory-group-move:%s:%s:%s', v_person_id, v_member.church_id, v_member.department_id),
        0
      )
    );
  end if;

  if p_source_group_id is not null then
    update public.memberships m
    set status = 'ended',
        starts_at = least(m.starts_at, v_source_end),
        ends_at = v_source_end,
        updated_at = now()
    where m.person_id = v_person_id
      and m.church_id = v_member.church_id
      and m.department_id = v_member.department_id
      and m.group_id = p_source_group_id
      and m.status = 'active';
  end if;

  select m.id
  into v_target_membership_id
  from public.memberships m
  where m.person_id = v_person_id
    and m.church_id = v_member.church_id
    and m.department_id = v_member.department_id
    and (
      m.group_id = p_target_group_id
      or m.legacy_member_directory_id = v_member.id
    )
    and m.status = 'active'
    and m.starts_at <= now()
    and (m.ends_at is null or m.ends_at >= now())
  order by
    case
      when m.group_id = p_target_group_id then 0
      else 1
    end,
    m.updated_at desc nulls last,
    m.starts_at desc nulls last,
    m.id
  limit 1;

  if v_target_membership_id is null then
    insert into public.memberships (
      church_id,
      department_id,
      person_id,
      group_id,
      role,
      status,
      starts_at,
      ends_at,
      legacy_member_directory_id
    )
    values (
      v_member.church_id,
      v_member.department_id,
      v_person_id,
      p_target_group_id,
      v_membership_role,
      'active',
      v_effective_start,
      null,
      v_member.id
    )
    returning id into v_target_membership_id;
  else
    update public.memberships
    set group_id = p_target_group_id,
        role = v_membership_role,
        status = 'active',
        starts_at = v_effective_start,
        ends_at = null,
        legacy_member_directory_id = coalesce(legacy_member_directory_id, v_member.id),
        updated_at = now()
    where id = v_target_membership_id;
  end if;

  if v_current_season.id is not null
     and p_source_group_id is not null
     and p_source_group_id <> p_target_group_id then
    select rpg.id
    into v_source_plan_group_id
    from public.regrouping_plan_groups rpg
    where rpg.season_id = v_current_season.id
      and rpg.source_group_id = p_source_group_id
    order by rpg.sort_order, rpg.name
    limit 1;

    select rpg.id
    into v_target_plan_group_id
    from public.regrouping_plan_groups rpg
    where rpg.season_id = v_current_season.id
      and rpg.source_group_id = p_target_group_id
    order by rpg.sort_order, rpg.name
    limit 1;

    if v_target_plan_group_id is not null then
      v_source_group_name := coalesce(nullif(v_source_group.name, ''), nullif(v_member.group_name, ''));

      select rpa.id
      into v_source_assignment_id
      from public.regrouping_plan_assignments rpa
      where rpa.season_id = v_current_season.id
        and rpa.person_id = v_person_id
        and coalesce(rpa.change_type, '') <> 'removed'
        and rpa.plan_group_id is distinct from v_target_plan_group_id
        and (
          (v_source_plan_group_id is not null and rpa.plan_group_id = v_source_plan_group_id)
          or rpa.source_member_directory_id = v_member.id
          or rpa.source_membership_id in (
            select m.id
            from public.memberships m
            where m.person_id = v_person_id
              and m.church_id = v_member.church_id
              and m.department_id = v_member.department_id
              and m.group_id = p_source_group_id
          )
        )
      order by
        case when v_source_plan_group_id is not null and rpa.plan_group_id = v_source_plan_group_id then 0 else 1 end,
        rpa.sort_order,
        rpa.created_at
      limit 1;

      select rpa.id
      into v_target_assignment_id
      from public.regrouping_plan_assignments rpa
      where rpa.season_id = v_current_season.id
        and rpa.person_id = v_person_id
        and rpa.plan_group_id = v_target_plan_group_id
        and coalesce(rpa.change_type, '') <> 'removed'
      order by rpa.sort_order, rpa.created_at
      limit 1;

      if v_source_assignment_id is not null then
        select coalesce(rpa.starts_week_date, v_current_season.effective_week_date),
               v_effective_week - 7
        into v_source_assignment_start_week,
             v_source_assignment_end_week
        from public.regrouping_plan_assignments rpa
        where rpa.id = v_source_assignment_id;
      end if;

      if v_target_assignment_id is not null then
        update public.regrouping_plan_assignments
        set role_in_group = v_assignment_role,
            change_type = 'moved',
            previous_source_group_id = p_source_group_id,
            previous_group_name = v_source_group_name,
            source_membership_id = v_target_membership_id,
            source_member_directory_id = v_member.id,
            starts_week_date = v_effective_week,
            ends_week_date = v_current_season.end_week_date,
            updated_at = now()
        where id = v_target_assignment_id;

        if v_source_assignment_id is not null
           and v_source_assignment_id <> v_target_assignment_id then
          if v_source_assignment_end_week >= v_source_assignment_start_week then
            update public.regrouping_plan_assignments
            set plan_group_id = coalesce(plan_group_id, v_source_plan_group_id),
                starts_week_date = v_source_assignment_start_week,
                ends_week_date = v_source_assignment_end_week,
                updated_at = now()
            where id = v_source_assignment_id;
          else
            delete from public.regrouping_plan_assignments
            where id = v_source_assignment_id;
          end if;
        end if;
      elsif v_source_assignment_id is not null
            and v_source_assignment_end_week < v_source_assignment_start_week then
        update public.regrouping_plan_assignments
        set plan_group_id = v_target_plan_group_id,
            role_in_group = v_assignment_role,
            change_type = 'moved',
            previous_source_group_id = p_source_group_id,
            previous_group_name = v_source_group_name,
            source_membership_id = v_target_membership_id,
            source_member_directory_id = v_member.id,
            starts_week_date = v_effective_week,
            ends_week_date = v_current_season.end_week_date,
            updated_at = now()
        where id = v_source_assignment_id;
      else
        if v_source_assignment_id is not null then
          update public.regrouping_plan_assignments
          set plan_group_id = coalesce(plan_group_id, v_source_plan_group_id),
              starts_week_date = v_source_assignment_start_week,
              ends_week_date = v_source_assignment_end_week,
              updated_at = now()
          where id = v_source_assignment_id;
        end if;

        select coalesce(max(rpa.sort_order) + 1, 0)
        into v_next_sort_order
        from public.regrouping_plan_assignments rpa
        where rpa.season_id = v_current_season.id
          and rpa.plan_group_id = v_target_plan_group_id;

        insert into public.regrouping_plan_assignments (
          season_id,
          plan_group_id,
          person_id,
          role_in_group,
          sort_order,
          change_type,
          previous_source_group_id,
          previous_group_name,
          source_membership_id,
          source_member_directory_id,
          starts_week_date,
          ends_week_date
        )
        values (
          v_current_season.id,
          v_target_plan_group_id,
          v_person_id,
          v_assignment_role,
          v_next_sort_order,
          'moved',
          p_source_group_id,
          v_source_group_name,
          v_target_membership_id,
          v_member.id,
          v_effective_week,
          v_current_season.end_week_date
        )
        on conflict do nothing;
      end if;
    end if;
  end if;

  update public.member_directory
  set person_id = v_person_id,
      group_name = v_target_group.name,
      role_in_group = coalesce(nullif(role_in_group, ''), 'member'),
      is_active = true,
      left_at = null
  where id = v_member.id
  returning * into v_saved;

  return v_saved;
end;
$function$;

CREATE OR REPLACE FUNCTION public.phase2_sync_member_directory()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_person_id uuid;
  v_group_id uuid;
  v_group_name text;
  v_role text;
  v_status text;
  v_now timestamptz := clock_timestamp();
  v_initial_start timestamptz;
  v_new_start timestamptz;
  v_new_end timestamptz;
  v_target_id uuid;
  v_target_starts_at timestamptz;
  v_has_prior boolean := false;
BEGIN
  IF NEW.church_id IS NULL THEN
    RETURN NEW;
  END IF;

  v_group_name := NULLIF(BTRIM(NEW.group_name), '');
  -- The old inactive-assignment guard clears NEW.group_name before this
  -- AFTER trigger runs.  Keep the old group as the canonical close target so
  -- an archive records the real group period instead of an unassigned one.
  IF TG_OP = 'UPDATE'
     AND NEW.is_active = false
     AND v_group_name IS NULL
     AND NULLIF(BTRIM(OLD.group_name), '') IS NOT NULL
  THEN
    v_group_name := NULLIF(BTRIM(OLD.group_name), '');
  END IF;
  v_role := CASE WHEN NEW.role_in_group = 'leader' THEN 'leader' ELSE 'member' END;
  v_status := CASE WHEN COALESCE(NEW.is_active, true) THEN 'active' ELSE 'inactive' END;
  v_initial_start := COALESCE(NEW.joined_at, NEW.created_at, v_now);

  -- A directory contact edit does not change an affiliation period.  Returning
  -- before the canonical person writer is also required for an inactive row:
  -- after deactivation the editor may no longer have management scope, while
  -- no identity validation is needed when person/profile links are unchanged.
  IF TG_OP = 'UPDATE'
     AND OLD.church_id IS NOT DISTINCT FROM NEW.church_id
     AND OLD.department_id IS NOT DISTINCT FROM NEW.department_id
     AND NULLIF(BTRIM(OLD.group_name), '') IS NOT DISTINCT FROM v_group_name
     AND COALESCE(NULLIF(BTRIM(OLD.role_in_group), ''), 'member')
         IS NOT DISTINCT FROM COALESCE(NULLIF(BTRIM(NEW.role_in_group), ''), 'member')
     AND OLD.is_active IS NOT DISTINCT FROM NEW.is_active
     AND OLD.person_id IS NOT DISTINCT FROM NEW.person_id
     AND OLD.profile_id IS NOT DISTINCT FROM NEW.profile_id
     AND OLD.joined_at IS NOT DISTINCT FROM NEW.joined_at
      AND OLD.left_at IS NOT DISTINCT FROM NEW.left_at
     AND NEW.person_id IS NOT NULL
  THEN
    RETURN NEW;
  END IF;

  -- Identity changes still go through the canonical validator.  Ordinary
  -- affiliation/lifecycle changes with an existing person keep the same
  -- canonical person without re-running a scope-sensitive identity write.
  IF TG_OP = 'UPDATE'
     AND NEW.church_id IS NOT DISTINCT FROM OLD.church_id
     AND NEW.person_id IS NOT DISTINCT FROM OLD.person_id
     AND NEW.profile_id IS NOT DISTINCT FROM OLD.profile_id
     AND NEW.person_id IS NOT NULL
  THEN
    v_person_id := NEW.person_id;
  ELSE
    v_person_id := public.phase2_upsert_person(
      NEW.church_id,
      NEW.person_id,
      NEW.profile_id,
      NEW.id,
      NEW.full_name,
      NEW.phone
    );
  END IF;
  IF v_person_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT g.id
  INTO v_group_id
  FROM public.groups AS g
  WHERE g.church_id = NEW.church_id
    AND g.department_id IS NOT DISTINCT FROM NEW.department_id
    AND g.name IS NOT DISTINCT FROM v_group_name
  ORDER BY g.is_active DESC NULLS LAST, g.created_at DESC NULLS LAST, g.id
  LIMIT 1;

  SELECT EXISTS (
    SELECT 1
    FROM public.memberships AS m
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.person_id = v_person_id
      AND m.church_id = NEW.church_id
  )
  INTO v_has_prior;

  -- Reuse only a currently valid active period for this exact directory,
  -- person, church, department, and group.  Ended/inactive rows are never
  -- reactivated, so their period and status remain audit history.
  SELECT m.id, m.starts_at
  INTO v_target_id, v_target_starts_at
  FROM public.memberships AS m
  WHERE m.legacy_member_directory_id = NEW.id
    AND m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.department_id IS NOT DISTINCT FROM NEW.department_id
    AND m.group_id IS NOT DISTINCT FROM v_group_id
    AND m.status = 'active'
    AND (m.ends_at IS NULL OR m.ends_at >= v_now)
  ORDER BY m.starts_at DESC, m.updated_at DESC, m.id
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    -- A directory can have stale active aliases from an earlier move.  End
    -- those periods without changing their original starts_at.
    UPDATE public.memberships AS m
    SET status = 'ended',
        ends_at = GREATEST(
          m.starts_at,
          LEAST(
            COALESCE(m.ends_at, NEW.left_at, v_now),
            COALESCE(NEW.left_at, v_now)
          )
        ),
        updated_at = v_now
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.person_id = v_person_id
      AND m.church_id = NEW.church_id
      AND m.id <> v_target_id
      AND m.status = 'active'
      AND NOT (
        m.department_id IS NOT DISTINCT FROM NEW.department_id
        AND m.group_id IS NOT DISTINCT FROM v_group_id
      );

    UPDATE public.memberships AS m
    SET role = v_role,
        status = v_status,
        ends_at = CASE
          WHEN v_status = 'active' THEN m.ends_at
          ELSE GREATEST(
            m.starts_at,
            LEAST(
              COALESCE(m.ends_at, NEW.left_at, v_now),
              COALESCE(NEW.left_at, v_now)
            )
          )
        END,
        updated_at = v_now
    WHERE m.id = v_target_id;

    RETURN NEW;
  END IF;

  -- A canonical membership may have been created before its directory
  -- projection (canonical_person_creation).  If it is active and detached
  -- from a directory, attach this directory while preserving its ID/start.
  SELECT m.id, m.starts_at
  INTO v_target_id, v_target_starts_at
  FROM public.memberships AS m
  WHERE m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.department_id IS NOT DISTINCT FROM NEW.department_id
    AND m.group_id IS NOT DISTINCT FROM v_group_id
    AND m.legacy_member_directory_id IS NULL
    AND m.status = 'active'
    AND (m.ends_at IS NULL OR m.ends_at >= v_now)
  ORDER BY m.starts_at DESC, m.updated_at DESC, m.id
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    UPDATE public.memberships AS m
    SET status = 'ended',
        ends_at = GREATEST(
          m.starts_at,
          LEAST(
            COALESCE(m.ends_at, NEW.left_at, v_now),
            COALESCE(NEW.left_at, v_now)
          )
        ),
        updated_at = v_now
    WHERE m.legacy_member_directory_id = NEW.id
      AND m.person_id = v_person_id
      AND m.church_id = NEW.church_id
      AND m.id <> v_target_id
      AND m.status = 'active'
      AND NOT (
        m.department_id IS NOT DISTINCT FROM NEW.department_id
        AND m.group_id IS NOT DISTINCT FROM v_group_id
      );

    UPDATE public.memberships AS m
    SET role = v_role,
        status = v_status,
        legacy_member_directory_id = NEW.id,
        ends_at = CASE
          WHEN v_status = 'active' THEN m.ends_at
          ELSE GREATEST(
            m.starts_at,
            LEAST(
              COALESCE(m.ends_at, NEW.left_at, v_now),
              COALESCE(NEW.left_at, v_now)
            )
          )
        END,
        updated_at = v_now
    WHERE m.id = v_target_id;

    RETURN NEW;
  END IF;

  -- Editing or linking a closed projection must not reopen an affiliation.
  -- Reactivation is an explicit inactive -> active transition or a new period.
  IF TG_OP = 'UPDATE' AND v_has_prior
     AND OLD.person_id IS NOT DISTINCT FROM NEW.person_id
     AND OLD.church_id IS NOT DISTINCT FROM NEW.church_id
     AND OLD.department_id IS NOT DISTINCT FROM NEW.department_id
     AND NULLIF(BTRIM(OLD.group_name), '') IS NOT DISTINCT FROM v_group_name
     AND OLD.is_active IS NOT DISTINCT FROM NEW.is_active THEN
    IF COALESCE(NULLIF(BTRIM(OLD.role_in_group), ''), 'member')
       IS DISTINCT FROM COALESCE(NULLIF(BTRIM(NEW.role_in_group), ''), 'member') THEN
      RAISE EXCEPTION USING ERRCODE = '23514',
        MESSAGE = 'A closed affiliation cannot change role. Restore or create an affiliation first.';
    END IF;
    RETURN NEW;
  END IF;

  -- Close an old active period for this directory, including a period whose
  -- group/department changed or whose previous end boundary has passed.  Do
  -- this before inserting a new period so unrelated memberships for the person
  -- cannot be mistaken for the directory's old period.
  UPDATE public.memberships AS m
  SET status = 'ended',
      ends_at = GREATEST(
        m.starts_at,
        LEAST(
          COALESCE(m.ends_at, NEW.left_at, v_now),
          COALESCE(NEW.left_at, v_now)
        )
      ),
      updated_at = v_now
  WHERE m.legacy_member_directory_id = NEW.id
    AND m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.status = 'active';

  -- The active person/group uniqueness indexes can contain another directory
  -- alias.  Close that competing active period before inserting the new one.
  UPDATE public.memberships AS m
  SET status = 'ended',
      ends_at = GREATEST(
        m.starts_at,
        LEAST(
          COALESCE(m.ends_at, NEW.left_at, v_now),
          COALESCE(NEW.left_at, v_now)
        )
      ),
      updated_at = v_now
  WHERE m.person_id = v_person_id
    AND m.church_id = NEW.church_id
    AND m.department_id IS NOT DISTINCT FROM NEW.department_id
    AND m.group_id IS NOT DISTINCT FROM v_group_id
    AND m.status = 'active';

  -- A prior period means this is a move or reactivation; start a fresh period
  -- at the transition time.  A first inactive row may retain its supplied
  -- joined_at, but its end must still satisfy memberships' period check.
  v_new_start := CASE
    WHEN v_has_prior THEN v_now
    WHEN v_status = 'inactive' THEN LEAST(v_initial_start, COALESCE(NEW.left_at, v_now))
    ELSE v_initial_start
  END;
  v_new_end := CASE
    WHEN v_status = 'active' THEN NULL
    ELSE GREATEST(v_new_start, COALESCE(NEW.left_at, v_now))
  END;

  INSERT INTO public.memberships (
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
  VALUES (
    v_person_id,
    NEW.church_id,
    NEW.department_id,
    v_group_id,
    v_role,
    v_status,
    v_new_start,
    v_new_end,
    NEW.id
  );

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.phase3_fill_attendance_person_snapshot()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_snapshot record;
  v_group_id uuid := coalesce(NEW.group_id, NEW.recorded_group_id);
begin
  if NEW.person_id is null then
    select *
    into v_snapshot
    from public.phase3_resolve_membership_snapshot(
      NULL::uuid,
      NEW.directory_member_id,
      v_group_id,
      null
    );
  else
    -- Writers now provide person_id/membership_id.  Resolve the membership
    -- canonically when a legacy client omitted only the membership snapshot.
    select m.person_id, m.id as membership_id, m.group_id, m.department_id
    into v_snapshot
    from public.memberships m
    where m.person_id = NEW.person_id
      and (NEW.membership_id is null or m.id = NEW.membership_id)
      and (v_group_id is null or m.group_id = v_group_id)
    order by
      case when NEW.membership_id is not null and m.id = NEW.membership_id then 0 else 1 end,
      case m.status when 'active' then 0 when 'inactive' then 1 else 2 end,
      m.updated_at desc nulls last,
      m.id
    limit 1;
  end if;

  if NEW.person_id is not null
     and v_snapshot.person_id is not null
     and NEW.person_id is distinct from v_snapshot.person_id then
    raise exception using
      errcode = '23514',
      message = 'attendance person and membership identity differ';
  end if;

  NEW.person_id := coalesce(NEW.person_id, v_snapshot.person_id);
  NEW.membership_id := coalesce(NEW.membership_id, v_snapshot.membership_id);
  NEW.recorded_group_id := coalesce(NEW.recorded_group_id, v_snapshot.group_id, NEW.group_id);
  NEW.recorded_department_id := coalesce(NEW.recorded_department_id, v_snapshot.department_id);

  return NEW;
end;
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

CREATE OR REPLACE FUNCTION public.prepare_account_erasure(p_request_id uuid, p_user_id uuid, p_session_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE req public.account_deletion_requests; account public.profiles; job private.account_erasure_jobs; person_ids uuid[];
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Erasure worker only.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM private.account_erasure_deployment WHERE ready) THEN RAISE EXCEPTION USING ERRCODE='55000',MESSAGE='Erasure worker installation is not ready.'; END IF;
 PERFORM 1 FROM auth.users WHERE id=p_user_id FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM public.service_policy_versions WHERE is_current AND publication_ready)
   AND NOT EXISTS(SELECT 1 FROM auth.users WHERE id=p_user_id AND raw_app_meta_data->>'groo_erasure_test'='true') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Draft erasure only accepts synthetic accounts.';
 END IF;
 SELECT * INTO req FROM public.account_deletion_requests WHERE id=p_request_id AND user_id=p_user_id FOR UPDATE;
 IF NOT FOUND OR req.status NOT IN ('requested','needs_handoff','processing') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Active own deletion request required.';
 END IF;
 -- A previous plan is not proof of current ownership. After an explicit
 -- service-side handoff, discard transferred objects before resuming deletion.
 UPDATE private.account_erasure_jobs saved
 SET storage_objects=(
  SELECT coalesce(jsonb_agg(planned.object),'[]'::jsonb)
  FROM jsonb_array_elements(saved.storage_objects) AS planned(object)
  WHERE EXISTS(SELECT 1 FROM storage.objects current_object
    WHERE current_object.bucket_id=planned.object->>'bucket_id'
      AND current_object.name=planned.object->>'name'
      AND (current_object.owner_id=p_user_id::text OR current_object.owner=p_user_id
        OR (current_object.bucket_id='avatars' AND current_object.owner_id IS NULL
          AND current_object.owner IS NULL AND starts_with(current_object.name,p_user_id::text||'_'))))
 ),updated_at=clock_timestamp()
 WHERE saved.request_id=p_request_id AND saved.phase='prepared';
 -- A service-role worker bypasses Storage RLS. Do not erase church media or
 -- another person's inquiry replies merely because the uploader has left office.
 -- Also inspect saved plans: ownership transfer cannot authorize an old plan.
 IF EXISTS(
  SELECT 1 FROM storage.objects object
  WHERE (object.owner_id=p_user_id::text OR object.owner=p_user_id
    OR EXISTS(SELECT 1 FROM private.account_erasure_jobs saved,
      jsonb_to_recordset(saved.storage_objects) AS planned(bucket_id text,name text)
      WHERE saved.request_id=p_request_id AND planned.bucket_id=object.bucket_id AND planned.name=object.name))
    AND (object.bucket_id NOT IN ('avatars','inquiry_images')
      OR (object.bucket_id='inquiry_images' AND split_part(object.name,'/',1)<>p_user_id::text))
 ) THEN
  UPDATE public.account_deletion_requests
  SET status=CASE WHEN EXISTS(SELECT 1 FROM private.account_erasure_jobs WHERE request_id=p_request_id)
    THEN 'processing' ELSE 'needs_handoff' END,updated_at=clock_timestamp()
  WHERE id=p_request_id;
  RETURN jsonb_build_object('phase','needs_handoff','request_id',p_request_id);
 END IF;
 SELECT * INTO job FROM private.account_erasure_jobs WHERE request_id=p_request_id;
 IF FOUND THEN
  UPDATE public.account_deletion_requests SET status='processing',updated_at=clock_timestamp() WHERE id=p_request_id;
  IF job.phase='prepared' THEN
   UPDATE private.account_erasure_jobs j SET storage_objects=(
    SELECT coalesce(jsonb_agg(DISTINCT object),'[]') FROM (
     SELECT value AS object FROM jsonb_array_elements(j.storage_objects)
     UNION SELECT jsonb_build_object('bucket_id',bucket_id,'name',name) FROM storage.objects
      WHERE owner_id=p_user_id::text OR owner=p_user_id OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'))
    ) pending
   ),updated_at=clock_timestamp() WHERE request_id=p_request_id RETURNING * INTO job;
  END IF;
  RETURN to_jsonb(job);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM auth.sessions WHERE id=p_session_id AND user_id=p_user_id AND created_at>now()-interval '15 minutes') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Recent sign-in required.';
 END IF;
 SELECT * INTO account FROM public.profiles WHERE id=p_user_id FOR UPDATE;
 IF coalesce(account.is_master,false) OR account.role::text IN ('admin','master') THEN
  UPDATE public.account_deletion_requests SET status='needs_handoff',updated_at=clock_timestamp() WHERE id=p_request_id;
  RETURN jsonb_build_object('phase','needs_handoff','request_id',p_request_id);
 END IF;
 SELECT array_agg(DISTINCT id) INTO person_ids FROM (
  SELECT id FROM public.people WHERE primary_profile_id=p_user_id
  UNION SELECT person_id FROM public.profiles WHERE id=p_user_id AND person_id IS NOT NULL
 ) ids;
 IF coalesce(cardinality(person_ids),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting person links require review before erasure.';
 END IF;
 job.person_id:=person_ids[1];
 IF job.person_id IS NOT NULL AND (
  EXISTS(SELECT 1 FROM public.profiles WHERE person_id=job.person_id AND id<>p_user_id)
  OR EXISTS(SELECT 1 FROM public.people WHERE id=job.person_id AND primary_profile_id IS NOT NULL AND primary_profile_id<>p_user_id)
 ) THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Another account is linked to this person; review required.'; END IF;
 SELECT coalesce(array_agg(DISTINCT m.legacy_member_directory_id) FILTER (WHERE m.legacy_member_directory_id IS NOT NULL), '{}'::uuid[]) INTO job.directory_ids FROM public.memberships m WHERE m.person_id=job.person_id;
 -- Refuse contradictory legacy snapshots instead of guessing ownership.
 IF EXISTS(SELECT 1 FROM public.prayer_entries WHERE (member_id=p_user_id OR directory_member_id=ANY(job.directory_ids)) AND person_id IS NOT NULL AND person_id IS DISTINCT FROM job.person_id)
 OR EXISTS(SELECT 1 FROM public.attendance WHERE directory_member_id=ANY(job.directory_ids) AND person_id IS NOT NULL AND person_id IS DISTINCT FROM job.person_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting record ownership requires review.';
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('bucket_id',bucket_id,'name',name)),'[]') INTO job.storage_objects
 FROM storage.objects WHERE owner_id=p_user_id::text OR owner=p_user_id
   OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'));
 INSERT INTO private.account_erasure_jobs(request_id,user_id,person_id,directory_ids,storage_objects)
 VALUES(p_request_id,p_user_id,job.person_id,job.directory_ids,job.storage_objects) RETURNING * INTO job;
 UPDATE public.account_deletion_requests SET status='processing',updated_at=clock_timestamp() WHERE id=p_request_id;
 RETURN to_jsonb(job);
END;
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

-- Keep the old IDs and their canonical snapshots inside the database only.
CREATE TABLE private.retired_membership_legacy_group_member_id_backup (
  membership_id uuid PRIMARY KEY,
  legacy_group_member_id uuid NOT NULL,
  captured_at timestamp with time zone NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO private.retired_membership_legacy_group_member_id_backup (
  membership_id, legacy_group_member_id
)
SELECT m.id, m.legacy_group_member_id
FROM public.memberships m
WHERE m.legacy_group_member_id IS NOT NULL;

CREATE UNIQUE INDEX retired_membership_legacy_group_member_id_backup_old_id_idx
  ON private.retired_membership_legacy_group_member_id_backup (legacy_group_member_id);

CREATE TABLE private.retired_attendance_group_member_id_backup (
  attendance_id uuid PRIMARY KEY,
  group_member_id uuid NOT NULL,
  person_id uuid,
  membership_id uuid,
  directory_member_id uuid,
  recorded_group_id uuid,
  recorded_department_id uuid,
  captured_at timestamp with time zone NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO private.retired_attendance_group_member_id_backup (
  attendance_id,
  group_member_id,
  person_id,
  membership_id,
  directory_member_id,
  recorded_group_id,
  recorded_department_id
)
SELECT
  a.id,
  a.group_member_id,
  a.person_id,
  a.membership_id,
  a.directory_member_id,
  a.recorded_group_id,
  a.recorded_department_id
FROM public.attendance a
WHERE a.group_member_id IS NOT NULL;

CREATE INDEX retired_attendance_group_member_id_backup_old_id_idx
  ON private.retired_attendance_group_member_id_backup (group_member_id);

ALTER TABLE private.retired_membership_legacy_group_member_id_backup ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.retired_attendance_group_member_id_backup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE
  private.retired_membership_legacy_group_member_id_backup,
  private.retired_attendance_group_member_id_backup
FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.retired_membership_legacy_group_member_id_backup IS
  'Rollback-only mapping for retired memberships. No client access.';
COMMENT ON TABLE private.retired_attendance_group_member_id_backup IS
  'Rollback-only mapping for retired attendance rows. No client access.';

DROP TRIGGER IF EXISTS phase3_attendance_person_snapshot ON public.attendance;
DROP INDEX IF EXISTS public.idx_memberships_directory_only_unique;
ALTER TABLE public.memberships
  DROP CONSTRAINT IF EXISTS memberships_legacy_group_member_id_key;
ALTER TABLE public.memberships
  DROP COLUMN legacy_group_member_id;
ALTER TABLE public.attendance
  DROP COLUMN group_member_id;

CREATE INDEX idx_memberships_directory_id_lookup
  ON public.memberships (legacy_member_directory_id)
  WHERE legacy_member_directory_id IS NOT NULL;

CREATE TRIGGER phase3_attendance_person_snapshot
BEFORE INSERT OR UPDATE OF
  directory_member_id,
  group_id,
  person_id,
  membership_id,
  recorded_group_id,
  recorded_department_id
ON public.attendance
FOR EACH ROW
EXECUTE FUNCTION public.phase3_fill_attendance_person_snapshot();

DO $verify$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('public', 'private')
      AND p.prokind = 'f'
      AND p.prosrc ~* '(legacy_group_member_id|group_member_id)'
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'A live function still references a retired identifier.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    WHERE c.oid = 'public.attendance'::regclass
      AND NOT t.tgisinternal
      AND pg_get_triggerdef(t.oid) ~* 'group_member_id'
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'An attendance trigger still references group_member_id.';
  END IF;
END
$verify$;

COMMIT;
