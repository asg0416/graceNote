-- DEV: user-controlled onboarding completion requires the recorded current policy.
BEGIN;
CREATE OR REPLACE FUNCTION public.guard_onboarding_policy_consents()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
BEGIN
 IF coalesce(auth.role(),'')='authenticated' AND auth.uid()=NEW.id
   AND NEW.is_onboarding_complete IS TRUE
   AND (TG_OP='INSERT' OR OLD.is_onboarding_complete IS DISTINCT FROM true)
   AND NOT public.has_policy_consent(NEW.id,'required') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Accept the current policy and confirm age 14 or older before completing registration.';
 END IF;
 RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.guard_onboarding_policy_consents() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS zz_guard_onboarding_consents ON public.profiles;
CREATE TRIGGER zz_guard_onboarding_consents BEFORE INSERT OR UPDATE ON public.profiles
 FOR EACH ROW EXECUTE FUNCTION public.guard_onboarding_policy_consents();
COMMIT;
