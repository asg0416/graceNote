-- Person write boundary hardening. Existing signatures and leader workflows remain intact.
-- Cross-church transfer and account merging are deliberately separate operations.
-- Protect authority fields as well as RPC and direct-table identity writes.

CREATE OR REPLACE FUNCTION public.guard_profile_authority_fields() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(auth.role(), '') <> 'authenticated' OR coalesce(public.check_is_master(), false) THEN
    RETURN NEW;
  END IF;
  IF (TG_OP = 'INSERT' OR NEW.phone IS DISTINCT FROM OLD.phone) AND NEW.phone IS NOT NULL
     AND NOT coalesce(public.is_admin_approved(NEW.church_id), false)
     AND NOT private.has_verified_phone(NEW.id, NEW.phone) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Verify your phone number before updating your profile.';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF coalesce(NEW.is_master, false) OR NEW.admin_status = 'approved' THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Administrator approval is required.';
    END IF;
  ELSE
    IF NEW.is_master IS DISTINCT FROM OLD.is_master
       OR (NEW.admin_status IS DISTINCT FROM OLD.admin_status AND
           (NEW.admin_status = 'approved' OR OLD.admin_status = 'approved'))
       OR (NEW.role IS DISTINCT FROM OLD.role AND
           (NEW.admin_status = 'approved' OR OLD.admin_status = 'approved'))
       OR (NEW.church_id IS DISTINCT FROM OLD.church_id AND OLD.admin_status = 'approved') THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Administrator authority cannot be changed through a profile update.';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.guard_profile_authority_fields() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS zz_guard_profile_authority ON public.profiles;
CREATE TRIGGER zz_guard_profile_authority BEFORE INSERT OR UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.guard_profile_authority_fields();

CREATE OR REPLACE FUNCTION public.guard_directory_person_boundary() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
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
    IF v_person.church_id IS DISTINCT FROM NEW.church_id THEN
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
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Person is outside your management scope.';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.guard_directory_person_boundary() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS zzzz_guard_directory_person ON public.member_directory;
CREATE TRIGGER zzzz_guard_directory_person BEFORE INSERT OR UPDATE ON public.member_directory
FOR EACH ROW EXECUTE FUNCTION public.guard_directory_person_boundary();

CREATE OR REPLACE FUNCTION public.guard_group_member_authority() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_sensitive boolean;
  v_old_allowed boolean := true;
  v_new_allowed boolean;
BEGIN
  IF coalesce(auth.role(), '') <> 'authenticated' THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    v_sensitive := coalesce(NEW.role_in_group, 'member') <> 'member';
  ELSE
    v_sensitive := NEW.role_in_group IS DISTINCT FROM OLD.role_in_group
      OR NEW.group_id IS DISTINCT FROM OLD.group_id
      OR NEW.member_directory_id IS DISTINCT FROM OLD.member_directory_id
      OR (NEW.is_active = true AND OLD.is_active IS DISTINCT FROM true AND NEW.role_in_group <> 'member');
    SELECT coalesce(public.check_group_leader_permission(g.church_id, g.department_id, g.name), false)
      INTO v_old_allowed FROM public.groups g WHERE g.id = OLD.group_id;
  END IF;
  IF v_sensitive THEN
    SELECT coalesce(public.check_group_leader_permission(g.church_id, g.department_id, g.name), false)
      INTO v_new_allowed FROM public.groups g WHERE g.id = NEW.group_id;
    IF NOT coalesce(v_old_allowed, false) OR NOT coalesce(v_new_allowed, false) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Group authority cannot be changed outside your management scope.';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.guard_group_member_authority() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS zz_guard_group_member_authority ON public.group_members;
CREATE TRIGGER zz_guard_group_member_authority BEFORE INSERT OR UPDATE ON public.group_members
FOR EACH ROW EXECUTE FUNCTION public.guard_group_member_authority();

