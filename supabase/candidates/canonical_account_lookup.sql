-- DEV candidate: resolve account/church context from canonical people and
-- memberships.  The retired directory table is intentionally absent here.
-- Apply only after the verified-phone function and the canonical person schema.
BEGIN;

DO $guard$
BEGIN
  IF to_regprocedure('public.phase2_normalize_phone(text)') IS NULL
     OR to_regprocedure('private.has_verified_phone(uuid,text)') IS NULL
     OR to_regprocedure('private.profile_person_has_history(uuid,uuid,uuid)') IS NULL
     OR to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.profiles') IS NULL THEN
    RAISE EXCEPTION
      'canonical_account_lookup requires phase2_normalize_phone, has_verified_phone, people, memberships, and profiles';
  END IF;
END
$guard$;

-- A person's current church is the canonical cache plus currently effective
-- active memberships.  Ended history is deliberately excluded.  A future
-- active membership is included so a person may sign in before its start date.
CREATE OR REPLACE FUNCTION private.canonical_current_person_church(p_person_id uuid)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  WITH cached AS (
    SELECT p.church_id
    FROM public.people AS p
    WHERE p.id = p_person_id
      AND p.church_id IS NOT NULL
  ),
  current_memberships AS (
    SELECT DISTINCT m.church_id
    FROM public.memberships AS m
    WHERE m.person_id = p_person_id
      AND m.status = 'active'
      AND (m.ends_at IS NULL OR m.ends_at > now())
      AND m.church_id IS NOT NULL
  ),
  churches AS (
    SELECT church_id FROM cached
    UNION
    SELECT church_id FROM current_memberships
  )
  SELECT CASE
    WHEN count(*) = 1 THEN (array_agg(church_id ORDER BY church_id))[1]
    ELSE NULL
  END
  FROM churches;
$function$;

