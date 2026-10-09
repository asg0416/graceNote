-- Restores exact DEV directory table and legacy functions from private backup.

BEGIN;

SET LOCAL check_function_bodies = off;

CREATE TABLE public.member_directory (
  "id" uuid DEFAULT gen_random_uuid() NOT NULL,
  "church_id" uuid,
  "department_id" uuid,
  "full_name" text NOT NULL,
  "phone" text,
  "group_name" text,
  "role_in_group" text DEFAULT 'member'::text,
  "family_name" text,
  "spouse_name" text,
  "children_info" text,
  "is_linked" boolean DEFAULT false,
  "created_at" timestamp with time zone DEFAULT now(),
  "notes" text,
  "profile_id" uuid,
  "birth_date" date,
  "wedding_anniversary" date,
  "is_active" boolean DEFAULT true,
  "avatar_url" text,
  "joined_at" timestamp with time zone DEFAULT now(),
  "left_at" timestamp with time zone,
  "person_id" uuid
);

INSERT INTO public.member_directory SELECT * FROM private.retired_member_directory_20260909;

ALTER TABLE public.member_directory ADD CONSTRAINT "member_directory_church_id_fkey" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE;

ALTER TABLE public.member_directory ADD CONSTRAINT "member_directory_department_id_fkey" FOREIGN KEY (department_id, church_id) REFERENCES departments(id, church_id) ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.member_directory ADD CONSTRAINT "member_directory_person_id_fkey" FOREIGN KEY (person_id) REFERENCES people(id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.member_directory ADD CONSTRAINT "member_directory_pkey" PRIMARY KEY (id);

ALTER TABLE public.member_directory ADD CONSTRAINT "member_directory_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE SET NULL;

ALTER TABLE public.member_directory ADD CONSTRAINT "member_directory_unique_assignment" UNIQUE (church_id, department_id, group_name, person_id);

CREATE INDEX idx_member_directory_church_id ON public.member_directory USING btree (church_id);

CREATE INDEX idx_member_directory_department_id ON public.member_directory USING btree (department_id);

CREATE INDEX idx_member_directory_group_name ON public.member_directory USING btree (group_name);

CREATE INDEX idx_member_directory_is_active ON public.member_directory USING btree (is_active);

CREATE OR REPLACE FUNCTION public.ensure_member_directory_profile_same_church()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
    v_profile_church_id uuid;
begin
    if NEW.profile_id is null then
        return NEW;
    end if;

    select church_id into v_profile_church_id
    from public.profiles
    where id = NEW.profile_id;

    if v_profile_church_id is null then
        raise exception 'Linked profile % does not exist.', NEW.profile_id;
    end if;

    if v_profile_church_id <> NEW.church_id then
        raise exception 'Linked profile belongs to another church.';
    end if;

    return NEW;
end;
$function$;


ALTER FUNCTION public.ensure_member_directory_profile_same_church() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.ensure_member_directory_profile_same_church() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.ensure_member_directory_profile_same_church() TO "postgres";

GRANT EXECUTE ON FUNCTION public.ensure_member_directory_profile_same_church() TO "service_role";

CREATE OR REPLACE FUNCTION public.guard_directory_account_person_link()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF NEW.profile_id IS NOT NULL AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=NEW.profile_id AND p.person_id IS DISTINCT FROM NEW.person_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Use the explicit account linking workflow.';
 END IF;
 RETURN NEW;
END;
$function$;


ALTER FUNCTION public.guard_directory_account_person_link() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.guard_directory_account_person_link() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.guard_directory_account_person_link() TO "postgres";

GRANT EXECUTE ON FUNCTION public.guard_directory_account_person_link() TO "service_role";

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


ALTER FUNCTION public.guard_directory_person_boundary() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.guard_directory_person_boundary() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.guard_directory_person_boundary() TO "postgres";

GRANT EXECUTE ON FUNCTION public.guard_directory_person_boundary() TO "service_role";

CREATE OR REPLACE FUNCTION public.handle_member_directory_unlinking()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
  -- profile_id가 NULL로 변하면 is_linked도 false로 변경
  IF NEW.profile_id IS NULL THEN
    NEW.is_linked := false;
  END IF;
  RETURN NEW;
END;
$function$;


ALTER FUNCTION public.handle_member_directory_unlinking() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.handle_member_directory_unlinking() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.handle_member_directory_unlinking() TO PUBLIC;

GRANT EXECUTE ON FUNCTION public.handle_member_directory_unlinking() TO "postgres";

GRANT EXECUTE ON FUNCTION public.handle_member_directory_unlinking() TO "anon";

GRANT EXECUTE ON FUNCTION public.handle_member_directory_unlinking() TO "authenticated";

GRANT EXECUTE ON FUNCTION public.handle_member_directory_unlinking() TO "service_role";

CREATE OR REPLACE FUNCTION public.handle_member_person_id_assignment()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.person_id IS NULL THEN
    IF NEW.profile_id IS NOT NULL THEN
      SELECT p.person_id INTO NEW.person_id FROM public.profiles p
        WHERE p.id=NEW.profile_id AND p.church_id=NEW.church_id;
    END IF;
    NEW.person_id := coalesce(NEW.person_id,gen_random_uuid());
  END IF;
  RETURN NEW;
END;
$function$;


ALTER FUNCTION public.handle_member_person_id_assignment() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.handle_member_person_id_assignment() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.handle_member_person_id_assignment() TO "postgres";

GRANT EXECUTE ON FUNCTION public.handle_member_person_id_assignment() TO "service_role";

CREATE OR REPLACE FUNCTION public.link_member_account(p_member_directory_id uuid, p_profile_id uuid)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE directory public.member_directory; account public.profiles; old_person uuid; target public.people;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 SELECT * INTO account FROM public.profiles WHERE id=p_profile_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account not found.'; END IF;
 SELECT * INTO directory FROM public.member_directory WHERE id=p_member_directory_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Directory not found.'; END IF;
 IF NOT coalesce(public.can_manage_department(directory.church_id,NULL),false) AND NOT coalesce(public.check_is_master(),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Approved church administrator required.';
 END IF;
 IF account.church_id IS DISTINCT FROM directory.church_id OR directory.person_id IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account and directory church must match.';
 END IF;
 IF directory.profile_id IS NOT NULL AND directory.profile_id<>account.id THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Directory already belongs to another account.';
 END IF;
 SELECT * INTO target FROM public.people WHERE id=directory.person_id FOR UPDATE;
 IF NOT FOUND OR (target.primary_profile_id IS NOT NULL AND target.primary_profile_id<>account.id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person already belongs to another account or is missing.';
 END IF;
 IF account.person_id IS DISTINCT FROM directory.person_id THEN
  IF public.phase2_normalize_phone(account.phone) IS NULL
    OR public.phase2_normalize_phone(account.phone) IS DISTINCT FROM target.normalized_phone
    OR btrim(account.full_name) IS DISTINCT FROM btrim(target.display_name) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Confirm the same name and verified account phone before linking.';
  END IF;
  IF EXISTS(SELECT 1 FROM public.memberships WHERE person_id=directory.person_id AND church_id<>directory.church_id)
    AND NOT coalesce(private.can_claim_verified_person(directory.person_id,account.id,account.full_name,account.phone),false) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Verified ownership required for cross-church history.';
  END IF;
  old_person:=account.person_id;
  PERFORM 1 FROM public.people WHERE id=old_person FOR UPDATE;
  IF private.profile_person_has_history(old_person,account.id,account.church_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account already has person history; an explicit reviewed merge is required.';
  END IF;
  -- Release only the verified empty placeholder before assigning the same account.
  -- The transaction restores this link if any subsequent write fails.
  UPDATE public.people SET primary_profile_id=NULL
  WHERE id=old_person AND primary_profile_id=account.id;
  UPDATE public.profiles SET person_id=directory.person_id WHERE id=account.id;
  -- Profile sync moves its own detail and identifiers, then links this person's directory rows.
  IF old_person IS NOT NULL THEN DELETE FROM public.people WHERE id=old_person; END IF;
 END IF;
 UPDATE public.member_directory SET profile_id=account.id,is_linked=true WHERE id=directory.id;
 SELECT * INTO directory FROM public.member_directory WHERE id=directory.id;
 RETURN directory;
END;
$function$;


ALTER FUNCTION public.link_member_account(uuid,uuid) OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.link_member_account(uuid,uuid) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.link_member_account(uuid,uuid) TO "postgres";

GRANT EXECUTE ON FUNCTION public.link_member_account(uuid,uuid) TO "authenticated";

GRANT EXECUTE ON FUNCTION public.link_member_account(uuid,uuid) TO "service_role";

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


ALTER FUNCTION public.move_member_directory_to_group_unchecked(uuid,uuid,uuid,date) OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.move_member_directory_to_group_unchecked(uuid,uuid,uuid,date) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.move_member_directory_to_group_unchecked(uuid,uuid,uuid,date) TO "postgres";

GRANT EXECUTE ON FUNCTION public.move_member_directory_to_group_unchecked(uuid,uuid,uuid,date) TO "service_role";

CREATE OR REPLACE FUNCTION public.move_member_directory_to_group(p_member_directory_id uuid, p_source_group_id uuid, p_target_group_id uuid, p_effective_week_date date)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_member public.member_directory%rowtype;
  v_target_group public.groups%rowtype;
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

  if not (
    coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(v_member.church_id, v_member.department_id)
  ) then
    raise exception 'not allowed to move member directory group.';
  end if;

  return public.move_member_directory_to_group_unchecked(
    p_member_directory_id,
    p_source_group_id,
    p_target_group_id,
    p_effective_week_date
  );
end;
$function$;


ALTER FUNCTION public.move_member_directory_to_group(uuid,uuid,uuid,date) OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.move_member_directory_to_group(uuid,uuid,uuid,date) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.move_member_directory_to_group(uuid,uuid,uuid,date) TO "postgres";

GRANT EXECUTE ON FUNCTION public.move_member_directory_to_group(uuid,uuid,uuid,date) TO "authenticated";

GRANT EXECUTE ON FUNCTION public.move_member_directory_to_group(uuid,uuid,uuid,date) TO "service_role";

CREATE OR REPLACE FUNCTION public.phase2_end_memberships_on_member_directory_delete()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  UPDATE public.memberships
  SET status = 'ended',
      ends_at = COALESCE(ends_at, now()),
      updated_at = now()
  WHERE legacy_member_directory_id = OLD.id
    AND status = 'active';

RETURN OLD;
END;
$function$;


ALTER FUNCTION public.phase2_end_memberships_on_member_directory_delete() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.phase2_end_memberships_on_member_directory_delete() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.phase2_end_memberships_on_member_directory_delete() TO "postgres";

GRANT EXECUTE ON FUNCTION public.phase2_end_memberships_on_member_directory_delete() TO "service_role";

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


ALTER FUNCTION public.phase2_sync_member_directory() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.phase2_sync_member_directory() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.phase2_sync_member_directory() TO "postgres";

GRANT EXECUTE ON FUNCTION public.phase2_sync_member_directory() TO "service_role";

CREATE OR REPLACE FUNCTION public.release_inactive_member_directory_assignment()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if NEW.is_active = false then
    NEW.group_name := null;
    NEW.left_at := coalesce(NEW.left_at, now());
  end if;

  return NEW;
end;
$function$;


ALTER FUNCTION public.release_inactive_member_directory_assignment() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.release_inactive_member_directory_assignment() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.release_inactive_member_directory_assignment() TO "postgres";

GRANT EXECUTE ON FUNCTION public.release_inactive_member_directory_assignment() TO "service_role";

CREATE OR REPLACE FUNCTION public.rename_member_directory_group_assignments(p_church_id uuid, p_department_id uuid, p_old_group_name text, p_new_group_name text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE changed integer; actual_name text;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' AND (
  auth.uid() IS NULL OR NOT (coalesce(public.check_is_master(),false) OR coalesce(public.can_manage_department(p_church_id, p_department_id),false))
 ) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Approved church administrator required.'; END IF;
 IF p_church_id IS NULL OR p_department_id IS NULL OR NOT EXISTS(
  SELECT 1 FROM public.departments WHERE id=p_department_id AND church_id=p_church_id
 ) OR nullif(btrim(p_old_group_name),'') IS NULL OR nullif(btrim(p_new_group_name),'') IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Valid church, department and group names required.';
 END IF;
 SELECT name INTO actual_name FROM public.groups WHERE church_id=p_church_id AND department_id=p_department_id AND btrim(name)=btrim(p_new_group_name);
 IF actual_name IS NULL OR EXISTS(SELECT 1 FROM public.groups WHERE church_id=p_church_id AND department_id=p_department_id AND btrim(name)=btrim(p_old_group_name) AND btrim(name)<>btrim(p_new_group_name)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Rename the group record before synchronizing its projection.';
 END IF;
 UPDATE public.member_directory SET group_name=actual_name
 WHERE church_id=p_church_id AND department_id=p_department_id
  AND btrim(group_name)=btrim(p_old_group_name) AND is_active IS NOT FALSE;
 GET DIAGNOSTICS changed=ROW_COUNT;
 RETURN changed;
END $function$;


ALTER FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text) OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text) TO "postgres";

GRANT EXECUTE ON FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text) TO "authenticated";

GRANT EXECUTE ON FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text) TO "service_role";

CREATE OR REPLACE FUNCTION public.set_member_directory_active_status(p_member_directory_id uuid, p_is_active boolean)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_existing public.member_directory%rowtype;
  v_saved public.member_directory%rowtype;
begin
  if p_member_directory_id is null then
    raise exception 'member_directory_id is required.';
  end if;

  select *
  into v_existing
  from public.member_directory
  where id = p_member_directory_id
  for update;

  if not found then
    raise exception 'Member directory row % does not exist.', p_member_directory_id;
  end if;

  if coalesce(auth.role(), '') <> 'service_role' and not (
    auth.uid() is not null and (
      coalesce(public.check_is_master(), false)
      or coalesce(public.can_manage_department(v_existing.church_id,v_existing.department_id), false)
      or coalesce(public.check_group_leader_permission(v_existing.church_id,v_existing.department_id,v_existing.group_name), false)
    )
  ) then raise exception using errcode='42501',message='Member management permission required.'; end if;

  update public.member_directory
  set
    is_active = coalesce(p_is_active, true),
    left_at = case
      when coalesce(p_is_active, true) then null
      else coalesce(left_at, now())
    end
  where id = p_member_directory_id
  returning * into v_saved;

  return v_saved;
end;
$function$;


ALTER FUNCTION public.set_member_directory_active_status(uuid,boolean) OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.set_member_directory_active_status(uuid,boolean) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.set_member_directory_active_status(uuid,boolean) TO "postgres";

GRANT EXECUTE ON FUNCTION public.set_member_directory_active_status(uuid,boolean) TO "authenticated";

GRANT EXECUTE ON FUNCTION public.set_member_directory_active_status(uuid,boolean) TO "service_role";

CREATE OR REPLACE FUNCTION public.sync_active_member_directory_to_current_season_assignment()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_current_week date;
  v_group_id uuid;
  v_membership_id uuid;
  v_next_sort_order integer;
  v_season public.regrouping_seasons%rowtype;
  v_plan_group public.regrouping_plan_groups%rowtype;
  v_target_assignment public.regrouping_plan_assignments%rowtype;
begin
  if new.is_active is not true
     or new.person_id is null
     or nullif(btrim(new.group_name), '') is null then
    return new;
  end if;

  v_current_week := public.phase3_week_start(
    (now() at time zone 'Asia/Seoul')::date
  );

  select g.id
  into v_group_id
  from public.groups g
  where g.church_id = new.church_id
    and g.department_id = new.department_id
    and g.name = new.group_name
    and g.is_active = true
    and (
      g.active_from is null
      or public.phase3_week_start(g.active_from) <= v_current_week
    )
    and (
      g.ended_at is null
      or (g.ended_at at time zone 'Asia/Seoul')::date >= v_current_week
    )
  order by g.created_at desc nulls last, g.id
  limit 1;

  if v_group_id is null then
    return new;
  end if;

  select rs.*
  into v_season
  from public.regrouping_seasons rs
  where rs.church_id = new.church_id
    and rs.department_id = new.department_id
    and rs.status = 'applied'
    and rs.effective_week_date <= v_current_week
    and (rs.end_week_date is null or rs.end_week_date >= v_current_week)
  order by rs.effective_week_date desc, rs.applied_at desc nulls last, rs.id
  limit 1
  for update;

  if v_season.id is null then
    return new;
  end if;

  -- Follow the same exact-id then name fallback used by the app roster read.
  -- Serialise additions to the same plan group so sort_order remains stable.
  select rpg.*
  into v_plan_group
  from public.regrouping_plan_groups rpg
  where rpg.season_id = v_season.id
    and (
      rpg.source_group_id = v_group_id
      or (
        rpg.source_group_id is null
        and rpg.name = new.group_name
      )
    )
  order by
    case when rpg.source_group_id = v_group_id then 0 else 1 end,
    rpg.sort_order,
    rpg.name,
    rpg.id
  limit 1
  for update;

  if v_plan_group.id is null then
    return new;
  end if;

  if coalesce(v_plan_group.plan_status, 'active') <> 'active'
     or coalesce(
       v_plan_group.starts_week_date,
       v_season.effective_week_date
     ) > v_current_week
     or (
       coalesce(v_plan_group.ends_week_date, v_season.end_week_date) is not null
       and coalesce(
         v_plan_group.ends_week_date,
         v_season.end_week_date
       ) < v_current_week
     ) then
    raise exception 'The current season plan group is not active for week %.',
      v_current_week;
  end if;

  select m.id
  into v_membership_id
  from public.memberships m
  where m.church_id = new.church_id
    and m.department_id = new.department_id
    and m.person_id = new.person_id
    and m.group_id = v_group_id
    and m.status = 'active'
    and m.starts_at < ((v_current_week + 7)::timestamp at time zone 'Asia/Seoul')
    and (m.ends_at is null or m.ends_at >= (v_current_week::timestamp at time zone 'Asia/Seoul'))
  order by
    case when m.legacy_member_directory_id = new.id then 0 else 1 end,
    m.updated_at desc nulls last,
    m.created_at desc nulls last,
    m.id
  limit 1;

  if v_membership_id is null then
    raise exception 'The active membership was not created before season assignment sync.';
  end if;

  -- The same person can intentionally have additional memberships in other
  -- groups. Only deduplicate the exact target plan group.
  select rpa.*
  into v_target_assignment
  from public.regrouping_plan_assignments rpa
  where rpa.season_id = v_season.id
    and rpa.plan_group_id = v_plan_group.id
    and rpa.person_id = new.person_id
  limit 1
  for update;

  if v_target_assignment.id is not null then
    if coalesce(v_target_assignment.change_type, '') <> 'removed'
       and v_target_assignment.starts_week_date <= v_current_week
       and (
         v_target_assignment.ends_week_date is null
         or v_target_assignment.ends_week_date >= v_current_week
       ) then
      update public.regrouping_plan_assignments
      set role_in_group = case
            when new.role_in_group = 'leader' then 'leader'
            else 'member'
          end,
          source_membership_id = v_membership_id,
          source_member_directory_id = new.id,
          updated_at = now()
      where id = v_target_assignment.id;

      return new;
    end if;

    raise exception
      'A previous assignment period already exists for this person and plan group.';
  end if;

  select coalesce(max(rpa.sort_order), -1) + 1
  into v_next_sort_order
  from public.regrouping_plan_assignments rpa
  where rpa.season_id = v_season.id
    and rpa.plan_group_id = v_plan_group.id;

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
    v_season.id,
    v_plan_group.id,
    new.person_id,
    case when new.role_in_group = 'leader' then 'leader' else 'member' end,
    v_next_sort_order,
    'added',
    null,
    '추가 소속',
    v_membership_id,
    new.id,
    v_current_week,
    least(v_plan_group.ends_week_date, v_season.end_week_date)
  )
  on conflict (season_id, plan_group_id, person_id)
    where plan_group_id is not null
  do nothing;

  return new;