CREATE OR REPLACE FUNCTION public.phase2_upsert_person(p_church_id uuid, p_existing_person_id uuid, p_profile_id uuid, p_member_directory_id uuid, p_display_name text, p_phone text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_profile_person_id uuid;
  v_person_id uuid;
  v_normalized_phone text;
  v_existing public.people%rowtype;
  v_directory_person_id uuid;
  v_profile_church_id uuid;
BEGIN
  IF p_church_id IS NULL THEN
    RETURN NULL;
  END IF;

  IF p_profile_id IS NOT NULL THEN
    SELECT person_id, church_id INTO v_profile_person_id, v_profile_church_id
    FROM public.profiles
    WHERE id = p_profile_id;
    IF NOT FOUND OR v_profile_church_id IS DISTINCT FROM p_church_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Profile and person must belong to the same church.';
    END IF;
  END IF;

  IF p_member_directory_id IS NOT NULL THEN
    SELECT person_id INTO v_directory_person_id FROM public.member_directory
    WHERE id = p_member_directory_id;
  END IF;
  IF p_existing_person_id IS NOT NULL AND (
    v_directory_person_id IS NOT NULL AND v_directory_person_id <> p_existing_person_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Existing person links cannot be reassigned by a member update.';
  END IF;

  v_person_id := COALESCE(
    p_existing_person_id,
    v_profile_person_id,
    p_profile_id,
    p_member_directory_id,
    gen_random_uuid()
  );
  v_normalized_phone := public.phase2_normalize_phone(p_phone);

  SELECT * INTO v_existing FROM public.people WHERE id = v_person_id FOR UPDATE;
  IF FOUND THEN
    IF auth.uid() IS NOT NULL AND coalesce(auth.role(), '') <> 'service_role'
       AND NOT coalesce(public.is_admin_approved(p_church_id), false)
       AND v_existing.primary_profile_id IS DISTINCT FROM auth.uid()
       AND NOT coalesce(private.can_claim_verified_person(v_person_id, p_profile_id, p_display_name, p_phone), false)
       AND NOT EXISTS (
         SELECT 1 FROM public.member_directory md
         WHERE md.person_id = v_person_id AND md.church_id = p_church_id
           AND public.check_group_leader_permission(md.church_id, md.department_id, md.group_name)
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Person is outside your management scope.';
    END IF;
    IF v_existing.church_id IS DISTINCT FROM p_church_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Church transfer requires a dedicated workflow.';
    END IF;
    IF p_profile_id IS NOT NULL AND v_existing.primary_profile_id IS NOT NULL
       AND v_existing.primary_profile_id <> p_profile_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Person is already linked to a different account.';
    END IF;
  END IF;

  INSERT INTO public.people (
    id,
    church_id,
    display_name,
    normalized_phone,
    primary_profile_id
  )
  VALUES (
    v_person_id,
    p_church_id,
    COALESCE(NULLIF(p_display_name, ''), '[unknown]'),
    v_normalized_phone,
    p_profile_id
  )
  ON CONFLICT (id) DO UPDATE SET
    display_name = COALESCE(NULLIF(EXCLUDED.display_name, ''), public.people.display_name),
    normalized_phone = COALESCE(EXCLUDED.normalized_phone, public.people.normalized_phone),
    primary_profile_id = COALESCE(EXCLUDED.primary_profile_id, public.people.primary_profile_id),
    updated_at = now()
  WHERE public.people.church_id = EXCLUDED.church_id
    AND (EXCLUDED.primary_profile_id IS NULL OR public.people.primary_profile_id IS NULL
         OR public.people.primary_profile_id = EXCLUDED.primary_profile_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Conflicting person link.';
  END IF;

  RETURN v_person_id;
END;
$$;

REVOKE ALL ON FUNCTION public.phase2_upsert_person(uuid, uuid, uuid, uuid, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.phase2_upsert_person(uuid, uuid, uuid, uuid, text, text) TO service_role;

CREATE OR REPLACE FUNCTION public.upsert_member_person_membership(p_member_directory_id uuid DEFAULT NULL::uuid, p_church_id uuid DEFAULT NULL::uuid, p_department_id uuid DEFAULT NULL::uuid, p_full_name text DEFAULT NULL::text, p_phone text DEFAULT NULL::text, p_group_name text DEFAULT NULL::text, p_role_in_group text DEFAULT 'member'::text, p_family_name text DEFAULT NULL::text, p_spouse_name text DEFAULT NULL::text, p_children_info text DEFAULT NULL::text, p_birth_date date DEFAULT NULL::date, p_wedding_anniversary date DEFAULT NULL::date, p_notes text DEFAULT NULL::text, p_avatar_url text DEFAULT NULL::text, p_profile_id uuid DEFAULT NULL::uuid, p_person_id uuid DEFAULT NULL::uuid, p_is_active boolean DEFAULT true) RETURNS public.member_directory
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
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

  -- Resolve identity here; the directory BEFORE/AFTER triggers validate and persist it.
  -- Do not mutate people before the BEFORE trigger validates the original source scope.
  v_person_id := coalesce(p_person_id, v_existing.person_id,
    (select person_id from public.profiles where id = p_profile_id),
    p_profile_id, v_member_directory_id, gen_random_uuid());

  if v_member_directory_id is null then
    insert into public.member_directory (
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
$$;