ALTER FUNCTION private.canonical_current_person_church(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION private.canonical_current_person_church(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON FUNCTION private.canonical_current_person_church(uuid) IS
  'Canonical current church for account matching. people.church_id is retained for graduated/no-active-history users; active memberships from another church make the result ambiguous. Future active memberships are eligible, ended history is not.';

-- The groups RLS compatibility hook returns a church only for an explicitly
-- linked person or for one unlinked, verified, unique canonical match.
CREATE OR REPLACE FUNCTION public.get_my_matched_church_id()
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_person_count bigint;
  v_church_count bigint;
  v_church_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT p.*
  INTO v_profile
  FROM public.profiles AS p
  WHERE p.id = v_user_id;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  -- An existing explicit person link does not require an active membership.
  -- A duplicate account link is unsafe, so fail closed until it is reviewed.
  IF v_profile.person_id IS NOT NULL THEN
    IF EXISTS (
      SELECT 1
      FROM public.profiles AS other
      WHERE other.person_id = v_profile.person_id
        AND other.id <> v_user_id
    ) OR EXISTS (
      SELECT 1
      FROM public.people AS person
      WHERE person.id = v_profile.person_id
        AND person.primary_profile_id IS NOT NULL
        AND person.primary_profile_id <> v_user_id
    ) THEN
      RETURN NULL;
    END IF;
    RETURN private.canonical_current_person_church(v_profile.person_id);
  END IF;

  -- An unlinked onboarding profile may receive a church context only after
  -- possession of the exact submitted phone has been verified.
  IF v_profile.phone IS NULL
     OR btrim(coalesce(v_profile.full_name, '')) = ''
     OR NOT private.has_verified_phone(v_user_id, v_profile.phone) THEN
    RETURN NULL;
  END IF;

  SELECT
    count(DISTINCT matched_candidate.person_id),
    count(DISTINCT matched_candidate.church_id),
    (array_agg(matched_candidate.church_id ORDER BY matched_candidate.church_id))[1]
  INTO v_person_count, v_church_count, v_church_id
  FROM (
    SELECT
      pe.id AS person_id,
      CASE WHEN pe.primary_profile_id IS NULL
        AND NOT EXISTS (SELECT 1 FROM public.profiles linked WHERE linked.person_id = pe.id)
        THEN private.canonical_current_person_church(pe.id) ELSE NULL END AS church_id
    FROM public.people AS pe
    WHERE pe.normalized_phone = public.phase2_normalize_phone(v_profile.phone)
      AND btrim(coalesce(pe.display_name, '')) = btrim(v_profile.full_name)
  ) AS matched_candidate;

  IF v_person_count = 1 AND v_church_count = 1 THEN
    RETURN v_church_id;
  END IF;
  RETURN NULL;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_matched_church_id()
  FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_my_matched_church_id()
  TO anon, authenticated, service_role;

-- Verified phone possession and an exact canonical name/phone match are both
-- required.  The caller's church must agree with the canonical current church;
-- ended memberships from an old church do not establish a conflict by
-- themselves.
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
      JOIN public.profiles AS actor
        ON actor.id = p_profile_id
      WHERE pe.id = p_person_id
        AND (pe.primary_profile_id IS NULL OR pe.primary_profile_id = p_profile_id)
        AND pe.normalized_phone = public.phase2_normalize_phone(p_phone)
        AND btrim(coalesce(pe.display_name, '')) = btrim(coalesce(p_name, ''))
        AND (
          actor.church_id IS NULL
          OR private.canonical_current_person_church(pe.id) = actor.church_id
        )
        AND NOT EXISTS (
          SELECT 1
          FROM public.profiles AS linked
          WHERE linked.person_id = pe.id
            AND linked.id <> p_profile_id
        )
        -- A duplicate exact identity cannot be auto-selected.  A duplicate
        -- already owned by this same profile is the provisional row produced
        -- during onboarding and is safe to collapse in the caller's workflow.
        AND NOT EXISTS (
          SELECT 1
          FROM public.people AS other
          WHERE other.id <> pe.id
            AND other.normalized_phone = public.phase2_normalize_phone(p_phone)
            AND btrim(coalesce(other.display_name, '')) = btrim(coalesce(p_name, ''))
            AND other.primary_profile_id IS DISTINCT FROM p_profile_id
        )
    );
$function$;

REVOKE ALL ON FUNCTION private.can_claim_verified_person(uuid, uuid, text, text)
  FROM PUBLIC, anon, authenticated;

-- Account lookup retains the established result shape and messages while
-- deriving every person candidate from profiles/people/memberships.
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
STABLE
SECURITY DEFINER
SET search_path = ''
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
     AND (v_user_id IS NULL OR NOT private.has_verified_phone(v_user_id, p_phone)) THEN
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
      AND (
        (p.person_id IS NULL AND p.church_id = p_church_id)
        OR (
          p.person_id IS NOT NULL
          AND private.canonical_current_person_church(p.person_id) = p_church_id
        )
      )
      AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
      AND btrim(coalesce(p.full_name, '')) <> v_full_name
  ) OR EXISTS (
    SELECT 1
    FROM public.people AS pe
    WHERE private.canonical_current_person_church(pe.id) = p_church_id
      AND pe.normalized_phone = v_normalized_phone
      AND btrim(coalesce(pe.display_name, '')) <> v_full_name
  ) THEN
    RETURN QUERY SELECT
      true,
      NULL::text,
      '인증된 전화번호가 다른 이름의 기존 성도 정보와 연결되어 있습니다. 교회 관리자에게 성도 정보를 확인해 주세요.'::text;
    RETURN;
  END IF;

  -- An exact identity that has more than one canonical person, or a matching
  -- profile whose current church is itself ambiguous, is never auto-selected.
  IF (
    SELECT count(*)
    FROM public.people AS pe
    WHERE pe.normalized_phone = v_normalized_phone
      AND btrim(coalesce(pe.display_name, '')) = v_full_name
  ) > 1
  OR EXISTS (
    SELECT 1
    FROM public.profiles AS p
    WHERE (v_user_id IS NULL OR p.id <> v_user_id)
      AND p.person_id IS NOT NULL
      AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
      AND btrim(coalesce(p.full_name, '')) = v_full_name
      AND private.canonical_current_person_church(p.person_id) IS NULL
  ) THEN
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
      (p.person_id IS NULL AND p.church_id = p_church_id)
      OR (
        p.person_id IS NOT NULL
        AND private.canonical_current_person_church(p.person_id) = p_church_id
      )
    )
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
    WHERE p.person_id IS NOT NULL
      AND (v_user_id IS NULL OR p.id <> v_user_id)
      AND private.canonical_current_person_church(p.person_id) = p_church_id
      AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
      AND btrim(coalesce(p.full_name, '')) = v_full_name

    UNION

    SELECT pe.id
    FROM public.people AS pe
    WHERE private.canonical_current_person_church(pe.id) = p_church_id
      AND pe.normalized_phone = v_normalized_phone
      AND btrim(coalesce(pe.display_name, '')) = v_full_name
  ),
  distinct_candidates AS (
    SELECT DISTINCT person_id
    FROM candidate_people
    WHERE person_id IS NOT NULL
  )
  SELECT
    count(*),
    (array_agg(person_id ORDER BY person_id::text))[1]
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
        p.person_id IS NULL
        AND p.church_id = p_church_id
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

