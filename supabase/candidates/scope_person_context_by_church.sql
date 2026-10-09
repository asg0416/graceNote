-- Context belongs to the church where it was recorded, not a person's current church.
BEGIN;
ALTER TABLE public.member_profiles ADD COLUMN IF NOT EXISTS church_id uuid REFERENCES public.churches(id);
ALTER TABLE public.person_identifiers ADD COLUMN IF NOT EXISTS church_id uuid REFERENCES public.churches(id);
UPDATE public.member_profiles mp SET church_id=coalesce(
 (SELECT md.church_id FROM public.member_directory md WHERE md.id=mp.member_directory_id),
 (SELECT pr.church_id FROM public.profiles pr WHERE pr.id=mp.profile_id),
 (SELECT p.church_id FROM public.people p WHERE p.id=mp.person_id)
) WHERE mp.church_id IS NULL;
UPDATE public.person_identifiers pi SET church_id=coalesce(
 (SELECT md.church_id FROM public.member_directory md WHERE pi.source_table='member_directory' AND md.id=pi.source_id),
 (SELECT pr.church_id FROM public.profiles pr WHERE pi.source_table='profiles' AND pr.id=pi.source_id),
 (SELECT p.church_id FROM public.people p WHERE p.id=pi.person_id)
) WHERE pi.church_id IS NULL;
ALTER TABLE public.member_profiles ALTER COLUMN church_id SET NOT NULL;
ALTER TABLE public.person_identifiers ALTER COLUMN church_id SET NOT NULL;
CREATE INDEX IF NOT EXISTS member_profiles_church_person_idx ON public.member_profiles(church_id,person_id);
CREATE INDEX IF NOT EXISTS person_identifiers_church_person_idx ON public.person_identifiers(church_id,person_id);

CREATE OR REPLACE FUNCTION public.set_member_profile_church_context()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_church uuid;
BEGIN
 IF NEW.member_directory_id IS NOT NULL THEN
  SELECT church_id INTO v_church FROM public.member_directory WHERE id=NEW.member_directory_id;
 END IF;
 -- Keep detached historical details in their original church context.
 IF v_church IS NULL AND TG_OP='UPDATE' THEN v_church:=OLD.church_id; END IF;
 IF v_church IS NULL AND NEW.profile_id IS NOT NULL THEN
  SELECT church_id INTO v_church FROM public.profiles WHERE id=NEW.profile_id;
 END IF;
 IF v_church IS NULL THEN SELECT church_id INTO v_church FROM public.people WHERE id=NEW.person_id; END IF;
 IF v_church IS NULL THEN RAISE EXCEPTION 'A church context is required for member details'; END IF;
 NEW.church_id:=v_church;
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.set_member_profile_church_context() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS set_member_profile_church_context ON public.member_profiles;
CREATE TRIGGER set_member_profile_church_context BEFORE INSERT OR UPDATE ON public.member_profiles
FOR EACH ROW EXECUTE FUNCTION public.set_member_profile_church_context();

CREATE OR REPLACE FUNCTION public.set_person_identifier_church_context()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_church uuid;
BEGIN
 IF NEW.source_table='member_directory' THEN
  SELECT church_id INTO v_church FROM public.member_directory WHERE id=NEW.source_id;
 ELSIF NEW.source_table='profiles' THEN
  SELECT church_id INTO v_church FROM public.profiles WHERE id=NEW.source_id;
 END IF;
 IF v_church IS NULL AND TG_OP='UPDATE' THEN v_church:=OLD.church_id; END IF;
 IF v_church IS NULL THEN SELECT church_id INTO v_church FROM public.people WHERE id=NEW.person_id; END IF;
 IF v_church IS NULL THEN RAISE EXCEPTION 'A church context is required for person identifiers'; END IF;
 NEW.church_id:=v_church;
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.set_person_identifier_church_context() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS set_person_identifier_church_context ON public.person_identifiers;
CREATE TRIGGER set_person_identifier_church_context BEFORE INSERT OR UPDATE ON public.person_identifiers
FOR EACH ROW EXECUTE FUNCTION public.set_person_identifier_church_context();

