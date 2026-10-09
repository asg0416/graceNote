\set ON_ERROR_STOP on
BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM private.account_erasure_deployment WHERE ready) THEN RAISE EXCEPTION 'FAIL: installation enabled early'; END IF;
 BEGIN
  PERFORM public.prepare_account_erasure(gen_random_uuid(),gen_random_uuid(),gen_random_uuid());
  RAISE EXCEPTION 'FAIL: partial installation allowed processing';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN RAISE NOTICE 'PASS: partial installation cannot start erasure, including service role'; END;
END $$;
ROLLBACK;