-- Admin request submission uses the same canonical matching boundary as the
-- read lookup and independently enforces verified phone possession.
CREATE OR REPLACE FUNCTION public.submit_admin_request(
  p_full_name text,
  p_church_id uuid,
  p_department_id uuid,
  p_phone text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_email text := auth.jwt() ->> 'email';
  v_full_name text := btrim(coalesce(p_full_name, ''));
  v_normalized_phone text := public.phase2_normalize_phone(p_phone);
  v_actor_person_id uuid;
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

  IF NOT EXISTS (
    SELECT 1
    FROM public.departments AS d
    WHERE d.id = p_department_id
      AND d.church_id = p_church_id
  ) THEN
    RAISE EXCEPTION '선택한 부서가 교회에 속하지 않습니다.';
  END IF;

  IF v_normalized_phone IS NULL OR length(v_normalized_phone) < 10 THEN
    RAISE EXCEPTION '올바른 휴대폰 번호를 입력해 주세요.';
  END IF;

  IF coalesce(auth.role(), '') <> 'service_role'
     AND NOT private.has_verified_phone(v_user_id, p_phone) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Verify phone ownership before submitting an administrator request.';
  END IF;

  SELECT p.person_id
  INTO v_actor_person_id
  FROM public.profiles AS p
  WHERE p.id = v_user_id;

  -- An existing explicit person link cannot be moved to a different church by
  -- an admin-request upsert.  A dedicated transfer workflow owns that change.
  IF v_actor_person_id IS NOT NULL
     AND private.canonical_current_person_church(v_actor_person_id) IS DISTINCT FROM p_church_id THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = '현재 계정의 교회 소속을 확인할 수 없습니다.';
  END IF;

  -- Same phone but a different canonical name in the selected current church
  -- is ambiguous and must be reviewed by an administrator.
  SELECT btrim(coalesce(p.full_name, ''))
  INTO v_conflicting_name
  FROM public.profiles AS p
  WHERE p.id <> v_user_id
    AND (
      (p.person_id IS NULL AND p.church_id = p_church_id)
      OR (
        p.person_id IS NOT NULL
        AND private.canonical_current_person_church(p.person_id) = p_church_id
      )
    )
    AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
    AND btrim(coalesce(p.full_name, '')) <> v_full_name
  LIMIT 1;

  IF v_conflicting_name IS NOT NULL THEN
    RAISE EXCEPTION '인증된 전화번호가 다른 이름의 기존 계정과 연결되어 있습니다. 교회 관리자에게 계정 확인을 요청해 주세요.';
  END IF;

  SELECT pe.display_name
  INTO v_conflicting_name
  FROM public.people AS pe
  WHERE private.canonical_current_person_church(pe.id) = p_church_id
    AND pe.normalized_phone = v_normalized_phone
    AND btrim(coalesce(pe.display_name, '')) <> v_full_name
  LIMIT 1;

  IF v_conflicting_name IS NOT NULL THEN
    RAISE EXCEPTION '인증된 전화번호가 다른 이름의 기존 성도 정보와 연결되어 있습니다. 교회 관리자에게 성도 정보를 확인해 주세요.';
  END IF;

  -- Do not let one valid-looking row win when another exact identity is
  -- duplicated or has an ambiguous current church.
  IF (
    SELECT count(*)
    FROM public.people AS pe
    WHERE pe.normalized_phone = v_normalized_phone
      AND btrim(coalesce(pe.display_name, '')) = v_full_name
  ) > 1
  OR EXISTS (
    SELECT 1
    FROM public.profiles AS p
    WHERE p.id <> v_user_id
      AND p.person_id IS NOT NULL
      AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
      AND btrim(coalesce(p.full_name, '')) = v_full_name
      AND private.canonical_current_person_church(p.person_id) IS NULL
  ) THEN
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
      (p.person_id IS NULL AND p.church_id = p_church_id)
      OR (
        p.person_id IS NOT NULL
        AND private.canonical_current_person_church(p.person_id) = p_church_id
      )
    )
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
    WHERE p.id <> v_user_id
      AND p.person_id IS NOT NULL
      AND private.canonical_current_person_church(p.person_id) = p_church_id
      AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
      AND btrim(coalesce(p.full_name, '')) = v_full_name

    UNION

    SELECT pe.id
    FROM public.people AS pe
    WHERE private.canonical_current_person_church(pe.id) = p_church_id
      AND pe.normalized_phone = v_normalized_phone
      AND btrim(coalesce(pe.display_name, '')) = v_full_name
  ),
  distinct_candidates AS (
    SELECT DISTINCT person_id
    FROM candidate_people
    WHERE person_id IS NOT NULL
  )
  SELECT
    count(*),
    (array_agg(person_id ORDER BY person_id::text))[1]
  INTO v_candidate_count, v_existing_person_id
  FROM distinct_candidates;

  IF v_candidate_count > 1 THEN
    RAISE EXCEPTION '동일한 이름과 전화번호의 성도 정보가 여러 개입니다. 교회 관리자에게 성도 정보를 확인해 달라고 요청해 주세요.';
  END IF;

  -- A profile may already own a provisional person used by personal space.
  -- Never replace that identity automatically when it has canonical history;
  -- a reviewed, data-preserving transfer must perform the merge separately.
  IF v_actor_person_id IS NOT NULL
     AND v_existing_person_id IS NOT NULL
     AND v_actor_person_id IS DISTINCT FROM v_existing_person_id
     AND private.profile_person_has_history(v_actor_person_id, v_user_id, p_church_id) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = '현재 계정의 기존 사람 기록을 자동으로 다른 사람에 연결할 수 없습니다.';
  END IF;

  -- Do not create a second profile link even when the old profile has no
  -- identity row.  primary_profile_id is checked independently for orphaned
  -- or partially migrated account rows.
  IF v_existing_person_id IS NOT NULL
     AND (
       EXISTS (
         SELECT 1
         FROM public.profiles AS p
         WHERE p.person_id = v_existing_person_id
           AND p.id <> v_user_id
       )
       OR EXISTS (
         SELECT 1
         FROM public.people AS pe
         WHERE pe.id = v_existing_person_id
           AND pe.primary_profile_id IS NOT NULL
           AND pe.primary_profile_id <> v_user_id
       )
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = '성도 정보가 이미 다른 계정에 연결되어 있습니다.';
  END IF;

  -- A duplicate phone profile is retained as the owner of that phone value;
  -- this request can still be recorded, but it does not overwrite the other
  -- profile's unique phone field.
  SELECT p.id
  INTO v_existing_phone_profile_id
  FROM public.profiles AS p
  WHERE p.id <> v_user_id
    AND public.phase2_normalize_phone(p.phone) = v_normalized_phone
    AND (
      (v_existing_person_id IS NOT NULL AND p.person_id = v_existing_person_id)
      OR (
        p.person_id IS NULL
        AND p.church_id = p_church_id
        AND btrim(coalesce(p.full_name, '')) = v_full_name
      )
    )
  ORDER BY CASE WHEN p.person_id = v_existing_person_id THEN 0 ELSE 1 END,
           p.created_at ASC NULLS LAST
  LIMIT 1;

  INSERT INTO public.profiles (
    id,
    person_id,
    full_name,
    email,
    role,
    admin_status,
    church_id,
    department_id,
    phone,
    is_onboarding_complete
  )
  VALUES (
    v_user_id,
    v_existing_person_id,
    v_full_name,
    v_email,
    'admin',
    'pending',
    p_church_id,
    p_department_id,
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
    SET primary_profile_id = coalesce(primary_profile_id, v_user_id),
        updated_at = now()
    WHERE id = v_existing_person_id;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.submit_admin_request(text, uuid, uuid, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_admin_request(text, uuid, uuid, text)
  TO authenticated, service_role;

COMMIT;
