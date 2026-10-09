\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public,auth TO anon,authenticated;
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('af800000-0000-0000-0000-000000000001','deletion-one@example.invalid','{"full_name":"Synthetic deletion one"}'),
 ('af800000-0000-0000-0000-000000000002','deletion-two@example.invalid','{"full_name":"Synthetic deletion two"}');
UPDATE public.profiles SET is_master=true WHERE id='af800000-0000-0000-0000-000000000002';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"af800000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ DECLARE first public.account_deletion_requests; again public.account_deletion_requests; BEGIN
 BEGIN
  PERFORM public.request_account_deletion(false);
  RAISE EXCEPTION 'FAIL: missing confirmation accepted';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: explicit confirmation required'; END;
 first:=public.request_account_deletion(true);
 again:=public.request_account_deletion(true);
 IF first.id<>again.id OR first.status<>'requested' THEN RAISE EXCEPTION 'FAIL: duplicate request or invalid status'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=auth.uid()) THEN RAISE EXCEPTION 'FAIL: intake deleted profile'; END IF;
 BEGIN
  UPDATE public.account_deletion_requests SET status='completed',completed_at=now() WHERE id=first.id;
  RAISE EXCEPTION 'FAIL: client forged completion';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: client cannot claim completion'; END;
 PERFORM public.cancel_account_deletion(first.id);
 again:=public.request_account_deletion(true);
 IF again.id=first.id THEN RAISE EXCEPTION 'FAIL: cancelled history overwritten'; END IF;
 RAISE NOTICE 'PASS: duplicate-safe intake, cancel, resubmit, profile preserved';
END $$;
SELECT set_config('request.jwt.claims','{"sub":"af800000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ DECLARE saved public.account_deletion_requests; BEGIN
 IF EXISTS(SELECT 1 FROM public.account_deletion_requests) THEN RAISE EXCEPTION 'FAIL: other request visible'; END IF;
 saved:=public.request_account_deletion(true);
 IF saved.status<>'needs_handoff' THEN RAISE EXCEPTION 'FAIL: master request not accepted for handoff'; END IF;
 saved:=public.cancel_account_deletion(saved.id);
 IF saved.status<>'cancelled' THEN RAISE EXCEPTION 'FAIL: unstarted master request cannot cancel'; END IF;
 saved:=public.request_account_deletion(true);
 RAISE NOTICE 'PASS: other account private; master can request without policy consent';
END $$;
RESET ROLE;
UPDATE public.account_deletion_requests SET status='processing' WHERE user_id='af800000-0000-0000-0000-000000000002' AND status='needs_handoff';
SET LOCAL ROLE authenticated;
DO $$ DECLARE request_id uuid; BEGIN
 SELECT id INTO request_id FROM public.account_deletion_requests WHERE user_id=auth.uid() AND status='processing';
 BEGIN
  PERFORM public.cancel_account_deletion(request_id);
  RAISE EXCEPTION 'FAIL: processing request cancelled';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: processing cannot be cancelled'; END;
END $$;
RESET ROLE;
SET LOCAL ROLE anon;
DO $$ BEGIN
 BEGIN
  PERFORM public.request_account_deletion(true);
  RAISE EXCEPTION 'FAIL: anonymous request accepted';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: anonymous request denied'; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