end;
$function$;


ALTER FUNCTION public.sync_active_member_directory_to_current_season_assignment() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.sync_active_member_directory_to_current_season_assignment() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.sync_active_member_directory_to_current_season_assignment() TO "postgres";

CREATE OR REPLACE FUNCTION public.sync_directory_account_by_person()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_profile_id uuid; v_count integer;
BEGIN
  IF NEW.profile_id IS NOT NULL OR NEW.person_id IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND OLD.profile_id IS NOT NULL THEN RETURN NEW; END IF;
  SELECT count(*), (array_agg(p.id))[1] INTO v_count, v_profile_id
    FROM public.profiles p
    WHERE p.person_id = NEW.person_id AND p.church_id = NEW.church_id;
  IF v_count > 1 THEN
    RAISE EXCEPTION USING ERRCODE='23514', MESSAGE='Person has conflicting account links.';
  END IF;
  IF v_count = 1 AND EXISTS (
    SELECT 1 FROM public.people pe WHERE pe.id=NEW.person_id
      AND (pe.primary_profile_id = v_profile_id
        OR private.can_claim_verified_person(pe.id, v_profile_id, NEW.full_name, NEW.phone))
  ) THEN
    NEW.profile_id := v_profile_id;
    NEW.is_linked := true;
  END IF;
  RETURN NEW;
