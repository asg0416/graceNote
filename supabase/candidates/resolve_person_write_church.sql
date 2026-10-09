-- Use current affiliations before the legacy people.church_id cache.
-- Keep the cache only for people without any current affiliation evidence.
BEGIN;
CREATE OR REPLACE FUNCTION private.resolve_person_write_church(p_person_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE v_churches uuid[]; v_cache uuid;
BEGIN
 SELECT church_id INTO v_cache FROM public.people WHERE id=p_person_id FOR UPDATE;
 SELECT array_agg(DISTINCT source.church_id) INTO v_churches FROM (
  SELECT m.church_id FROM public.memberships m WHERE m.person_id=p_person_id
   AND m.starts_at<=now() AND (m.ends_at IS NULL OR m.ends_at>now())
   AND m.status IN ('active','inactive')
  UNION
  SELECT d.church_id FROM public.member_directory d WHERE d.person_id=p_person_id
   AND d.is_active IS NOT FALSE
  UNION
  SELECT p.church_id FROM public.profiles p WHERE p.person_id=p_person_id
   OR p.id=(SELECT primary_profile_id FROM public.people WHERE id=p_person_id)
 ) source WHERE source.church_id IS NOT NULL;
 IF coalesce(cardinality(v_churches),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Resolve conflicting current church affiliations before writing a person';
 END IF;
 RETURN coalesce(v_churches[1],v_cache);
END;
$function$;
REVOKE ALL ON FUNCTION private.resolve_person_write_church(uuid) FROM PUBLIC,anon,authenticated,service_role;
COMMENT ON FUNCTION private.resolve_person_write_church(uuid) IS '내부 쓰기 검증. 현재 소속·활성 명부·계정 일치 여부가 우선이며, 현재 근거가 없는 옛 데이터만 교회 캐시로 보호한다.';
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
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Person is outside your management scope.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$
;
CREATE OR REPLACE FUNCTION public.phase2_upsert_person(p_church_id uuid, p_existing_person_id uuid, p_profile_id uuid, p_member_directory_id uuid, p_display_name text, p_phone text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    IF private.resolve_person_write_church(v_person_id) IS DISTINCT FROM p_church_id THEN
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
    church_id = EXCLUDED.church_id,
    display_name = COALESCE(NULLIF(EXCLUDED.display_name, ''), public.people.display_name),
    normalized_phone = COALESCE(EXCLUDED.normalized_phone, public.people.normalized_phone),
    primary_profile_id = COALESCE(EXCLUDED.primary_profile_id, public.people.primary_profile_id),
    updated_at = now()
  WHERE private.resolve_person_write_church(public.people.id) = EXCLUDED.church_id
    AND (EXCLUDED.primary_profile_id IS NULL OR public.people.primary_profile_id IS NULL
         OR public.people.primary_profile_id = EXCLUDED.primary_profile_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Conflicting person link.';
  END IF;

  RETURN v_person_id;
END;
$function$
;
COMMIT;

