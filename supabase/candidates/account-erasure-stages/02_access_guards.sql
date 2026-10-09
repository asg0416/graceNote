-- 삭제 작업표가 비어 있는 상태에서만 적용한다. 작업 시작은 아직 불가.
BEGIN;
DO $$ BEGIN IF EXISTS(SELECT 1 FROM private.account_erasure_jobs) THEN RAISE EXCEPTION 'Existing erasure job requires manual deployment review'; END IF; END $$;
DO $function$ DECLARE tab record; BEGIN
 FOR tab IN SELECT c.relname FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relkind='r'
 LOOP
  EXECUTE format('DROP TRIGGER IF EXISTS account_erasure_write_guard ON public.%I',tab.relname);
  EXECUTE format('CREATE TRIGGER account_erasure_write_guard BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION private.guard_erasing_actor()',tab.relname);
  -- Own request status and public policy remain readable during processing.
  IF tab.relname NOT IN ('account_deletion_requests','service_policy_versions') THEN
   EXECUTE format('DROP POLICY IF EXISTS "Account erasure access guard" ON public.%I',tab.relname);
   EXECUTE format('CREATE POLICY "Account erasure access guard" ON public.%I AS RESTRICTIVE FOR ALL TO authenticated USING ((select public.account_access_allowed())) WITH CHECK ((select public.account_access_allowed()))',tab.relname);
  END IF;
 END LOOP;
END;
$function$;
DROP POLICY IF EXISTS "Account erasure access guard" ON storage.objects;
CREATE POLICY "Account erasure access guard" ON storage.objects AS RESTRICTIVE FOR ALL TO authenticated
 USING ((select public.account_access_allowed())) WITH CHECK ((select public.account_access_allowed()));


COMMIT;