END;
$function$;


ALTER FUNCTION public.sync_directory_account_by_person() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.sync_directory_account_by_person() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.sync_directory_account_by_person() TO "postgres";

GRANT EXECUTE ON FUNCTION public.sync_directory_account_by_person() TO "service_role";

CREATE OR REPLACE FUNCTION public.sync_member_linkage_to_others()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
    IF pg_trigger_depth() > 1 THEN
        RETURN NEW;
    END IF;

    IF NEW.profile_id IS NOT NULL AND NEW.person_id IS NOT NULL THEN
        UPDATE public.member_directory
        SET profile_id = NEW.profile_id,
            is_linked = true
        WHERE person_id = NEW.person_id
          AND church_id = NEW.church_id
          AND is_active IS NOT FALSE
          AND (profile_id IS NULL OR profile_id != NEW.profile_id);
    END IF;

    RETURN NEW;
END;
$function$;


ALTER FUNCTION public.sync_member_linkage_to_others() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.sync_member_linkage_to_others() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.sync_member_linkage_to_others() TO PUBLIC;

GRANT EXECUTE ON FUNCTION public.sync_member_linkage_to_others() TO "postgres";

GRANT EXECUTE ON FUNCTION public.sync_member_linkage_to_others() TO "anon";

GRANT EXECUTE ON FUNCTION public.sync_member_linkage_to_others() TO "authenticated";

