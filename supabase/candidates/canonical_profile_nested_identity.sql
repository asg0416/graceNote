-- Auth creates profiles inside a trigger. A depth-only guard used to skip
-- materializing their generated person_id and fail the deferred foreign key.
BEGIN;
SET LOCAL lock_timeout = '5s';
CREATE OR REPLACE FUNCTION public.phase2_sync_profile()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
BEGIN
 IF NEW.church_id IS NULL THEN RETURN NEW; END IF;
 -- Preserve recursion protection for already-materialized identities, but
 -- never leave a freshly generated profile identity without its people row.
 IF pg_trigger_depth() > 1 AND EXISTS(SELECT 1 FROM public.people WHERE id=NEW.person_id) THEN
  RETURN NEW;
 END IF;
 PERFORM public.phase2_upsert_person(NEW.church_id,NEW.person_id,NEW.id,NULL,NEW.full_name,NEW.phone);
 RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.phase2_sync_profile() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.phase2_sync_profile() TO service_role;
COMMIT;
