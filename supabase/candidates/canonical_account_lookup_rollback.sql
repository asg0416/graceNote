-- Guarded rollback for canonical_account_lookup.sql.
-- This restores the immediately preceding DEV definitions, including their
-- member_directory reads.  It is for an isolated local rollback only.
BEGIN;

DROP FUNCTION IF EXISTS private.canonical_current_person_church(uuid);

CREATE OR REPLACE FUNCTION public.get_my_matched_church_id()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_phone text;
  v_church_id uuid;
BEGIN
  SELECT phone
  INTO v_phone
  FROM public.profiles
  WHERE id = auth.uid();

  IF v_phone IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT church_id
  INTO v_church_id
  FROM public.member_directory
  WHERE phone = v_phone
  LIMIT 1;

  RETURN v_church_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_matched_church_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_my_matched_church_id()
  TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.can_claim_verified_person(
  p_person_id uuid,
  p_profile_id uuid,
  p_name text,
  p_phone text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT p_profile_id = auth.uid()
    AND private.has_verified_phone(p_profile_id, p_phone)
    AND EXISTS (
      SELECT 1
      FROM public.people AS pe
      WHERE pe.id = p_person_id
        AND (pe.primary_profile_id IS NULL OR pe.primary_profile_id = p_profile_id)
        AND (
          (
            pe.normalized_phone = public.phase2_normalize_phone(p_phone)
            AND btrim(pe.display_name) = btrim(p_name)
          )
          OR EXISTS (
            SELECT 1
            FROM public.member_directory AS md
            WHERE md.person_id = pe.id
              AND md.church_id = pe.church_id
              AND public.phase2_normalize_phone(md.phone) = public.phase2_normalize_phone(p_phone)
              AND btrim(md.full_name) = btrim(p_name)
          )
        )
        AND NOT EXISTS (
          SELECT 1
          FROM public.profiles AS p
          WHERE p.person_id = pe.id
            AND p.id <> p_profile_id
        )
    );
$function$;

REVOKE ALL ON FUNCTION private.can_claim_verified_person(uuid, uuid, text, text)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.check_admin_existing_login(
  p_full_name text,
  p_church_id uuid,
  p_phone text
)
RETURNS TABLE (
  p_exists boolean,
  p_provider text,
  p_message text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_full_name text := btrim(coalesce(p_full_name, ''));
  v_normalized_phone text := public.phase2_normalize_phone(p_phone);
  v_existing_person_id uuid;
  v_candidate_count integer := 0;
  v_existing_login_provider text;
BEGIN
  IF coalesce(auth.role(), '') <> 'service_role'
     AND (auth.uid() IS NULL OR NOT private.has_verified_phone(auth.uid(), p_phone)) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Verify phone ownership before looking up an account.';
  END IF;

  IF v_full_name = ''
     OR p_church_id IS NULL
     OR v_normalized_phone IS NULL
     OR length(v_normalized_phone) < 10 THEN
    RETURN QUERY SELECT false, NULL::text, NULL::text;
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.profiles AS p
    WHERE (v_user_id IS NULL OR p.id <> v_user_id)
      AND p.church_id = p_church_id
      AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
      AND btrim(coalesce(p.full_name, '')) <> v_full_name
  ) OR EXISTS (
    SELECT 1
    FROM public.member_directory AS md
    WHERE md.church_id = p_church_id
      AND public.phase2_normalize_phone(md.phone) = v_normalized_phone
      AND btrim(coalesce(md.full_name, '')) <> v_full_name
  ) OR EXISTS (
    SELECT 1
    FROM public.people AS pe
    WHERE pe.church_id = p_church_id
      AND pe.normalized_phone = v_normalized_phone
      AND btrim(coalesce(pe.display_name, '')) <> v_full_name
  ) THEN
    RETURN QUERY SELECT
      true,
      NULL::text,
      '인증된 전화번호가 다른 이름의 기존 성도 정보와 연결되어 있습니다. 교회 관리자에게 성도 정보를 확인해 주세요.'::text;
    RETURN;
  END IF;

  SELECT CASE
    WHEN count(*) FILTER (WHERE i.provider = 'email') > 0 THEN '이메일'
    WHEN count(*) FILTER (WHERE i.provider = 'kakao') > 0 THEN '카카오'
    WHEN count(*) FILTER (WHERE i.provider = 'google') > 0 THEN 'Google'
    WHEN count(*) > 0 THEN '기존 로그인'
    ELSE NULL
  END
  INTO v_existing_login_provider
  FROM public.profiles AS p
  JOIN auth.identities AS i ON i.user_id = p.id
  WHERE (v_user_id IS NULL OR p.id <> v_user_id)
    AND p.church_id = p_church_id
    AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
    AND btrim(coalesce(p.full_name, '')) = v_full_name;

  IF v_existing_login_provider IS NOT NULL THEN
    RETURN QUERY SELECT
      true,
      v_existing_login_provider,
      format('이미 %s 계정으로 가입되어 있습니다. 기존에 가입한 방식으로 로그인해 주세요.', v_existing_login_provider);
    RETURN;
  END IF;

  WITH candidate_people AS (
    SELECT p.person_id
    FROM public.profiles AS p
    WHERE p.church_id = p_church_id
      AND (v_user_id IS NULL OR p.id <> v_user_id)
      AND p.person_id IS NOT NULL
      AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
      AND btrim(coalesce(p.full_name, '')) = v_full_name

    UNION

    SELECT md.person_id
    FROM public.member_directory AS md
    WHERE md.church_id = p_church_id
      AND md.person_id IS NOT NULL
      AND public.phase2_normalize_phone(md.phone) = v_normalized_phone
      AND btrim(coalesce(md.full_name, '')) = v_full_name

    UNION

    SELECT pe.id
    FROM public.people AS pe
    WHERE pe.church_id = p_church_id
      AND pe.normalized_phone = v_normalized_phone
      AND btrim(coalesce(pe.display_name, '')) = v_full_name
  ),
  distinct_candidates AS (
    SELECT DISTINCT person_id
    FROM candidate_people
    WHERE person_id IS NOT NULL
  )
  SELECT count(*), (array_agg(person_id ORDER BY person_id::text))[1]
  INTO v_candidate_count, v_existing_person_id
  FROM distinct_candidates;

  IF v_candidate_count > 1 THEN
    RETURN QUERY SELECT
      true,
      NULL::text,
      '동일한 이름과 전화번호의 성도 정보가 여러 개입니다. 교회 관리자에게 성도 정보를 확인해 달라고 요청해 주세요.'::text;
    RETURN;
  END IF;

  SELECT CASE
    WHEN count(*) FILTER (WHERE i.provider = 'email') > 0 THEN '이메일'
    WHEN count(*) FILTER (WHERE i.provider = 'kakao') > 0 THEN '카카오'
    WHEN count(*) FILTER (WHERE i.provider = 'google') > 0 THEN 'Google'
    WHEN count(*) > 0 THEN '기존 로그인'
    ELSE NULL
  END
  INTO v_existing_login_provider
  FROM public.profiles AS p
  JOIN auth.identities AS i ON i.user_id = p.id
  WHERE (v_user_id IS NULL OR p.id <> v_user_id)
    AND (
      (v_existing_person_id IS NOT NULL AND p.person_id = v_existing_person_id)
      OR (
        p.church_id = p_church_id
        AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
        AND btrim(coalesce(p.full_name, '')) = v_full_name
      )
    );

  IF v_existing_login_provider IS NOT NULL THEN
    RETURN QUERY SELECT
      true,
      v_existing_login_provider,
      format('이미 %s 계정으로 가입되어 있습니다. 기존에 가입한 방식으로 로그인해 주세요.', v_existing_login_provider);
    RETURN;
  END IF;

  RETURN QUERY SELECT false, NULL::text, NULL::text;
END;
$function$;

REVOKE ALL ON FUNCTION public.check_admin_existing_login(text, uuid, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.check_admin_existing_login(text, uuid, text)
  TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.submit_admin_request(
  p_full_name text,
  p_church_id uuid,
  p_department_id uuid,
  p_phone text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_email text := auth.jwt() ->> 'email';
  v_full_name text := btrim(coalesce(p_full_name, ''));
  v_normalized_phone text := public.phase2_normalize_phone(p_phone);
  v_existing_person_id uuid;
  v_existing_phone_profile_id uuid;
  v_existing_login_profile_id uuid;
  v_existing_login_provider text;
  v_candidate_count integer := 0;
  v_conflicting_name text;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION '로그인이 필요합니다.';
  END IF;

  IF v_full_name = '' THEN
    RAISE EXCEPTION '관리자 성함을 입력해 주세요.';
  END IF;

  IF p_church_id IS NULL THEN
    RAISE EXCEPTION '관리할 교회를 선택해 주세요.';
  END IF;

  IF p_department_id IS NULL THEN
    RAISE EXCEPTION '관리할 부서를 선택해 주세요.';
  END IF;

  IF v_normalized_phone IS NULL OR length(v_normalized_phone) < 10 THEN
    RAISE EXCEPTION '올바른 휴대폰 번호를 입력해 주세요.';
  END IF;

  SELECT p.full_name
  INTO v_conflicting_name
  FROM public.profiles AS p
  WHERE p.church_id = p_church_id
    AND p.id <> v_user_id
    AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
    AND btrim(coalesce(p.full_name, '')) <> v_full_name
  LIMIT 1;

  IF v_conflicting_name IS NOT NULL THEN
    RAISE EXCEPTION '인증된 전화번호가 다른 이름의 기존 계정과 연결되어 있습니다. 교회 관리자에게 계정 확인을 요청해 주세요.';
  END IF;

  SELECT md.full_name
  INTO v_conflicting_name
  FROM public.member_directory AS md
  WHERE md.church_id = p_church_id
    AND public.phase2_normalize_phone(md.phone) = v_normalized_phone
    AND btrim(coalesce(md.full_name, '')) <> v_full_name
  LIMIT 1;

  IF v_conflicting_name IS NOT NULL THEN
    RAISE EXCEPTION '인증된 전화번호가 다른 이름의 기존 성도 정보와 연결되어 있습니다. 교회 관리자에게 성도 정보를 확인해 주세요.';
  END IF;

  SELECT pe.display_name
  INTO v_conflicting_name
  FROM public.people AS pe
  WHERE pe.church_id = p_church_id
    AND pe.normalized_phone = v_normalized_phone
    AND btrim(coalesce(pe.display_name, '')) <> v_full_name
  LIMIT 1;

  IF v_conflicting_name IS NOT NULL THEN
    RAISE EXCEPTION '인증된 전화번호가 다른 이름의 기존 성도 정보와 연결되어 있습니다. 교회 관리자에게 성도 정보를 확인해 주세요.';
  END IF;

  SELECT
    p.id,
    CASE
      WHEN bool_or(i.provider = 'email') THEN '이메일'
      WHEN bool_or(i.provider = 'kakao') THEN '카카오'
      WHEN bool_or(i.provider = 'google') THEN 'Google'
      ELSE '기존 로그인'
    END
  INTO v_existing_login_profile_id, v_existing_login_provider
  FROM public.profiles AS p
  JOIN auth.identities AS i ON i.user_id = p.id
  WHERE p.id <> v_user_id
    AND p.church_id = p_church_id
    AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
    AND btrim(coalesce(p.full_name, '')) = v_full_name
  GROUP BY p.id, p.created_at
  ORDER BY p.created_at ASC NULLS LAST
  LIMIT 1;

  IF v_existing_login_profile_id IS NOT NULL THEN
    RAISE EXCEPTION '이미 % 계정으로 가입되어 있습니다. 기존에 가입한 방식으로 로그인해 주세요.', v_existing_login_provider;
  END IF;

  WITH candidate_people AS (
    SELECT p.person_id
    FROM public.profiles AS p
    WHERE p.church_id = p_church_id
      AND p.id <> v_user_id
      AND p.person_id IS NOT NULL
      AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
      AND btrim(coalesce(p.full_name, '')) = v_full_name

    UNION

    SELECT md.person_id
    FROM public.member_directory AS md
    WHERE md.church_id = p_church_id
      AND md.person_id IS NOT NULL
      AND public.phase2_normalize_phone(md.phone) = v_normalized_phone
      AND btrim(coalesce(md.full_name, '')) = v_full_name

    UNION

    SELECT pe.id
    FROM public.people AS pe
    WHERE pe.church_id = p_church_id
      AND pe.normalized_phone = v_normalized_phone
      AND btrim(coalesce(pe.display_name, '')) = v_full_name
  ),
  distinct_candidates AS (
    SELECT DISTINCT person_id
    FROM candidate_people
    WHERE person_id IS NOT NULL
  )
  SELECT count(*), (array_agg(person_id ORDER BY person_id::text))[1]
  INTO v_candidate_count, v_existing_person_id
  FROM distinct_candidates;

  IF v_candidate_count > 1 THEN
    RAISE EXCEPTION '동일한 이름과 전화번호의 성도 정보가 여러 개입니다. 교회 관리자에게 성도 정보를 확인해 달라고 요청해 주세요.';
  END IF;

  SELECT
    p.id,
    CASE
      WHEN bool_or(i.provider = 'email') THEN '이메일'
      WHEN bool_or(i.provider = 'kakao') THEN '카카오'
      WHEN bool_or(i.provider = 'google') THEN 'Google'
      ELSE '기존 로그인'
    END
  INTO v_existing_login_profile_id, v_existing_login_provider
  FROM public.profiles AS p
  JOIN auth.identities AS i ON i.user_id = p.id
  WHERE p.id <> v_user_id
    AND (
      (v_existing_person_id IS NOT NULL AND p.person_id = v_existing_person_id)
      OR (
        p.church_id = p_church_id
        AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
        AND btrim(coalesce(p.full_name, '')) = v_full_name
      )
    )
  GROUP BY p.id, p.created_at
  ORDER BY p.created_at ASC NULLS LAST
  LIMIT 1;

  IF v_existing_login_profile_id IS NOT NULL THEN
    RAISE EXCEPTION '이미 % 계정으로 가입되어 있습니다. 기존에 가입한 방식으로 로그인해 주세요.', v_existing_login_provider;
  END IF;

  SELECT p.id
  INTO v_existing_phone_profile_id
  FROM public.profiles AS p
  WHERE p.id <> v_user_id
    AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
    AND (
      (v_existing_person_id IS NOT NULL AND p.person_id = v_existing_person_id)
      OR (
        p.church_id = p_church_id
        AND btrim(coalesce(p.full_name, '')) = v_full_name
      )
    )
  ORDER BY CASE WHEN p.person_id = v_existing_person_id THEN 0 ELSE 1 END,
           p.created_at ASC NULLS LAST
  LIMIT 1;

  INSERT INTO public.profiles (
    id, person_id, full_name, email, role, admin_status, church_id,
    department_id, phone, is_onboarding_complete
  )
  VALUES (
    v_user_id, v_existing_person_id, v_full_name, v_email, 'admin', 'pending',
    p_church_id, p_department_id,
    CASE WHEN v_existing_phone_profile_id IS NULL THEN v_normalized_phone ELSE NULL END,
    false
  )
  ON CONFLICT (id) DO UPDATE SET
    person_id = coalesce(v_existing_person_id, public.profiles.person_id),
    full_name = excluded.full_name,
    email = coalesce(excluded.email, public.profiles.email),
    role = 'admin',
    admin_status = 'pending',
    church_id = excluded.church_id,
    department_id = excluded.department_id,
    phone = CASE
      WHEN v_existing_phone_profile_id IS NULL THEN excluded.phone
      ELSE public.profiles.phone
    END;

  IF v_existing_person_id IS NOT NULL THEN
    UPDATE public.people
    SET primary_profile_id = coalesce(primary_profile_id, v_user_id), updated_at = now()
    WHERE id = v_existing_person_id;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.submit_admin_request(text, uuid, uuid, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_admin_request(text, uuid, uuid, text)
  TO authenticated, service_role;

COMMIT;
