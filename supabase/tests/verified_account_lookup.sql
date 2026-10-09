\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public,auth TO anon,authenticated,service_role;
INSERT INTO public.churches(id,name) VALUES('af500000-0000-0000-0000-000000000001','Synthetic lookup church');
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('af600000-0000-0000-0000-000000000001','lookup-owner@example.invalid','{"full_name":"Synthetic owner"}'),
 ('af600000-0000-0000-0000-000000000002','lookup-requester@example.invalid','{"full_name":"Synthetic requester"}');
UPDATE public.profiles SET church_id='af500000-0000-0000-0000-000000000001'
 WHERE id IN ('af600000-0000-0000-0000-000000000001','af600000-0000-0000-0000-000000000002');
UPDATE public.profiles SET phone='01000000771' WHERE id='af600000-0000-0000-0000-000000000001';
SET LOCAL ROLE anon;
DO $$ BEGIN
 BEGIN
  PERFORM * FROM public.check_phone_exists('01000000771');
  RAISE EXCEPTION 'FAIL: anonymous account lookup exposed';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: anonymous lookup denied'; END;
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"af600000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM * FROM public.check_phone_exists('01000000771');
  RAISE EXCEPTION 'FAIL: unverified account lookup exposed';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: unverified lookup denied'; END;
 BEGIN
  PERFORM * FROM public.check_admin_existing_login('Synthetic owner','af500000-0000-0000-0000-000000000001','01000000771');
  RAISE EXCEPTION 'FAIL: unverified admin lookup exposed';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: unverified admin lookup denied'; END;
END $$;
RESET ROLE;
INSERT INTO private.verified_phone_claims(user_id,phone,verified_at,expires_at)
 VALUES('af600000-0000-0000-0000-000000000002','01000000771',now(),now()+interval '10 minutes');
SET LOCAL ROLE authenticated;
DO $$ DECLARE matched record; BEGIN
 SELECT * INTO matched FROM public.check_phone_exists('01000000771',auth.uid());
 IF NOT matched.p_exists OR matched.p_full_name IS DISTINCT FROM 'Synthetic owner' THEN
  RAISE EXCEPTION 'FAIL: verified owner lookup unavailable'; END IF;
 BEGIN
  PERFORM * FROM public.check_phone_exists('01000000772',auth.uid());
  RAISE EXCEPTION 'FAIL: proof reused for another number';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: proof restricted to verified number'; END;
 BEGIN
  PERFORM * FROM public.check_phone_exists('01000000771','af600000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: requester identity spoofed';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: requester identity protected'; END;
 RAISE NOTICE 'PASS: verified phone owner receives existing account hint';
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
