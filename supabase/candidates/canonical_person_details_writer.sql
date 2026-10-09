-- DEV/isolated candidate: canonical person details writer.
--
-- Apply only after person_department_details.sql and the current canonical
-- person/affiliation writer. The candidate keeps that writer's latest
-- identity, scope, and projection behavior, then persists the canonical
-- person-wide fields and selected department details before the
-- member_directory projection. The whole RPC is atomic.
--
-- Nullable personal/detail parameters retain the existing edit contract:
-- passing NULL clears that field. Organization and identity parameters keep
-- their existing coalesce/validation behavior. No other department detail row
-- is touched because the canonical upsert key is (person_id, department_id).

\set ON_ERROR_STOP on

BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_details must be installed before the canonical details writer.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.person_department_details'::regclass
      AND conname = 'person_department_details_pkey'
      AND contype = 'p'
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_details primary key is missing.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'birth_date'
      AND data_type = 'date'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'wedding_anniversary'
      AND data_type = 'date'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'avatar_url'
      AND data_type = 'text'
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'people canonical basic columns are incomplete.';
  END IF;
END
$guard$;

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
$function$

;

COMMIT;
