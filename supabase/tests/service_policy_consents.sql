\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public,auth TO anon,authenticated;
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('af700000-0000-0000-0000-000000000001','consent-one@example.invalid','{"full_name":"Synthetic consent one"}'),
 ('af700000-0000-0000-0000-000000000002','consent-two@example.invalid','{"full_name":"Synthetic consent two"}');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"af700000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ DECLARE saved public.user_policy_consents; BEGIN
 BEGIN
  UPDATE public.profiles SET is_onboarding_complete=true WHERE id=auth.uid();
  RAISE EXCEPTION 'FAIL: registration completed without required consent';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: server blocks onboarding without consent'; END;
 BEGIN
  PERFORM public.record_policy_consents('2026-09-07-draft.1',false,true,true);
  RAISE EXCEPTION 'FAIL: underage confirmation bypassed';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: age confirmation required'; END;
 BEGIN
  PERFORM public.record_policy_consents('2026-09-07-draft.1',NULL,true,true);
  RAISE EXCEPTION 'FAIL: null age confirmation bypassed';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: missing age confirmation rejected'; END;
 IF EXISTS(SELECT 1 FROM public.user_policy_consents WHERE user_id=auth.uid()) THEN
  RAISE EXCEPTION 'FAIL: rejected age confirmation left consent history'; END IF;
 BEGIN
  PERFORM public.record_policy_consents('2026-09-07-draft.1',true,false,true);
  RAISE EXCEPTION 'FAIL: missing terms accepted';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: terms required'; END;
 BEGIN
  PERFORM public.record_policy_consents('old-version',true,true,true);
  RAISE EXCEPTION 'FAIL: outdated policy accepted';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: current policy required'; END;
 SELECT * INTO saved FROM public.record_policy_consents('2026-09-07-draft.1',true,true,true,false,false);
 IF saved.user_id<>auth.uid() OR saved.sensitive_accepted OR saved.ai_accepted OR saved.recorded_at IS NULL THEN
  RAISE EXCEPTION 'FAIL: consent identity/defaults/time incorrect'; END IF;
 BEGIN
  UPDATE public.user_policy_consents SET ai_accepted=true WHERE id=saved.id;
  RAISE EXCEPTION 'FAIL: history rewritten directly';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: history immutable to users'; END;
 IF public.has_policy_consent(auth.uid(),'ai') THEN RAISE EXCEPTION 'FAIL: AI enabled without opt-in'; END IF;
 PERFORM public.record_policy_consents('2026-09-07-draft.1',true,true,true,true,true);
 IF NOT public.has_policy_consent(auth.uid(),'ai') THEN RAISE EXCEPTION 'FAIL: AI opt-in ignored'; END IF;
 PERFORM public.record_policy_consents('2026-09-07-draft.1',true,true,true,false,false);
 IF public.has_policy_consent(auth.uid(),'ai') THEN RAISE EXCEPTION 'FAIL: AI opt-out ignored'; END IF;
 IF (SELECT count(*) FROM public.user_policy_consents WHERE user_id=auth.uid())<>3 THEN
  RAISE EXCEPTION 'FAIL: opt-in withdrawal lost history'; END IF;
 UPDATE public.profiles SET is_onboarding_complete=true WHERE id=auth.uid();
 IF NOT FOUND THEN RAISE EXCEPTION 'FAIL: consented onboarding unavailable'; END IF;
 RAISE NOTICE 'PASS: consented onboarding and optional withdrawal work';
END $$;
SELECT set_config('request.jwt.claims','{"sub":"af700000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.user_policy_consents) THEN RAISE EXCEPTION 'FAIL: another user consent visible'; END IF;
 RAISE NOTICE 'PASS: other user consent private';
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
