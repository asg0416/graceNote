-- Closing a stable affiliation must not re-resolve person identity after its directory group is cleared.

BEGIN;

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
  if TG_OP='UPDATE' and OLD.is_active is not false and NEW.is_active=false
     and (to_jsonb(NEW)-'is_active'-'updated_at')=(to_jsonb(OLD)-'is_active'-'updated_at')
     and exists(select 1 from public.memberships m join public.groups g on g.id=NEW.group_id
       where m.legacy_group_member_id=NEW.id and m.group_id=g.id
         and m.church_id=g.church_id and m.department_id is not distinct from g.department_id
         and (coalesce(auth.role(),'')='service_role' or (auth.uid() is not null and
           coalesce(public.check_group_leader_permission(g.church_id,g.department_id,g.name),false)))) then
    update public.memberships set status='inactive',ends_at=coalesce(ends_at,now()),updated_at=now()
      where legacy_group_member_id=NEW.id and status='active';
    return NEW;
  end if;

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
$function$;

CREATE OR REPLACE FUNCTION public.phase2_sync_member_directory()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_person_id uuid;
  v_phone text;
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
  v_phone := public.phase2_normalize_phone(new.phone);

  insert into public.person_identifiers (
    person_id,
    kind,
    value,
    source_table,
    source_id,
    is_primary
  )
  values (v_person_id, 'legacy_directory', new.id::text, 'member_directory', new.id, false)
  on conflict do nothing;

  if v_phone is not null then
    insert into public.person_identifiers (
      person_id,
      kind,
      value,
      source_table,
      source_id,
      is_primary
    )
    values (v_person_id, 'phone', v_phone, 'member_directory', new.id, false)
    on conflict do nothing;
  end if;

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
$function$;

COMMIT;
