-- Only an installation rollback. Never undo an erasure or unfreeze an existing job.
BEGIN;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM private.account_erasure_jobs) THEN
  RAISE EXCEPTION 'Rollback blocked: erasure jobs exist; preserve access guards and deletion manifests';
 END IF;
END $$;
UPDATE private.account_erasure_deployment SET ready=false;
DROP TRIGGER IF EXISTS finish_account_erasure ON auth.users;
DO $$ DECLARE tab record; BEGIN
 FOR tab IN SELECT relname FROM pg_class WHERE relnamespace='public'::regnamespace AND relkind='r' LOOP
  EXECUTE format('DROP TRIGGER IF EXISTS account_erasure_write_guard ON public.%I',tab.relname);
  EXECUTE format('DROP POLICY IF EXISTS "Account erasure access guard" ON public.%I',tab.relname);
 END LOOP;
END $$;
DROP POLICY IF EXISTS "Account erasure access guard" ON storage.objects;
DROP FUNCTION IF EXISTS public.prepare_account_erasure(uuid,uuid,uuid);
DROP FUNCTION IF EXISTS public.erase_account_database(uuid);
DROP FUNCTION IF EXISTS public.get_account_erasure_receipt(uuid);
DROP FUNCTION IF EXISTS private.finish_account_erasure_after_auth_delete();
DROP FUNCTION IF EXISTS private.guard_erasing_actor();
DROP FUNCTION IF EXISTS public.account_access_allowed();
DROP TABLE private.account_erasure_jobs;
DROP TABLE private.account_erasure_deployment;
COMMIT;
