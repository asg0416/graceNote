-- Preserve ended person memberships when detaching a deleted legacy directory.
-- Apply only after the rollback-only regression test on the isolated clone.
CREATE OR REPLACE FUNCTION public.phase2_sync_group_member()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_group record;
  v_directory public.member_directory%rowtype;
  v_person_id uuid;
  v_profile_person_id uuid;
  v_profile_full_name text;
  v_profile_phone text;
  v_display_name text;
  v_legacy_member_directory_id uuid;
  v_status text;
  v_ends_at timestamptz;
begin
  -- A detached, already-ended legacy row must not recreate or reassign a person.
  if TG_OP = 'UPDATE'
     and new.member_directory_id is null and new.is_active = false
     and exists (
       select 1 from public.memberships m
       where m.legacy_group_member_id = new.id and m.status = 'ended'
         and m.ends_at is not null
     ) then
    return new;
  end if;

  -- FK detachment of a deleted directory ends the membership without resolving
  -- identity again from a missing legacy row.
  if TG_OP = 'UPDATE' and old.member_directory_id is not null
     and new.member_directory_id is null and new.is_active = false
     and exists (select 1 from public.memberships where legacy_group_member_id=new.id) then
    update public.memberships set status='ended', ends_at=coalesce(ends_at, now()), updated_at=now()
    where legacy_group_member_id=new.id and status <> 'ended';
    return new;
  end if;

  select id, church_id, department_id
  into v_group
  from public.groups
  where id = new.group_id;

  if v_group.id is null or v_group.church_id is null then
    return new;
  end if;

  if new.member_directory_id is not null then
    select *
    into v_directory
    from public.member_directory
    where id = new.member_directory_id;
  end if;

  if new.profile_id is not null then
    select person_id, full_name, phone
    into v_profile_person_id, v_profile_full_name, v_profile_phone
    from public.profiles
    where id = new.profile_id;
  end if;

  v_display_name := coalesce(
    v_directory.full_name,
    v_profile_full_name,
    '[legacy missing member_directory]'
  );
  v_legacy_member_directory_id := v_directory.id;
  v_status := case
    when coalesce(new.is_active, true)
      and (new.member_directory_id is null or v_directory.id is not null) then 'active'
    when new.member_directory_id is not null and v_directory.id is null then 'ended'
    else 'inactive'
  end;
  v_ends_at := case
    when v_status = 'active' then null
    else now()
  end;

  v_person_id := public.phase2_upsert_person(
    v_group.church_id,
    coalesce(v_directory.person_id, v_profile_person_id),
    new.profile_id,
    new.member_directory_id,
    v_display_name,
    coalesce(v_directory.phone, v_profile_phone)
  );

  if v_status = 'active' then
    update public.memberships m
    set status = 'ended',
        ends_at = coalesce(m.ends_at, now()),
        updated_at = now()
    where m.church_id = v_group.church_id
      and m.department_id = v_group.department_id
      and m.person_id = v_person_id
      and m.group_id = new.group_id
      and m.status = 'active'
      and m.legacy_group_member_id is distinct from new.id;
  end if;

  insert into public.memberships (
    person_id,
    church_id,
    department_id,
    group_id,
    role,
    status,
    starts_at,
    ends_at,
    legacy_group_member_id,
    legacy_member_directory_id
  )
  values (
    v_person_id,
    v_group.church_id,
    v_group.department_id,
    new.group_id,
    case when new.role_in_group = 'leader' then 'leader' else 'member' end,
    v_status,
    coalesce(new.joined_at, now()),
    v_ends_at,
    new.id,
    v_legacy_member_directory_id
  )
  on conflict (legacy_group_member_id) do update set
    person_id = excluded.person_id,
    church_id = excluded.church_id,
    department_id = excluded.department_id,
    group_id = excluded.group_id,
    role = excluded.role,
    status = excluded.status,
    ends_at = case when excluded.status = 'active' then null
      else coalesce(memberships.ends_at, excluded.ends_at) end,
    legacy_member_directory_id = excluded.legacy_member_directory_id,
    updated_at = now();

  return new;
end;
$function$
;


-- Stop new dangling legacy references; historical rows are repaired separately.
CREATE OR REPLACE FUNCTION public.guard_group_member_directory_reference()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.member_directory_id IS NOT NULL
     AND NEW.member_directory_id IS NULL
     AND NOT EXISTS (SELECT 1 FROM public.member_directory WHERE id=OLD.member_directory_id) THEN
    NEW.is_active := false;
  END IF;
  IF NEW.member_directory_id IS NOT NULL AND (
    TG_OP = 'INSERT' OR NEW.member_directory_id IS DISTINCT FROM OLD.member_directory_id
  ) AND NOT EXISTS (
    SELECT 1 FROM public.member_directory WHERE id=NEW.member_directory_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE='23503', MESSAGE='The member directory reference does not exist or is not accessible.';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.guard_group_member_directory_reference() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS zz_guard_group_member_directory_reference ON public.group_members;
CREATE TRIGGER zz_guard_group_member_directory_reference BEFORE INSERT OR UPDATE ON public.group_members
FOR EACH ROW EXECUTE FUNCTION public.guard_group_member_directory_reference();
