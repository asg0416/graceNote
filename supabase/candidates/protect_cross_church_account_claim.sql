BEGIN;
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
    -- Church admins must not attach their own/another account to gain access
    -- to a person's private history from a previous church.
    IF p_profile_id IS NOT NULL AND v_existing.primary_profile_id IS NULL
       AND EXISTS (SELECT 1 FROM public.memberships m WHERE m.person_id=v_person_id AND m.church_id<>p_church_id)
       AND coalesce(auth.role(), '') <> 'service_role'
       AND NOT coalesce(public.check_is_master(),false)
       AND NOT coalesce(private.can_claim_verified_person(v_person_id,p_profile_id,p_display_name,p_phone),false) THEN
      RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Verified ownership is required to link a person with cross-church history';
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


COMMIT;