GRANT EXECUTE ON FUNCTION public.sync_member_linkage_to_others() TO "service_role";

CREATE OR REPLACE FUNCTION public.sync_person_data()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if pg_trigger_depth() > 1 then
    return new;
  end if;

  update public.member_directory
  set
    full_name = new.full_name,
    phone = new.phone,
    birth_date = new.birth_date,
    wedding_anniversary = new.wedding_anniversary,
    avatar_url = new.avatar_url,
    profile_id = new.profile_id,
    is_linked = new.is_linked
  where person_id = new.person_id
    and church_id = new.church_id
    and id <> new.id;

  -- Department-owned details must never propagate into another department
  -- or into the login profile's unrelated personal fields.
  update public.member_directory
  set family_name = new.family_name,
      spouse_name = new.spouse_name,
      children_info = new.children_info,
      notes = new.notes
  where person_id = new.person_id
    and church_id = new.church_id
    and department_id is not distinct from new.department_id
    and id <> new.id;

  if new.profile_id is not null then
    update public.profiles p
    set
      full_name = new.full_name,
      avatar_url = new.avatar_url,
      wedding_anniversary = new.wedding_anniversary
    where p.id = new.profile_id;
  end if;

  return new;
end;
$function$;


ALTER FUNCTION public.sync_person_data() OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.sync_person_data() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.sync_person_data() TO "postgres";

GRANT EXECUTE ON FUNCTION public.sync_person_data() TO "service_role";

