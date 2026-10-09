-- Synthetic state-only regression. No Storage mutations or actual deletion.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='30s';
INSERT INTO auth.users(id,email,raw_user_meta_data,raw_app_meta_data)
VALUES('af810000-0000-0000-0000-000000000001','erasure-resume-state@example.invalid',
 '{"full_name":"Synthetic resume state"}','{"groo_erasure_test":true}');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"af810000-0000-0000-0000-000000000001"}',true);
CREATE TEMP TABLE resume_request AS SELECT (public.request_account_deletion(true)).id;
RESET ROLE;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
-- Reproduce an older started request left at needs_handoff without touching files.
UPDATE public.account_deletion_requests SET status='needs_handoff'
WHERE id=(SELECT id FROM resume_request);
INSERT INTO private.account_erasure_jobs(request_id,user_id,person_id)
SELECT r.id,p.id,p.person_id FROM resume_request r CROSS JOIN public.profiles p
WHERE p.id='af810000-0000-0000-0000-000000000001';
DO $$ DECLARE result jsonb; BEGIN
 result:=public.prepare_account_erasure((SELECT id FROM resume_request),
  'af810000-0000-0000-0000-000000000001','af810000-0000-0000-0000-000000000002');
 IF result->>'phase'<>'prepared' THEN RAISE EXCEPTION 'FAIL: existing job did not resume'; END IF;
 IF (SELECT status FROM public.account_deletion_requests WHERE id=(SELECT id FROM resume_request))<>'processing' THEN
  RAISE EXCEPTION 'FAIL: started job remained cancellable';
 END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"af810000-0000-0000-0000-000000000001"}',true);
DO $$ BEGIN
 IF public.account_access_allowed() THEN RAISE EXCEPTION 'FAIL: started account regained access'; END IF;
 BEGIN
  PERFORM public.cancel_account_deletion((SELECT id FROM resume_request));
  RAISE EXCEPTION 'FAIL: started erasure cancelled';
 EXCEPTION WHEN insufficient_privilege THEN
  IF SQLERRM<>'Deletion has started and cannot be cancelled.' THEN RAISE; END IF;
 END;
END $$;
RESET ROLE;
ROLLBACK;