DROP POLICY IF EXISTS "Phase2 member profiles admin select" ON public.member_profiles;
DROP POLICY IF EXISTS "Member details recorded church" ON public.member_profiles;
CREATE POLICY "Member details recorded church" ON public.member_profiles FOR SELECT TO authenticated
USING (public.check_is_master() OR church_id=public.get_my_church_id() OR profile_id=auth.uid());
DROP POLICY IF EXISTS "Phase2 person identifiers admin select" ON public.person_identifiers;
DROP POLICY IF EXISTS "Person identifiers recorded church" ON public.person_identifiers;
CREATE POLICY "Person identifiers recorded church" ON public.person_identifiers FOR SELECT TO authenticated
USING (public.check_is_master() OR church_id=public.get_my_church_id());
COMMENT ON COLUMN public.member_profiles.church_id IS '상세 정보가 기록된 교회. person의 현재 교회가 바뀌어도 과거 정보의 열람 범위는 유지한다.';
COMMENT ON COLUMN public.person_identifiers.church_id IS '식별자 출처의 교회 범위. 교회 이동 시 과거 명부 식별자를 새 교회에 공개하지 않는다.';
CREATE OR REPLACE FUNCTION public.phase2_sync_profile()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_person_id uuid;
  v_phone text;
BEGIN
  IF pg_trigger_depth() > 1 THEN
    RETURN NEW;
  END IF;

  IF NEW.church_id IS NULL THEN
    RETURN NEW;
  END IF;

  v_person_id := public.phase2_upsert_person(
    NEW.church_id,
    NEW.person_id,
    NEW.id,
    NULL,
    NEW.full_name,
    NEW.phone
  );
  v_phone := public.phase2_normalize_phone(NEW.phone);

  INSERT INTO public.person_identifiers (
    person_id,
    kind,
    value,
    source_table,
    source_id,
    is_primary
  )
  VALUES
    (v_person_id, 'legacy_profile', NEW.id::text, 'profiles', NEW.id, false),
    (v_person_id, 'auth_user', NEW.id::text, 'profiles', NEW.id, true)
  ON CONFLICT (kind, source_table, source_id)
    WHERE source_table IS NOT NULL AND source_id IS NOT NULL
  DO UPDATE SET
    person_id = EXCLUDED.person_id,
    value = EXCLUDED.value,
    is_primary = EXCLUDED.is_primary;

  IF v_phone IS NOT NULL THEN
    INSERT INTO public.person_identifiers (
      person_id,
      kind,
      value,
      source_table,
      source_id,
      is_primary
    )
    VALUES (v_person_id, 'phone', v_phone, 'profiles', NEW.id, false)
    ON CONFLICT (kind, source_table, source_id)
      WHERE source_table IS NOT NULL AND source_id IS NOT NULL
    DO UPDATE SET
      person_id = EXCLUDED.person_id,
      value = EXCLUDED.value,
      is_primary = EXCLUDED.is_primary;
  ELSE
    DELETE FROM public.person_identifiers
    WHERE kind = 'phone'
      AND source_table = 'profiles'
      AND source_id = NEW.id;
  END IF;

  UPDATE public.member_profiles
  SET person_id = v_person_id,
      full_name = NEW.full_name,
      phone = NEW.phone,
      avatar_url = NEW.avatar_url,
      updated_at = now()
  WHERE profile_id = NEW.id
    AND church_id = NEW.church_id
    AND member_directory_id IS NULL;

  IF NOT FOUND THEN
    INSERT INTO public.member_profiles (
      person_id,
      profile_id,
      full_name,
      phone,
      avatar_url
    )
    VALUES (
      v_person_id,
      NEW.id,
      NEW.full_name,
      NEW.phone,
      NEW.avatar_url
    );
  END IF;

  RETURN NEW;
END;
$function$
;
COMMIT;