CREATE OR REPLACE FUNCTION public.transfer_person_to_church(p_person_id uuid, p_destination_church_id uuid, p_destination_department_id uuid, p_destination_group_id uuid DEFAULT NULL::uuid, p_reason text DEFAULT NULL::text)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_person public.people%rowtype;
 v_profile public.profiles%rowtype;
 v_source uuid;
 v_source_churches uuid[];
 v_group_name text;
 v_prior_memberships jsonb;
 v_result public.member_directory;
 v_now timestamptz:=now();
 v_week date:=(now() AT TIME ZONE 'Asia/Seoul')::date-extract(dow FROM now() AT TIME ZONE 'Asia/Seoul')::integer;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' AND NOT coalesce(public.check_is_master(),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Only the platform administrator can transfer a person between churches.';
 END IF;
 IF nullif(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A transfer reason is required'; END IF;
 SELECT * INTO v_person FROM public.people WHERE id=p_person_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Person not found'; END IF;
 -- The person's church_id is a nullable compatibility cache, not the source
 -- of affiliation truth. Require current periods and explicit projections to
 -- agree; never guess from names, phone numbers or the cached church.
 SELECT array_agg(DISTINCT source.church_id) INTO v_source_churches FROM (
  SELECT m.church_id FROM public.memberships m WHERE m.person_id=p_person_id
   AND m.starts_at<=v_now AND (m.ends_at IS NULL OR m.ends_at>v_now)
   AND m.status IN ('active','inactive')
  UNION
  SELECT d.church_id FROM public.member_directory d WHERE d.person_id=p_person_id
   AND d.is_active IS NOT FALSE
  UNION
  SELECT p.church_id FROM public.profiles p WHERE (p.person_id=p_person_id OR p.id=v_person.primary_profile_id)
   AND p.church_id IS NOT NULL
 ) source WHERE source.church_id IS NOT NULL;
 IF coalesce(cardinality(v_source_churches),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Resolve conflicting current church affiliations before transferring';
 END IF;
 v_source:=v_source_churches[1];
 IF v_source=p_destination_church_id THEN RAISE EXCEPTION 'The person already belongs to the destination church'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.departments WHERE id=p_destination_department_id AND church_id=p_destination_church_id AND is_active IS NOT FALSE) THEN
  RAISE EXCEPTION 'Destination department is not active in the destination church';
 END IF;
 IF p_destination_group_id IS NOT NULL THEN
  SELECT name INTO v_group_name FROM public.groups WHERE id=p_destination_group_id
   AND church_id=p_destination_church_id AND department_id=p_destination_department_id AND is_active IS NOT FALSE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Destination group is not active in the destination department'; END IF;
 END IF;
 IF (SELECT count(*) FROM public.profiles WHERE person_id=p_person_id OR id=v_person.primary_profile_id)>1 THEN RAISE EXCEPTION 'Resolve multiple linked accounts before transferring'; END IF;
 SELECT * INTO v_profile FROM public.profiles WHERE person_id=p_person_id OR id=v_person.primary_profile_id FOR UPDATE;
 IF FOUND AND v_profile.person_id IS NOT NULL AND v_profile.person_id<>p_person_id THEN
  RAISE EXCEPTION 'Conflicting canonical account link';
 END IF;
 IF FOUND AND (v_profile.is_master OR v_profile.admin_status='approved') THEN
  RAISE EXCEPTION 'Revoke church administrator authority before transferring this account';
 END IF;
 IF EXISTS(SELECT 1 FROM public.regrouping_plan_assignments a JOIN public.regrouping_seasons s ON s.id=a.season_id
   WHERE a.person_id=p_person_id AND s.church_id=v_source AND coalesce(a.starts_week_date,s.effective_week_date)>v_week) THEN
  RAISE EXCEPTION 'Remove future source-church season assignments before transferring';
 END IF;
 -- Lock the affected legacy projections while canonical history is transitioned.
 PERFORM 1 FROM public.member_directory WHERE person_id=p_person_id FOR UPDATE;
 PERFORM 1 FROM public.memberships WHERE person_id=p_person_id FOR UPDATE;
 SELECT coalesce(jsonb_agg(to_jsonb(m)),'[]'::jsonb) INTO v_prior_memberships
 FROM public.memberships m WHERE m.person_id=p_person_id;
 -- Existing projection guards still read this cache. Derive it from the
 -- validated source before touching legacy rows, within the same transaction.
 UPDATE public.people SET church_id=v_source WHERE id=p_person_id
  AND church_id IS DISTINCT FROM v_source;
 UPDATE public.member_directory SET is_active=false,left_at=coalesce(left_at,v_now),profile_id=NULL,is_linked=false
 WHERE person_id=p_person_id AND church_id=v_source;

 -- Legacy projection triggers may have created an inactive directory-only row.
 -- Drop only rows created during this transition, then restore original historical fields.
 DELETE FROM public.memberships m WHERE m.person_id=p_person_id
 AND NOT EXISTS(SELECT 1 FROM jsonb_populate_recordset(NULL::public.memberships,v_prior_memberships) old WHERE old.id=m.id);
 UPDATE public.memberships m SET
  status=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN 'ended' ELSE old.status END,
  starts_at=old.starts_at,
  ends_at=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN greatest(old.starts_at,v_now) ELSE old.ends_at END,
  group_id=old.group_id,department_id=old.department_id,role=old.role,
  legacy_member_directory_id=old.legacy_member_directory_id,
  updated_at=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN v_now ELSE old.updated_at END
 FROM jsonb_populate_recordset(NULL::public.memberships,v_prior_memberships) old WHERE m.id=old.id;
 UPDATE public.regrouping_plan_assignments a SET ends_week_date=v_week,updated_at=v_now
 FROM public.regrouping_seasons s WHERE s.id=a.season_id AND a.person_id=p_person_id AND s.church_id=v_source
 AND coalesce(a.starts_week_date,s.effective_week_date)<=v_week AND (a.ends_week_date IS NULL OR a.ends_week_date>v_week);
 UPDATE public.people SET church_id=p_destination_church_id,updated_at=v_now WHERE id=p_person_id;
 IF v_profile.id IS NOT NULL THEN
  UPDATE public.profiles SET person_id=p_person_id,church_id=p_destination_church_id,department_id=p_destination_department_id,
   role='member',admin_status=NULL,family_id=NULL,spouse_id=NULL,notes=NULL,children_info=NULL,wedding_anniversary=NULL
  WHERE id=v_profile.id;
 END IF;
 -- A transfer always starts a new period. The general upsert may reuse an old
 -- directory projection when returning to the same church/group, reopening its
 -- ended membership through compatibility triggers and destroying the gap.
 INSERT INTO public.member_directory(
  church_id,department_id,full_name,phone,group_name,role_in_group,
  profile_id,person_id,is_linked,is_active,joined_at,left_at)
 VALUES(p_destination_church_id,p_destination_department_id,
  v_person.display_name,v_person.normalized_phone,v_group_name,'member',
  v_profile.id,p_person_id,v_profile.id IS NOT NULL,true,v_now,NULL)
 RETURNING * INTO v_result;
 INSERT INTO private.person_church_transfer_events(person_id,from_church_id,to_church_id,actor_id,reason)
 VALUES(p_person_id,v_source,p_destination_church_id,auth.uid(),btrim(p_reason));
 RETURN v_result;
END;
$function$;


ALTER FUNCTION public.transfer_person_to_church(uuid,uuid,uuid,uuid,text) OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.transfer_person_to_church(uuid,uuid,uuid,uuid,text) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.transfer_person_to_church(uuid,uuid,uuid,uuid,text) TO "postgres";

GRANT EXECUTE ON FUNCTION public.transfer_person_to_church(uuid,uuid,uuid,uuid,text) TO "authenticated";

GRANT EXECUTE ON FUNCTION public.transfer_person_to_church(uuid,uuid,uuid,uuid,text) TO "service_role";

CREATE OR REPLACE FUNCTION public.upsert_member_person_membership(p_member_directory_id uuid DEFAULT NULL::uuid, p_church_id uuid DEFAULT NULL::uuid, p_department_id uuid DEFAULT NULL::uuid, p_full_name text DEFAULT NULL::text, p_phone text DEFAULT NULL::text, p_group_name text DEFAULT NULL::text, p_role_in_group text DEFAULT 'member'::text, p_family_name text DEFAULT NULL::text, p_spouse_name text DEFAULT NULL::text, p_children_info text DEFAULT NULL::text, p_birth_date date DEFAULT NULL::date, p_wedding_anniversary date DEFAULT NULL::date, p_notes text DEFAULT NULL::text, p_avatar_url text DEFAULT NULL::text, p_profile_id uuid DEFAULT NULL::uuid, p_person_id uuid DEFAULT NULL::uuid, p_is_active boolean DEFAULT true)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_member_directory_id uuid := p_member_directory_id;
  v_existing public.member_directory%rowtype;
  v_saved public.member_directory%rowtype;
  v_church_id uuid;
  v_department_id uuid;
  v_full_name text;
  v_phone text;
  v_group_name text;
  v_role_in_group text;
  v_profile_church_id uuid;
  v_person_id uuid;
  v_creation_group_id uuid;
  v_is_service boolean := coalesce(auth.role(), '') = 'service_role';
begin
  if not v_is_service and auth.uid() is null then
    raise exception using errcode = '42501', message = 'Authentication required.';
  end if;
  if v_member_directory_id is not null then
    select *
    into v_existing
    from public.member_directory
    where id = v_member_directory_id for update;

    if not found then
      raise exception 'Member directory row % does not exist.', v_member_directory_id;
    end if;
  end if;

  v_church_id := coalesce(p_church_id, v_existing.church_id);
  v_department_id := coalesce(p_department_id, v_existing.department_id);
  v_full_name := nullif(btrim(coalesce(p_full_name, v_existing.full_name)), '');
  v_phone := public.phase2_normalize_phone(coalesce(p_phone, v_existing.phone));
  v_group_name := nullif(btrim(coalesce(p_group_name, v_existing.group_name)), '');
  v_role_in_group := case
    when coalesce(p_role_in_group, v_existing.role_in_group, 'member') = 'leader' then 'leader'
    else 'member'
  end;

  if v_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if v_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if v_full_name is null then
    raise exception 'full_name is required.';
  end if;

  if not exists (select 1 from public.departments where id = v_department_id and church_id = v_church_id) then
    raise exception using errcode = '23514', message = 'Department belongs to another church.';
  end if;

  if p_profile_id is not null then
    select church_id
    into v_profile_church_id
    from public.profiles
    where id = p_profile_id;

    if v_profile_church_id is null then
      raise exception 'Linked profile % does not exist.', p_profile_id;
    end if;

    if v_profile_church_id <> v_church_id then
      raise exception 'Linked profile belongs to another church.';
    end if;
  end if;

  if v_member_directory_id is null then
    select *
    into v_existing
    from public.member_directory
    where church_id = v_church_id
      and ((p_person_id is not null and person_id = p_person_id)
        or (p_profile_id is not null and profile_id = p_profile_id))
      and department_id = v_department_id
      and coalesce(nullif(btrim(group_name), ''), '') = coalesce(v_group_name, '')
    order by
      case when is_active is not false then 0 else 1 end,
      created_at desc nulls last
    limit 1;

    if found then
      v_member_directory_id := v_existing.id;
    end if;
  end if;

  -- Check both the source row (including duplicate matches) and the destination.
  if not v_is_service and (
    not coalesce(public.check_group_leader_permission(v_church_id, v_department_id, v_group_name), false)
    or (v_member_directory_id is not null and not coalesce(public.check_group_leader_permission(
      v_existing.church_id, v_existing.department_id, v_existing.group_name), false))
  ) then
    raise exception using errcode = '42501', message = 'Member is outside your management scope.';
  end if;
  if v_member_directory_id is not null and v_existing.church_id is distinct from v_church_id then
    raise exception using errcode = '23514', message = 'Church transfer requires a dedicated workflow.';
  end if;

  -- Source/destination scope is validated above; canonical identity is immutable.
  v_person_id := coalesce(p_person_id, v_existing.person_id,
    (select person_id from public.profiles where id = p_profile_id),
    p_profile_id, v_member_directory_id, gen_random_uuid());

  if v_member_directory_id is null then
    v_member_directory_id := gen_random_uuid();
    v_person_id := public.phase2_upsert_person(
      v_church_id, v_person_id, p_profile_id, NULL, v_full_name, v_phone
    );
    if v_person_id is null then
      raise exception 'Canonical person could not be resolved.';
    end if;

    update public.people
    set
      birth_date = p_birth_date,
      wedding_anniversary = p_wedding_anniversary,
      avatar_url = p_avatar_url,
      updated_at = clock_timestamp()
    where id = v_person_id;
    if not found then
      raise exception 'Canonical person % does not exist.', v_person_id;
    end if;

    insert into public.person_department_details (
      person_id,
      department_id,
      family_name,
      spouse_name,
      children_info,
      notes
    )
    values (
      v_person_id,
      v_department_id,
      p_family_name,
      p_spouse_name,
      p_children_info,
      p_notes
    )
    on conflict (person_id, department_id) do update
    set
      family_name = excluded.family_name,
      spouse_name = excluded.spouse_name,
      children_info = excluded.children_info,
      notes = excluded.notes;
    select id into v_creation_group_id from public.groups
    where church_id=v_church_id and department_id=v_department_id and name=v_group_name
    limit 1;
    -- The compatibility foreign key is checked at commit, after the projection exists.
    insert into public.memberships(
      person_id,church_id,department_id,group_id,role,status,starts_at,ends_at,
      legacy_member_directory_id
    ) values (
      v_person_id,v_church_id,v_department_id,v_creation_group_id,v_role_in_group,
      case when coalesce(p_is_active,true) then 'active' else 'inactive' end,
      now(),case when coalesce(p_is_active,true) then NULL else now() end,
      v_member_directory_id
    );
    insert into public.member_directory (
      id,
      church_id,
      department_id,
      full_name,
      phone,
      group_name,
      role_in_group,
      family_name,
      spouse_name,
      children_info,
      birth_date,
      wedding_anniversary,
      notes,
      avatar_url,
      profile_id,
      person_id,
      is_linked,
      is_active,
      joined_at,
      left_at
    )
    values (
      v_member_directory_id,
      v_church_id,
      v_department_id,
      v_full_name,
      v_phone,
      v_group_name,
      v_role_in_group,
      p_family_name,
      p_spouse_name,
      p_children_info,
      p_birth_date,
      p_wedding_anniversary,
      p_notes,
      p_avatar_url,
      p_profile_id,
      v_person_id,
      p_profile_id is not null,
      coalesce(p_is_active, true),
      now(),
      case when coalesce(p_is_active, true) then null else now() end
    )
    returning * into v_saved;
  else
    -- Validate the original directory/person link and persist canonical identity
    -- before updating the legacy projection. Any later rejection rolls back both.
    v_person_id := public.phase2_upsert_person(
      v_church_id, v_person_id, p_profile_id, v_member_directory_id,
      v_full_name, v_phone
    );
    if v_person_id is null then
      raise exception 'Canonical person could not be resolved.';
    end if;

    update public.people
    set
      birth_date = p_birth_date,
      wedding_anniversary = p_wedding_anniversary,
      avatar_url = p_avatar_url,
      updated_at = clock_timestamp()
    where id = v_person_id;
    if not found then
      raise exception 'Canonical person % does not exist.', v_person_id;
    end if;

    insert into public.person_department_details (
      person_id,
      department_id,
      family_name,
      spouse_name,
      children_info,
      notes
    )
    values (
      v_person_id,
      v_department_id,
      p_family_name,
      p_spouse_name,
      p_children_info,
      p_notes
    )
    on conflict (person_id, department_id) do update
    set
      family_name = excluded.family_name,
      spouse_name = excluded.spouse_name,
      children_info = excluded.children_info,
      notes = excluded.notes;
    update public.member_directory
    set
      church_id = v_church_id,
      department_id = v_department_id,
      full_name = v_full_name,
      phone = v_phone,
      group_name = v_group_name,
      role_in_group = v_role_in_group,
      family_name = p_family_name,
      spouse_name = p_spouse_name,
      children_info = p_children_info,
      birth_date = p_birth_date,
      wedding_anniversary = p_wedding_anniversary,
      notes = p_notes,
      avatar_url = p_avatar_url,
      profile_id = p_profile_id,
      person_id = v_person_id,
      is_linked = p_profile_id is not null,
      is_active = coalesce(p_is_active, true),
      left_at = case
        when coalesce(p_is_active, true) then null
        else coalesce(v_existing.left_at, now())
      end
    where id = v_member_directory_id
    returning * into v_saved;
  end if;

  return v_saved;
end;
$function$;


ALTER FUNCTION public.upsert_member_person_membership(uuid,uuid,uuid,text,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean) OWNER TO "postgres";

REVOKE ALL ON FUNCTION public.upsert_member_person_membership(uuid,uuid,uuid,text,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.upsert_member_person_membership(uuid,uuid,uuid,text,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean) TO "postgres";

GRANT EXECUTE ON FUNCTION public.upsert_member_person_membership(uuid,uuid,uuid,text,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean) TO "authenticated";

GRANT EXECUTE ON FUNCTION public.upsert_member_person_membership(uuid,uuid,uuid,text,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean) TO "service_role";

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



CREATE CONSTRAINT TRIGGER account_directory_person_consistency AFTER INSERT OR UPDATE ON public.member_directory DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_account_directory_person_consistency();

CREATE TRIGGER zzzzz_guard_directory_account_person BEFORE INSERT OR UPDATE OF person_id, profile_id ON public.member_directory FOR EACH ROW EXECUTE FUNCTION guard_directory_account_person_link();

CREATE TRIGGER zzzz_guard_directory_person BEFORE INSERT OR UPDATE ON public.member_directory FOR EACH ROW EXECUTE FUNCTION guard_directory_person_boundary();

CREATE TRIGGER on_member_insert_assign_person_id BEFORE INSERT ON public.member_directory FOR EACH ROW EXECUTE FUNCTION handle_member_person_id_assignment();

CREATE TRIGGER account_erasure_write_guard BEFORE INSERT OR DELETE OR UPDATE ON public.member_directory FOR EACH ROW EXECUTE FUNCTION private.guard_erasing_actor();

CREATE TRIGGER before_member_directory_inactive_assignment_release BEFORE UPDATE OF is_active ON public.member_directory FOR EACH ROW WHEN ((new.is_active = false)) EXECUTE FUNCTION release_inactive_member_directory_assignment();

CREATE TRIGGER before_member_directory_profile_same_church BEFORE INSERT OR UPDATE OF profile_id, church_id ON public.member_directory FOR EACH ROW WHEN ((new.profile_id IS NOT NULL)) EXECUTE FUNCTION ensure_member_directory_profile_same_church();

CREATE TRIGGER on_directory_account_by_person BEFORE INSERT OR UPDATE OF phone, profile_id, person_id ON public.member_directory FOR EACH ROW EXECUTE FUNCTION sync_directory_account_by_person();

CREATE TRIGGER on_member_data_update AFTER UPDATE OF full_name, phone, spouse_name, children_info, birth_date, wedding_anniversary, notes, avatar_url, profile_id, is_linked ON public.member_directory FOR EACH ROW EXECUTE FUNCTION sync_person_data();

CREATE TRIGGER on_member_profile_linked AFTER UPDATE OF profile_id ON public.member_directory FOR EACH ROW WHEN (((old.profile_id IS NULL) AND (new.profile_id IS NOT NULL))) EXECUTE FUNCTION sync_member_linkage_to_others();

CREATE TRIGGER on_member_profile_unlinked BEFORE UPDATE OF profile_id ON public.member_directory FOR EACH ROW WHEN (((old.profile_id IS NOT NULL) AND (new.profile_id IS NULL))) EXECUTE FUNCTION handle_member_directory_unlinking();

CREATE TRIGGER on_member_update_assign_person_id BEFORE UPDATE ON public.member_directory FOR EACH ROW WHEN (((new.person_id IS NULL) AND ((new.full_name IS NOT NULL) AND (new.phone IS NOT NULL)))) EXECUTE FUNCTION handle_member_person_id_assignment();

CREATE TRIGGER phase2_member_directory_delete_sync BEFORE DELETE ON public.member_directory FOR EACH ROW EXECUTE FUNCTION phase2_end_memberships_on_member_directory_delete();

CREATE TRIGGER phase2_member_directory_sync AFTER INSERT OR UPDATE ON public.member_directory FOR EACH ROW EXECUTE FUNCTION phase2_sync_member_directory();

CREATE TRIGGER zz_member_directory_insert_current_season_assignment_sync AFTER INSERT ON public.member_directory FOR EACH ROW WHEN ((COALESCE(new.is_active, true) AND (new.person_id IS NOT NULL) AND (NULLIF(btrim(new.group_name), ''::text) IS NOT NULL))) EXECUTE FUNCTION sync_active_member_directory_to_current_season_assignment();

ALTER TABLE public."department_transfer_members" ADD CONSTRAINT "department_transfer_members_destination_member_directory_i_fkey" FOREIGN KEY (destination_member_directory_id) REFERENCES member_directory(id) ON DELETE SET NULL;

ALTER TABLE public."memberships" ADD CONSTRAINT "memberships_legacy_member_directory_id_fkey" FOREIGN KEY (legacy_member_directory_id) REFERENCES member_directory(id) ON DELETE SET NULL DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public."attendance" ADD CONSTRAINT "attendance_directory_member_id_fkey" FOREIGN KEY (directory_member_id) REFERENCES member_directory(id) ON DELETE SET NULL;

ALTER TABLE public."attendance_roster_snapshot_members" ADD CONSTRAINT "attendance_roster_snapshot_memb_legacy_member_directory_id_fkey" FOREIGN KEY (legacy_member_directory_id) REFERENCES member_directory(id) ON DELETE SET NULL;

ALTER TABLE public."prayer_entries" ADD CONSTRAINT "prayer_entries_directory_member_id_fkey" FOREIGN KEY (directory_member_id) REFERENCES member_directory(id) ON DELETE SET NULL;

ALTER TABLE public."regrouping_plan_assignments" ADD CONSTRAINT "regrouping_plan_assignments_source_member_directory_id_fkey" FOREIGN KEY (source_member_directory_id) REFERENCES member_directory(id) ON DELETE SET NULL;

CREATE POLICY "Account erasure access guard" ON public.member_directory AS RESTRICTIVE FOR ALL TO "authenticated" USING (( SELECT account_access_allowed() AS account_access_allowed)) WITH CHECK (( SELECT account_access_allowed() AS account_access_allowed));

CREATE POLICY "Directory admin manage" ON public.member_directory AS PERMISSIVE FOR ALL TO "authenticated" USING ((can_manage_department(church_id, department_id) OR check_is_master())) WITH CHECK ((can_manage_department(church_id, department_id) OR check_is_master()));

CREATE POLICY "Directory church isolation" ON public.member_directory AS PERMISSIVE FOR SELECT TO "authenticated" USING (((church_id = get_my_church_id()) OR ((EXISTS ( SELECT 1
   FROM profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.is_onboarding_complete = false)))) AND (phone = ( SELECT profiles.phone
   FROM profiles
  WHERE (profiles.id = auth.uid())))) OR check_is_master()));

