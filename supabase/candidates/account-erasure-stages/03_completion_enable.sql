BEGIN;
DROP TRIGGER IF EXISTS finish_account_erasure ON auth.users;
CREATE TRIGGER finish_account_erasure AFTER DELETE ON auth.users FOR EACH ROW EXECUTE FUNCTION private.finish_account_erasure_after_auth_delete();
-- Enable only after every installed table has its protections and Auth completion trigger.
DO $function$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relkind='r'
  AND NOT EXISTS(SELECT 1 FROM pg_trigger t WHERE t.tgrelid=c.oid AND t.tgname='account_erasure_write_guard' AND NOT t.tgisinternal)) THEN
  RAISE EXCEPTION 'Missing erasure write guard';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relkind='r' AND c.relname NOT IN ('account_deletion_requests','service_policy_versions')
  AND NOT EXISTS(SELECT 1 FROM pg_policy p WHERE p.polrelid=c.oid AND p.polname='Account erasure access guard' AND NOT p.polpermissive)) THEN
  RAISE EXCEPTION 'Missing erasure access policy';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='auth.users'::regclass AND tgname='finish_account_erasure') THEN RAISE EXCEPTION 'Missing completion trigger'; END IF;
 UPDATE private.account_erasure_deployment SET ready=true WHERE singleton;
END;
$function$;

COMMIT;
