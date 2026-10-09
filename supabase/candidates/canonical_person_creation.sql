-- DEV and isolated-local verified: canonical person/affiliation before a new directory.
BEGIN;
ALTER TABLE public.memberships ALTER CONSTRAINT memberships_legacy_member_directory_id_fkey DEFERRABLE INITIALLY DEFERRED;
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
      and full_name = v_full_name
      and coalesce(public.phase2_normalize_phone(phone), '') = coalesce(v_phone, '')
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
       AND NOT coalesce(public.is_admin_approved(NEW.church_id), false)
       AND v_person.primary_profile_id IS DISTINCT FROM auth.uid()
       AND NOT coalesce(private.can_claim_verified_person(NEW.person_id, NEW.profile_id, NEW.full_name, NEW.phone), false)
       AND NOT EXISTS (
         SELECT 1 FROM public.member_directory md
         WHERE md.person_id = NEW.person_id AND md.church_id = NEW.church_id
           AND public.check_group_leader_permission(md.church_id, md.department_id, md.group_name)
       )
       AND NOT EXISTS (
         -- Only a server-created affiliation for this exact pending directory.
         -- Authenticated clients have no membership write policy.
         SELECT 1 FROM public.memberships m
         WHERE TG_OP='INSERT' AND m.legacy_member_directory_id=NEW.id
           AND m.person_id=NEW.person_id AND m.church_id=NEW.church_id
           AND m.department_id IS NOT DISTINCT FROM NEW.department_id
           AND m.legacy_group_member_id IS NULL
           AND public.check_group_leader_permission(NEW.church_id,NEW.department_id,NEW.group_name)
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Person is outside your management scope.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$
;
COMMIT;
