-- DEV: edits must not replace a person's identity by the first name/phone match.
BEGIN;
CREATE OR REPLACE FUNCTION public.handle_profile_upsert_assign_person_id()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $function$
BEGIN
  IF NEW.person_id IS NOT NULL THEN RETURN NEW; END IF;
  IF TG_OP='UPDATE' AND OLD.person_id IS NOT NULL THEN
    NEW.person_id := OLD.person_id;
    RETURN NEW;
  END IF;
  -- Claiming an existing person is an explicit, verified onboarding operation.
  IF nullif(btrim(NEW.full_name),'') IS NOT NULL AND nullif(NEW.phone,'') IS NOT NULL THEN
    NEW.person_id := gen_random_uuid();
  END IF;
  RETURN NEW;
END;
$function$;
CREATE OR REPLACE FUNCTION public.handle_member_person_id_assignment()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
BEGIN
  IF NEW.person_id IS NULL THEN
    IF NEW.profile_id IS NOT NULL THEN
      SELECT p.person_id INTO NEW.person_id FROM public.profiles p
        WHERE p.id=NEW.profile_id AND p.church_id=NEW.church_id;
    END IF;
    NEW.person_id := coalesce(NEW.person_id,gen_random_uuid());
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.handle_member_person_id_assignment() FROM PUBLIC,anon,authenticated;
DROP FUNCTION IF EXISTS public.handle_profile_person_id_assignment() RESTRICT;
-- Keep old callable signatures for compatibility, without lookup or privileged access.
CREATE OR REPLACE FUNCTION public.get_or_create_person_id(p_full_name text,p_phone text,p_church_id uuid)
RETURNS uuid LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $function$
 SELECT gen_random_uuid();
$function$;
CREATE OR REPLACE FUNCTION public.get_or_create_person_id(p_full_name text,p_phone text)
RETURNS uuid LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $function$
 SELECT gen_random_uuid();
$function$;
COMMENT ON FUNCTION public.get_or_create_person_id(text,text,uuid) IS '[호환 전용] 새 인물 ID만 발급. 이름·전화번호로 기존 인물을 병합하지 않음. 신규 쓰기는 공통 person RPC 사용.';
COMMIT;