CREATE POLICY "Leaders manage directory" ON public.member_directory AS PERMISSIVE FOR ALL TO "authenticated" USING (check_group_leader_permission(church_id, department_id, group_name)) WITH CHECK (check_group_leader_permission(church_id, department_id, group_name));

CREATE POLICY "Users can view their own directory records" ON public.member_directory AS PERMISSIVE FOR SELECT TO "authenticated" USING (((profile_id = auth.uid()) OR (person_id IN ( SELECT profiles.person_id
   FROM profiles
  WHERE (profiles.id = auth.uid()))) OR check_is_master()));

ALTER TABLE public.member_directory ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.member_directory OWNER TO "postgres";

REVOKE ALL ON TABLE public.member_directory FROM PUBLIC, anon, authenticated, service_role;

GRANT INSERT ON TABLE public.member_directory TO "postgres";

GRANT SELECT ON TABLE public.member_directory TO "postgres";

GRANT UPDATE ON TABLE public.member_directory TO "postgres";

GRANT DELETE ON TABLE public.member_directory TO "postgres";

GRANT TRUNCATE ON TABLE public.member_directory TO "postgres";

GRANT REFERENCES ON TABLE public.member_directory TO "postgres";

GRANT TRIGGER ON TABLE public.member_directory TO "postgres";

