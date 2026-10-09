-- DEV candidate. Explicit person/account links replace phone-only identity inference.
BEGIN;
DROP TRIGGER IF EXISTS on_member_directory_profile_sync_by_phone ON public.member_directory;
DROP FUNCTION IF EXISTS public.sync_profile_id_by_phone() RESTRICT;
-- Preserve verified onboarding and existing person links without phone inference.
CREATE OR REPLACE FUNCTION public.sync_directory_account_by_person()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v_profile_id uuid; v_count integer;
BEGIN
  IF NEW.profile_id IS NOT NULL OR NEW.person_id IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND OLD.profile_id IS NOT NULL THEN RETURN NEW; END IF;
  SELECT count(*), (array_agg(p.id))[1] INTO v_count, v_profile_id
    FROM public.profiles p
    WHERE p.person_id = NEW.person_id AND p.church_id = NEW.church_id;
  IF v_count > 1 THEN
    RAISE EXCEPTION USING ERRCODE='23514', MESSAGE='Person has conflicting account links.';
  END IF;
  IF v_count = 1 AND EXISTS (
    SELECT 1 FROM public.people pe WHERE pe.id=NEW.person_id
      AND (pe.primary_profile_id = v_profile_id
        OR private.can_claim_verified_person(pe.id, v_profile_id, NEW.full_name, NEW.phone))
  ) THEN
    NEW.profile_id := v_profile_id;
    NEW.is_linked := true;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.sync_directory_account_by_person() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS on_directory_account_by_person ON public.member_directory;
CREATE TRIGGER on_directory_account_by_person BEFORE INSERT OR UPDATE OF phone, profile_id, person_id
  ON public.member_directory FOR EACH ROW EXECUTE FUNCTION public.sync_directory_account_by_person();
-- This unused function confused person IDs with directory IDs.
DROP FUNCTION IF EXISTS public.sync_profile_id_to_group_members() RESTRICT;
-- Both response triggers performed the same update. Keep the existing created trigger.
DROP TRIGGER IF EXISTS on_inquiry_response_inserted ON public.inquiry_responses;
DROP FUNCTION IF EXISTS public.handle_inquiry_response_flags() RESTRICT;
DROP FUNCTION IF EXISTS public.sync_inquiry_church_id() RESTRICT;

-- All referenced application objects in these bodies are already schema-qualified.
ALTER FUNCTION public.check_group_leader_permission(uuid,uuid,text) SET search_path = '';
ALTER FUNCTION public.check_phone_uniqueness() SET search_path = '';
ALTER FUNCTION public.ensure_week_exists(uuid,date) SET search_path = '';
ALTER FUNCTION public.handle_inquiry_response_updated_at() SET search_path = '';
ALTER FUNCTION public.handle_member_directory_unlinking() SET search_path = '';
ALTER FUNCTION public.handle_prayer_interaction_count() SET search_path = '';
ALTER FUNCTION public.handle_updated_at() SET search_path = '';
ALTER FUNCTION public.manage_inquiry_unread_flags() SET search_path = '';
ALTER FUNCTION public.mask_email(text) SET search_path = '';
ALTER FUNCTION public.phase2_normalize_phone(text) SET search_path = '';
ALTER FUNCTION public.phase3_is_uuid(text) SET search_path = '';
ALTER FUNCTION public.phase3_regrouping_season_is_current(date,date) SET search_path = '';
ALTER FUNCTION public.phase3_week_start(date) SET search_path = '';
ALTER FUNCTION public.regroup_members(uuid[],uuid) SET search_path = '';
ALTER FUNCTION public.set_first_published_at() SET search_path = '';
ALTER FUNCTION public.set_updated_at() SET search_path = '';
COMMIT;
