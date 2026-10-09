-- Remove redundant identifier mirror after backup and reference audit.
BEGIN;
CREATE OR REPLACE FUNCTION public.phase2_sync_profile()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_person_id uuid;
BEGIN
  IF pg_trigger_depth() > 1 THEN
    RETURN NEW;
  END IF;

  IF NEW.church_id IS NULL THEN
    RETURN NEW;
  END IF;

  v_person_id := public.phase2_upsert_person(
    NEW.church_id,
    NEW.person_id,
    NEW.id,
    NULL,
    NEW.full_name,
    NEW.phone
  );
  UPDATE public.member_profiles
  SET person_id = v_person_id,
      full_name = NEW.full_name,
      phone = NEW.phone,
      avatar_url = NEW.avatar_url,
      updated_at = now()
  WHERE profile_id = NEW.id
    AND church_id = NEW.church_id
    AND member_directory_id IS NULL;

  IF NOT FOUND THEN
    INSERT INTO public.member_profiles (
      person_id,
      profile_id,
      full_name,
      phone,
      avatar_url
    )
    VALUES (
      v_person_id,
      NEW.id,
      NEW.full_name,
      NEW.phone,
      NEW.avatar_url
    );
  END IF;

  RETURN NEW;
END;
$function$
;
CREATE OR REPLACE FUNCTION private.profile_person_has_history(p_person_id uuid, p_profile_id uuid, p_church_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT p_person_id IS NOT NULL AND (

    EXISTS(SELECT 1 FROM public.member_directory WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.memberships WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.prayer_entries WHERE person_id=p_person_id OR member_id=p_profile_id)
    OR EXISTS(SELECT 1 FROM public.attendance WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.attendance_roster_snapshot_members WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.attendance_roster_snapshot_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.regrouping_plan_assignments WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.regrouping_plan_groups WHERE leader_person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.person_department_lifecycle_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM private.person_church_transfer_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.profiles WHERE person_id=p_person_id AND id<>p_profile_id)
    OR EXISTS(SELECT 1 FROM public.member_profiles WHERE person_id=p_person_id AND (profile_id IS DISTINCT FROM p_profile_id OR member_directory_id IS NOT NULL OR church_id IS DISTINCT FROM p_church_id))
 );
$function$
;
CREATE OR REPLACE FUNCTION public.phase2_sync_member_directory()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_person_id uuid;
  v_group_id uuid;
begin
  if TG_OP='UPDATE' and OLD.is_active is not false and NEW.is_active=false
     and NEW.group_name is null and NEW.person_id is not null
     and (to_jsonb(NEW)-'is_active'-'left_at'-'group_name'-'updated_at')=
         (to_jsonb(OLD)-'is_active'-'left_at'-'group_name'-'updated_at')
     and exists(select 1 from public.memberships m where m.person_id=NEW.person_id
       and m.legacy_member_directory_id=NEW.id and m.church_id=NEW.church_id
       and m.department_id is not distinct from NEW.department_id)
     and (coalesce(auth.role(),'')='service_role' or (auth.uid() is not null and
       coalesce(public.check_group_leader_permission(OLD.church_id,OLD.department_id,OLD.group_name),false))) then
    update public.memberships set status='inactive',ends_at=coalesce(ends_at,NEW.left_at,now()),updated_at=now()
      where person_id=NEW.person_id and legacy_member_directory_id=NEW.id and status='active';
    return NEW;
  end if;

  if new.church_id is null then
    return new;
  end if;

  v_person_id := public.phase2_upsert_person(
    new.church_id,
    new.person_id,
    new.profile_id,
    new.id,
    new.full_name,
    new.phone
  );
  insert into public.member_profiles (
    person_id,
    profile_id,
    member_directory_id,
    full_name,
    phone,
    avatar_url,
    family_name
  )
  values (
    v_person_id,
    new.profile_id,
    new.id,
    new.full_name,
    new.phone,
    new.avatar_url,
    new.family_name
  )
  on conflict (member_directory_id) do update set
    person_id = excluded.person_id,
    profile_id = excluded.profile_id,
    full_name = excluded.full_name,
    phone = excluded.phone,
    avatar_url = excluded.avatar_url,
    family_name = excluded.family_name,
    updated_at = now();

  select id into v_group_id
  from public.groups
  where church_id = new.church_id
    and department_id = new.department_id
    and name = new.group_name
  limit 1;

  if coalesce(new.is_active, true) then
    update public.memberships m
    set status = 'ended',
        ends_at = coalesce(m.ends_at, now()),
        updated_at = now()
    where m.church_id = new.church_id
      and m.department_id = new.department_id
      and m.person_id = v_person_id
      and m.status = 'active'
      and (
        (m.group_id is null and v_group_id is null)
        or m.group_id = v_group_id
      )
      and m.legacy_member_directory_id is distinct from new.id;
  end if;

  if v_group_id is null
     or not exists (
       select 1
       from public.group_members gm
       where gm.member_directory_id = new.id
         and gm.is_active = true
     )
  then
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
      v_person_id,
      new.church_id,
      new.department_id,
      v_group_id,
      case when new.role_in_group = 'leader' then 'leader' else 'member' end,
      case when coalesce(new.is_active, true) then 'active' else 'inactive' end,
      case
        when coalesce(new.is_active, true) then coalesce(new.joined_at, new.created_at, now())
        else least(
          coalesce(new.joined_at, new.created_at, now()),
          coalesce(new.left_at, now())
        )
      end,
      case when coalesce(new.is_active, true) then null else coalesce(new.left_at, now()) end,
      new.id
    )
    on conflict (legacy_member_directory_id)
      where legacy_group_member_id is null and legacy_member_directory_id is not null
    do update set
      person_id = excluded.person_id,
      church_id = excluded.church_id,
      department_id = excluded.department_id,
      group_id = excluded.group_id,
      role = excluded.role,
      status = excluded.status,
      starts_at = excluded.starts_at,
      ends_at = excluded.ends_at,
      updated_at = now();
  else
    update public.memberships
    set status = 'ended',
        ends_at = coalesce(ends_at, now()),
        updated_at = now()
    where legacy_member_directory_id = new.id
      and legacy_group_member_id is null
      and status = 'active';
  end if;

  return new;
end;
$function$
;
DROP TABLE public.person_identifiers RESTRICT;
COMMIT;
