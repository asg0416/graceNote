-- DEV policy consent records. This draft is not an assertion of legal publication readiness.
BEGIN;
CREATE TABLE IF NOT EXISTS public.service_policy_versions (
 version text PRIMARY KEY,
 is_current boolean NOT NULL DEFAULT false,
 minimum_age integer NOT NULL CHECK(minimum_age >= 14),
 publication_ready boolean NOT NULL DEFAULT false,
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS service_policy_one_current ON public.service_policy_versions(is_current) WHERE is_current;
ALTER TABLE public.service_policy_versions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.service_policy_versions FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.service_policy_versions TO anon,authenticated;
DROP POLICY IF EXISTS "Public policy version" ON public.service_policy_versions;
CREATE POLICY "Public policy version" ON public.service_policy_versions FOR SELECT TO anon,authenticated USING(true);
INSERT INTO public.service_policy_versions(version,is_current,minimum_age,publication_ready)
 VALUES('2026-09-07-draft.1',true,14,false) ON CONFLICT(version) DO NOTHING;
CREATE TABLE IF NOT EXISTS public.user_policy_consents (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 policy_version text NOT NULL REFERENCES public.service_policy_versions(version),
 age_confirmed boolean NOT NULL CHECK(age_confirmed),
 terms_accepted boolean NOT NULL CHECK(terms_accepted),
 privacy_accepted boolean NOT NULL CHECK(privacy_accepted),
 sensitive_accepted boolean NOT NULL DEFAULT false,
 ai_accepted boolean NOT NULL DEFAULT false,
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS user_policy_consents_latest ON public.user_policy_consents(user_id,recorded_at DESC,id);
ALTER TABLE public.user_policy_consents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.user_policy_consents FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.user_policy_consents TO authenticated;
DROP POLICY IF EXISTS "Own consent history" ON public.user_policy_consents;
CREATE POLICY "Own consent history" ON public.user_policy_consents FOR SELECT TO authenticated USING(user_id=(select auth.uid()));
CREATE OR REPLACE FUNCTION public.record_policy_consents(p_version text,p_age_confirmed boolean,p_terms_accepted boolean,p_privacy_accepted boolean,p_sensitive_accepted boolean DEFAULT false,p_ai_accepted boolean DEFAULT false)
RETURNS public.user_policy_consents LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE saved public.user_policy_consents;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM auth.users WHERE id=auth.uid()) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.';
 END IF;
 IF p_age_confirmed IS DISTINCT FROM true THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Direct registration requires age 14 or older.';
 END IF;
 IF p_terms_accepted IS DISTINCT FROM true OR p_privacy_accepted IS DISTINCT FROM true THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Required policy consents are missing.';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.service_policy_versions WHERE version=p_version AND is_current) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read and accept the current policy version.';
 END IF;
 INSERT INTO public.user_policy_consents(user_id,policy_version,age_confirmed,terms_accepted,privacy_accepted,sensitive_accepted,ai_accepted)
 VALUES(auth.uid(),p_version,true,true,true,coalesce(p_sensitive_accepted,false),coalesce(p_ai_accepted,false)) RETURNING * INTO saved;
 RETURN saved;
END;
$function$;
REVOKE ALL ON FUNCTION public.record_policy_consents(text,boolean,boolean,boolean,boolean,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.record_policy_consents(text,boolean,boolean,boolean,boolean,boolean) TO authenticated;
COMMENT ON TABLE public.user_policy_consents IS '[정책] 본인의 버전별 동의 이력. 서버 시각으로 추가만 허용. 연령 확인은 자기 확인이며 생년월일을 추가 수집하지 않음. 계정 삭제 시 함께 삭제.';
COMMENT ON TABLE public.service_policy_versions IS '[정책] 공통 정책 문서 버전과 최소 가입 연령. 초안/공개 여부 및 현재 버전 관리.';
CREATE OR REPLACE FUNCTION public.has_policy_consent(p_user_id uuid,p_kind text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE latest public.user_policy_consents;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' AND p_user_id IS DISTINCT FROM auth.uid() THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Only your own consent may be checked.';
 END IF;
 IF p_user_id IS NULL OR p_kind NOT IN ('required','sensitive','ai') THEN RETURN false; END IF;
 SELECT * INTO latest FROM public.user_policy_consents WHERE user_id=p_user_id ORDER BY recorded_at DESC,id DESC LIMIT 1;
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM public.service_policy_versions WHERE version=latest.policy_version AND is_current) THEN RETURN false; END IF;
 RETURN latest.age_confirmed AND latest.terms_accepted AND latest.privacy_accepted
  AND CASE p_kind WHEN 'sensitive' THEN latest.sensitive_accepted WHEN 'ai' THEN latest.ai_accepted ELSE true END;
END;
$function$;
REVOKE ALL ON FUNCTION public.has_policy_consent(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.has_policy_consent(uuid,text) TO authenticated,service_role;
COMMIT;
