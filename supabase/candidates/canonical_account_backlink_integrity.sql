-- Repair stale reverse account links without changing person identity or history.
BEGIN;
CREATE TABLE private.canonical_account_backlink_backup AS
 SELECT p.id AS person_id,p.primary_profile_id
 FROM public.people p JOIN public.profiles a ON a.id=p.primary_profile_id
 WHERE p.id IS DISTINCT FROM a.person_id;
ALTER TABLE private.canonical_account_backlink_backup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.canonical_account_backlink_backup FROM PUBLIC,anon,authenticated,service_role;
UPDATE public.people p SET primary_profile_id=NULL
 FROM private.canonical_account_backlink_backup b WHERE p.id=b.person_id;
CREATE FUNCTION private.enforce_account_person_backlink()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF EXISTS(
  SELECT 1 FROM public.people p JOIN public.profiles a ON a.id=p.primary_profile_id
  WHERE (CASE WHEN TG_TABLE_NAME='people' THEN p.id=NEW.id ELSE a.id=NEW.id END)
   AND p.id IS DISTINCT FROM a.person_id
 ) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account reverse link must reference the same person';
 END IF;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.enforce_account_person_backlink() FROM PUBLIC,anon,authenticated,service_role;
CREATE CONSTRAINT TRIGGER account_person_backlink_people
 AFTER INSERT OR UPDATE ON public.people DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION private.enforce_account_person_backlink();
CREATE CONSTRAINT TRIGGER account_person_backlink_profiles
 AFTER INSERT OR UPDATE ON public.profiles DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION private.enforce_account_person_backlink();
COMMIT;
