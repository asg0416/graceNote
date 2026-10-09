-- DEV: account hints require verified phone ownership; server callers remain supported.
BEGIN;
CREATE OR REPLACE FUNCTION public.check_admin_existing_login(p_full_name text, p_church_id uuid, p_phone text)
 RETURNS TABLE(p_exists boolean, p_provider text, p_message text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_full_name text := btrim(coalesce(p_full_name, ''));
  v_normalized_phone text := public.phase2_normalize_phone(p_phone);
  v_existing_person_id uuid;
  v_candidate_count integer := 0;
  v_existing_login_provider text;
begin
  if coalesce(auth.role(),'') <> 'service_role' and (
    auth.uid() is null or not private.has_verified_phone(auth.uid(),p_phone)
  ) then
    raise exception using errcode='42501', message='Verify phone ownership before looking up an account.';
  end if;
  if v_full_name = '' or p_church_id is null or v_normalized_phone is null or length(v_normalized_phone) < 10 then
    return query select false, null::text, null::text;
    return;
  end if;

  if exists (
    select 1
    from public.profiles p
    where (v_user_id is null or p.id <> v_user_id)
      and p.church_id = $2
      and public.phase2_normalize_phone(p.phone) = v_normalized_phone
      and btrim(coalesce(p.full_name, '')) <> v_full_name
  ) or exists (
    select 1
    from public.member_directory md
    where md.church_id = $2
      and public.phase2_normalize_phone(md.phone) = v_normalized_phone
      and btrim(coalesce(md.full_name, '')) <> v_full_name
  ) or exists (
    select 1
    from public.people pe
    where pe.church_id = $2
      and pe.normalized_phone = v_normalized_phone
      and btrim(coalesce(pe.display_name, '')) <> v_full_name
  ) then
    return query select
      true,
      null::text,
      '인증된 전화번호가 다른 이름의 기존 성도 정보와 연결되어 있습니다. 교회 관리자에게 성도 정보를 확인해 주세요.'::text;
    return;
  end if;

  -- Match the app behavior: after phone verification, tell the user to use
  -- the already registered login method before attempting any admin request.
  select
    case
      when count(*) filter (where i.provider = 'email') > 0 then '이메일'
      when count(*) filter (where i.provider = 'kakao') > 0 then '카카오'
      when count(*) filter (where i.provider = 'google') > 0 then 'Google'
      when count(*) > 0 then '기존 로그인'
      else null
    end
  into v_existing_login_provider
  from public.profiles p
  join auth.identities i on i.user_id = p.id
  where (v_user_id is null or p.id <> v_user_id)
    and p.church_id = $2
    and public.phase2_normalize_phone(p.phone) = v_normalized_phone
    and btrim(coalesce(p.full_name, '')) = v_full_name;

  if v_existing_login_provider is not null then
    return query select
      true,
      v_existing_login_provider,
      format('이미 %s 계정으로 가입되어 있습니다. 기존에 가입한 방식으로 로그인해 주세요.', v_existing_login_provider);
    return;
  end if;

  with candidate_people as (
    select p.person_id
    from public.profiles p
    where p.church_id = $2
      and (v_user_id is null or p.id <> v_user_id)
      and p.person_id is not null
      and public.phase2_normalize_phone(p.phone) = v_normalized_phone
      and btrim(coalesce(p.full_name, '')) = v_full_name

    union

    select md.person_id
    from public.member_directory md
    where md.church_id = $2
      and md.person_id is not null
      and public.phase2_normalize_phone(md.phone) = v_normalized_phone
      and btrim(coalesce(md.full_name, '')) = v_full_name

    union

    select pe.id
    from public.people pe
    where pe.church_id = $2
      and pe.normalized_phone = v_normalized_phone
      and btrim(coalesce(pe.display_name, '')) = v_full_name
  ),
  distinct_candidates as (
    select distinct person_id
    from candidate_people
    where person_id is not null
  )
  select count(*), (array_agg(person_id order by person_id::text))[1]
  into v_candidate_count, v_existing_person_id
  from distinct_candidates;

  if v_candidate_count > 1 then
    return query select
      true,
      null::text,
      '동일한 이름과 전화번호의 성도 정보가 여러 개입니다. 교회 관리자에게 성도 정보를 확인해 달라고 요청해 주세요.'::text;
    return;
  end if;

  select
    case
      when count(*) filter (where i.provider = 'email') > 0 then '이메일'
      when count(*) filter (where i.provider = 'kakao') > 0 then '카카오'
      when count(*) filter (where i.provider = 'google') > 0 then 'Google'
      when count(*) > 0 then '기존 로그인'
      else null
    end
  into v_existing_login_provider
  from public.profiles p
  join auth.identities i on i.user_id = p.id
  where (v_user_id is null or p.id <> v_user_id)
    and (
      (v_existing_person_id is not null and p.person_id = v_existing_person_id)
      or (
        p.church_id = $2
        and public.phase2_normalize_phone(p.phone) = v_normalized_phone
        and btrim(coalesce(p.full_name, '')) = v_full_name
      )
    );

  if v_existing_login_provider is not null then
    return query select
      true,
      v_existing_login_provider,
      format('이미 %s 계정으로 가입되어 있습니다. 기존에 가입한 방식으로 로그인해 주세요.', v_existing_login_provider);
    return;
  end if;

  return query select false, null::text, null::text;
end;
$function$;
CREATE OR REPLACE FUNCTION public.check_phone_exists(p_phone text, p_user_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(p_exists boolean, p_masked_email text, p_full_name text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
    IF coalesce(auth.role(),'') <> 'service_role' AND (
      auth.uid() IS NULL OR NOT private.has_verified_phone(auth.uid(),p_phone)
      OR (p_user_id IS NOT NULL AND p_user_id <> auth.uid())
    ) THEN
      RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Verify phone ownership before looking up an account.';
    END IF;
    RETURN QUERY
    SELECT 
        TRUE,
        public.mask_email(email),
        full_name
    FROM public.profiles
    WHERE phone = p_phone
      AND (p_user_id IS NULL OR id <> p_user_id)
    LIMIT 1;
    
    IF NOT FOUND THEN
        RETURN QUERY SELECT FALSE, NULL::TEXT, NULL::TEXT;
    END IF;
END;
$function$;
REVOKE ALL ON FUNCTION public.check_phone_exists(text,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.check_phone_exists(text,uuid) TO authenticated,service_role;
REVOKE ALL ON FUNCTION public.check_admin_existing_login(text,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.check_admin_existing_login(text,uuid,text) TO authenticated,service_role;
COMMIT;