GRANT MAINTAIN ON TABLE public.member_directory TO "postgres";

GRANT INSERT ON TABLE public.member_directory TO "authenticated";

GRANT SELECT ON TABLE public.member_directory TO "authenticated";

GRANT UPDATE ON TABLE public.member_directory TO "authenticated";

GRANT DELETE ON TABLE public.member_directory TO "authenticated";

GRANT TRUNCATE ON TABLE public.member_directory TO "authenticated";

GRANT REFERENCES ON TABLE public.member_directory TO "authenticated";

GRANT TRIGGER ON TABLE public.member_directory TO "authenticated";

GRANT MAINTAIN ON TABLE public.member_directory TO "authenticated";

GRANT INSERT ON TABLE public.member_directory TO "service_role";

GRANT SELECT ON TABLE public.member_directory TO "service_role";

GRANT UPDATE ON TABLE public.member_directory TO "service_role";

GRANT DELETE ON TABLE public.member_directory TO "service_role";

GRANT TRUNCATE ON TABLE public.member_directory TO "service_role";

GRANT REFERENCES ON TABLE public.member_directory TO "service_role";

GRANT TRIGGER ON TABLE public.member_directory TO "service_role";

GRANT MAINTAIN ON TABLE public.member_directory TO "service_role";

ALTER PUBLICATION "supabase_realtime" ADD TABLE public.member_directory;

NOTIFY pgrst, 'reload schema';

COMMIT;
