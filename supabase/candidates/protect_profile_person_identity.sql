BEGIN;
CREATE OR REPLACE FUNCTION public.guard_profile_person_identity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_person public.people%rowtype;
BEGIN
 IF coalesce(auth.role(),'')<>'authenticated' OR public.check_is_master()
    OR public.is_admin_approved(NEW.church_id) THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND NEW.person_id IS NOT DISTINCT FROM OLD.person_id THEN RETURN NEW; END IF;
 IF NEW.person_id IS NULL THEN
  IF TG_OP='UPDATE' AND OLD.person_id IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Person identity cannot be removed through a profile edit';
  END IF;
  RETURN NEW;
 END IF;
 SELECT * INTO v_person FROM public.people WHERE id=NEW.person_id;
 IF FOUND THEN
  IF v_person.primary_profile_id=NEW.id
    OR private.can_claim_verified_person(NEW.person_id,NEW.id,NEW.full_name,NEW.phone) THEN RETURN NEW; END IF;
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Verify ownership before linking an existing person';
 END IF;
 IF TG_OP='UPDATE' AND OLD.person_id IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Existing person identity cannot be replaced';
 END IF;
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.guard_profile_person_identity() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS zz_guard_profile_person_identity ON public.profiles;
CREATE TRIGGER zz_guard_profile_person_identity BEFORE INSERT OR UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.guard_profile_person_identity();
COMMIT;
