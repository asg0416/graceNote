-- Candidate: apply before the person boundary candidate, together with verify-sms changes.
-- Not in migrations until the complete onboarding regression suite passes.
CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated;
CREATE TABLE IF NOT EXISTS private.verified_phone_claims (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  phone text NOT NULL,
  verified_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL
);
ALTER TABLE private.verified_phone_claims ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.verified_phone_claims FROM PUBLIC, anon, authenticated;
ALTER TABLE public.phone_verifications ADD COLUMN IF NOT EXISTS user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE public.phone_verifications ADD COLUMN IF NOT EXISTS failed_attempts integer NOT NULL DEFAULT 0;
REVOKE ALL ON public.phone_verifications FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS "Phone verifications self manage" ON public.phone_verifications;

CREATE OR REPLACE FUNCTION public.consume_phone_verification(p_user_id uuid, p_phone text, p_code text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_row public.phone_verifications%rowtype;
BEGIN
  IF p_user_id IS NULL OR p_phone !~ '^01[0-9]{8,9}$' OR p_code !~ '^[0-9]{6}$' THEN RETURN false; END IF;
  SELECT * INTO v_row FROM public.phone_verifications WHERE phone = p_phone FOR UPDATE;
  IF NOT FOUND OR v_row.user_id IS DISTINCT FROM p_user_id OR v_row.expires_at <= now()
     OR v_row.failed_attempts >= 5 THEN RETURN false; END IF;
  IF v_row.code IS DISTINCT FROM p_code THEN
    UPDATE public.phone_verifications SET failed_attempts = failed_attempts + 1 WHERE id = v_row.id;
    RETURN false;
  END IF;
  INSERT INTO private.verified_phone_claims(user_id, phone, verified_at, expires_at)
  VALUES (p_user_id, p_phone, now(), now() + interval '10 minutes')
  ON CONFLICT (user_id) DO UPDATE SET phone = excluded.phone, verified_at = excluded.verified_at, expires_at = excluded.expires_at;
  DELETE FROM public.phone_verifications WHERE id = v_row.id;
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.consume_phone_verification(uuid, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_phone_verification(uuid, text, text) TO service_role;

CREATE OR REPLACE FUNCTION private.has_verified_phone(p_user_id uuid, p_phone text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM private.verified_phone_claims c
    WHERE c.user_id = p_user_id AND c.phone = public.phase2_normalize_phone(p_phone) AND c.expires_at > now());
$$;
REVOKE ALL ON FUNCTION private.has_verified_phone(uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.can_claim_verified_person(p_person_id uuid, p_profile_id uuid, p_name text, p_phone text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p_profile_id = auth.uid() AND private.has_verified_phone(p_profile_id, p_phone)
    AND EXISTS (SELECT 1 FROM public.people pe
      WHERE pe.id = p_person_id AND (pe.primary_profile_id IS NULL OR pe.primary_profile_id = p_profile_id)
      AND (
        (pe.normalized_phone = public.phase2_normalize_phone(p_phone) AND btrim(pe.display_name) = btrim(p_name))
        OR EXISTS (SELECT 1 FROM public.member_directory md WHERE md.person_id = pe.id AND md.church_id = pe.church_id
          AND public.phase2_normalize_phone(md.phone) = public.phase2_normalize_phone(p_phone) AND btrim(md.full_name) = btrim(p_name))
      )
      AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.person_id = pe.id AND p.id <> p_profile_id));
$$;
REVOKE ALL ON FUNCTION private.can_claim_verified_person(uuid, uuid, text, text) FROM PUBLIC, anon, authenticated;

-- User-editable signup metadata is not phone verification.
CREATE OR REPLACE FUNCTION public.handle_new_user_profile() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
DECLARE
  v_role TEXT;
  v_status TEXT;
  v_church_id UUID;
  v_department_id UUID;
  v_raw_church_id TEXT;
  v_raw_dept_id TEXT;
BEGIN
  IF (NEW.raw_user_meta_data->>'role_request' = 'admin') OR (NEW.raw_user_meta_data->>'roleRequest' = 'admin') THEN
    v_role := 'admin';
    v_status := 'pending';
  ELSE
    v_role := 'member';
    v_status := 'none';
  END IF;

  v_raw_church_id := NULLIF(TRIM(NEW.raw_user_meta_data->>'church_id'), '');
  v_raw_dept_id := NULLIF(TRIM(NEW.raw_user_meta_data->>'department_id'), '');
  
  IF (v_raw_church_id IS NOT NULL AND v_raw_church_id <> 'null') THEN
    IF (v_raw_church_id ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') THEN
      SELECT id INTO v_church_id FROM public.churches WHERE id = v_raw_church_id::UUID;
    ELSE
      SELECT id INTO v_church_id FROM public.churches WHERE name = v_raw_church_id LIMIT 1;
    END IF;
  END IF;

  IF (v_raw_dept_id IS NOT NULL AND v_raw_dept_id <> 'null' AND v_raw_dept_id ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') THEN
    v_department_id := v_raw_dept_id::UUID;
  END IF;

  INSERT INTO public.profiles (
    id, full_name, email, role, admin_status, church_id, department_id, phone, is_onboarding_complete
  )
  VALUES (
    NEW.id, 
    COALESCE(NEW.raw_user_meta_data->>'full_name', NEW.raw_user_meta_data->>'fullName', '신규 유저'), 
    NEW.email, v_role, v_status, v_church_id, v_department_id, NULL, false
  )
  ON CONFLICT (id) DO UPDATE SET
    full_name = EXCLUDED.full_name,
    email = EXCLUDED.email,
    admin_status = EXCLUDED.admin_status,
    church_id = COALESCE(EXCLUDED.church_id, profiles.church_id),
    department_id = COALESCE(EXCLUDED.department_id, profiles.department_id),
    phone = COALESCE(EXCLUDED.phone, profiles.phone);

  RETURN NEW;
EXCEPTION 
  WHEN unique_violation THEN
    RAISE EXCEPTION '이미 등록된 휴대폰 번호입니다.';
  WHEN OTHERS THEN
    -- 오류 로그 로그 기록 후에도 유저는 생성되도록 RETURN NEW (단, 에러는 debug_logs에 기록)
    INSERT INTO public.debug_logs (level, message, payload)
    VALUES ('ERROR', 'Profile Trigger Failed: ' || SQLERRM, jsonb_build_object('user_id', NEW.id));
    RETURN NEW;
END;
$_$;
