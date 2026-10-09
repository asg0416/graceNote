-- Run only against an isolated local clone. All fixtures are synthetic and rolled back.
\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;
INSERT INTO public.churches(id, name) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'Synthetic church A'),
 ('aa000000-0000-0000-0000-000000000002', 'Synthetic church B');
INSERT INTO public.departments(id, church_id, name) VALUES
 ('bb000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic department A'),
 ('bb000000-0000-0000-0000-000000000002', 'aa000000-0000-0000-0000-000000000002', 'Synthetic department B');
INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
 ('cc000000-0000-0000-0000-000000000001', 'boundary-admin@example.invalid', '{"full_name":"Synthetic admin"}'),
 ('cc000000-0000-0000-0000-000000000002', 'boundary-leader@example.invalid', '{"full_name":"Synthetic leader"}'),
 ('cc000000-0000-0000-0000-000000000003', 'boundary-member@example.invalid', '{"full_name":"Synthetic member"}');
UPDATE public.profiles SET church_id = 'aa000000-0000-0000-0000-000000000001',
 department_id = 'bb000000-0000-0000-0000-000000000001', is_onboarding_complete = true
 WHERE id IN ('cc000000-0000-0000-0000-000000000001', 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000003');
UPDATE public.profiles SET role = 'admin', admin_status = 'approved'
 WHERE id = 'cc000000-0000-0000-0000-000000000001';
INSERT INTO public.groups(id, church_id, department_id, name) VALUES
 ('dd000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic group');
INSERT INTO public.people(id,church_id,display_name,primary_profile_id)
SELECT gen_random_uuid(),church_id,full_name,id FROM public.profiles
WHERE id IN ('cc000000-0000-0000-0000-000000000002','cc000000-0000-0000-0000-000000000003');
UPDATE public.profiles p SET person_id=person.id FROM public.people person
WHERE person.primary_profile_id=p.id AND p.id IN ('cc000000-0000-0000-0000-000000000002','cc000000-0000-0000-0000-000000000003');
INSERT INTO public.memberships(person_id,church_id,department_id,group_id,role,status,starts_at)
SELECT person_id,church_id,department_id,'dd000000-0000-0000-0000-000000000001',
CASE WHEN id='cc000000-0000-0000-0000-000000000002' THEN 'leader' ELSE 'member' END,'active',now()-interval '1 day'
FROM public.profiles WHERE id IN ('cc000000-0000-0000-0000-000000000002','cc000000-0000-0000-0000-000000000003');
INSERT INTO public.people(id, church_id, display_name) VALUES
 ('ee000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic outside person');

INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES ('cc000000-0000-0000-0000-000000000004','boundary-onboarding@example.invalid','{"full_name":"Synthetic newcomer"}');
UPDATE public.profiles SET church_id='aa000000-0000-0000-0000-000000000001' WHERE id='cc000000-0000-0000-0000-000000000004';
CREATE TEMP TABLE onboarding_provisional_person AS SELECT person_id FROM public.profiles WHERE id='cc000000-0000-0000-0000-000000000004';
UPDATE public.people SET normalized_phone='01000000099' WHERE id='ee000000-0000-0000-0000-000000000001';
INSERT INTO public.groups(id,church_id,department_id,name) VALUES
 ('dd000000-0000-0000-0000-000000000002','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Synthetic assigned leader group');
INSERT INTO public.memberships(person_id,church_id,department_id,group_id,role,status,starts_at)
VALUES ('ee000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','dd000000-0000-0000-0000-000000000002','leader','active',now()-interval '1 day');
INSERT INTO public.phone_verifications(phone,code,user_id,expires_at) VALUES
 ('01000000099','472913','cc000000-0000-0000-0000-000000000004',now()+interval '3 minutes');
INSERT INTO public.phone_verifications(phone,code,user_id,expires_at) VALUES
 ('01000000098','472913','cc000000-0000-0000-0000-000000000004',now()+interval '3 minutes'),
 ('01000000097','472913','cc000000-0000-0000-0000-000000000004',now()-interval '1 second');
DO $$ BEGIN
 FOR i IN 1..5 LOOP
  IF public.consume_phone_verification('cc000000-0000-0000-0000-000000000004','01000000098','000000') THEN RAISE EXCEPTION 'FAIL: wrong code accepted'; END IF;
 END LOOP;
 IF public.consume_phone_verification('cc000000-0000-0000-0000-000000000004','01000000098','472913') THEN RAISE EXCEPTION 'FAIL: locked code accepted'; END IF;
 IF public.consume_phone_verification('cc000000-0000-0000-0000-000000000004','01000000097','472913') THEN RAISE EXCEPTION 'FAIL: expired code accepted'; END IF;
 RAISE NOTICE 'PASS: five failed attempts lock the code and expired codes are rejected';
END $$;
DO $$ BEGIN
 IF public.consume_phone_verification('cc000000-0000-0000-0000-000000000003','01000000099','472913') THEN RAISE EXCEPTION 'FAIL: other user consumed code'; END IF;
 RAISE NOTICE 'PASS: OTP is bound to its requester';
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000004","role":"authenticated"}',true);
SELECT public.record_policy_consents('2026-09-07-draft.1',true,true,true,false,false);
DO $$ BEGIN
 BEGIN
  PERFORM code FROM public.phone_verifications;
  RAISE EXCEPTION 'FAIL: user read verification codes';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: users cannot read OTP storage'; END;
 BEGIN
  INSERT INTO public.phone_verifications(phone,code,expires_at) VALUES ('01000000098','123456',now()+interval '3 minutes');
  RAISE EXCEPTION 'FAIL: user forged verification code';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: users cannot forge OTP storage'; END;
 BEGIN
  PERFORM public.consume_phone_verification(auth.uid(),'01000000099','472913');
  RAISE EXCEPTION 'FAIL: user called verification service RPC';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: verification RPC is service-only'; END;
 BEGIN
  UPDATE public.profiles SET church_id='aa000000-0000-0000-0000-000000000001',department_id='bb000000-0000-0000-0000-000000000001',full_name='Synthetic outside person',phone='01000000099',person_id='ee000000-0000-0000-0000-000000000001',is_onboarding_complete=true WHERE id=auth.uid();
  RAISE EXCEPTION 'FAIL: unverified identity claim succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: unverified onboarding identity claim blocked'; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT public.consume_phone_verification('cc000000-0000-0000-0000-000000000004','01000000099','472913') THEN RAISE EXCEPTION 'FAIL: valid OTP rejected'; END IF;
 IF public.consume_phone_verification('cc000000-0000-0000-0000-000000000004','01000000099','472913') THEN RAISE EXCEPTION 'FAIL: OTP replay succeeded'; END IF;
 RAISE NOTICE 'PASS: valid OTP consumed exactly once';
END $$;
UPDATE private.verified_phone_claims SET expires_at=now()-interval '1 second' WHERE user_id='cc000000-0000-0000-0000-000000000004';
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
  UPDATE public.profiles SET phone='01000000099' WHERE id=auth.uid();
  RAISE EXCEPTION 'FAIL: expired verification proof accepted';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: expired verification proof rejected'; END;
END $$;
RESET ROLE;
UPDATE private.verified_phone_claims SET expires_at=now()+interval '10 minutes' WHERE user_id='cc000000-0000-0000-0000-000000000004';
-- The caller's own empty signup identity must not count as another person.
UPDATE public.profiles SET full_name='Synthetic outside person',phone='01000000099'
 WHERE id='cc000000-0000-0000-0000-000000000004';
-- A matching person in another church must not become a selectable identity.
INSERT INTO public.people(id,church_id,display_name,normalized_phone) VALUES
 ('ee000000-0000-0000-0000-000000000009','aa000000-0000-0000-0000-000000000002','Synthetic outside person','01000000099');
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
  UPDATE public.profiles SET full_name='Synthetic outside person',phone='01000000099',person_id='ee000000-0000-0000-0000-000000000001',is_onboarding_complete=true WHERE id=auth.uid();
  RAISE EXCEPTION 'FAIL: ambiguous verified identity claim succeeded';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: ambiguous verified identity claim blocked'; END;
END $$;
RESET ROLE;
DELETE FROM public.people WHERE id='ee000000-0000-0000-0000-000000000009';
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 UPDATE public.profiles SET church_id='aa000000-0000-0000-0000-000000000001',department_id='bb000000-0000-0000-0000-000000000001',full_name='Synthetic outside person',phone='01000000099',person_id='ee000000-0000-0000-0000-000000000001',is_onboarding_complete=true WHERE id=auth.uid();
 IF NOT FOUND THEN RAISE EXCEPTION 'FAIL: verified onboarding did not update profile'; END IF;
 RAISE NOTICE 'PASS: verified legacy onboarding write succeeds';
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.people WHERE id='ee000000-0000-0000-0000-000000000001' AND primary_profile_id='cc000000-0000-0000-0000-000000000004') THEN RAISE EXCEPTION 'FAIL: verified person link missing'; END IF;
 IF NOT EXISTS (
   SELECT 1
   FROM public.memberships AS m
   JOIN public.people AS person ON person.id = m.person_id
   WHERE m.group_id='dd000000-0000-0000-0000-000000000002'
     AND m.person_id='ee000000-0000-0000-0000-000000000001'
     AND person.primary_profile_id='cc000000-0000-0000-0000-000000000004'
     AND m.role='leader'
     AND m.status='active'
     AND m.starts_at <= now()
     AND (m.ends_at IS NULL OR m.ends_at >= now())
 ) THEN RAISE EXCEPTION 'FAIL: assigned leader onboarding missing'; END IF;
 IF EXISTS(SELECT 1 FROM public.people WHERE id IN(SELECT person_id FROM onboarding_provisional_person)) THEN RAISE EXCEPTION 'FAIL: verified onboarding retained empty provisional person'; END IF;
 RAISE NOTICE 'PASS: verified person, account and preassigned leader links persisted; provisional person removed';
END $$;
-- A reused phone in another church must not infer account ownership.
INSERT INTO public.people(id,church_id,display_name,normalized_phone)
VALUES ('ff000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000002',
 'Synthetic unrelated phone holder','01000000099');
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.people WHERE id='ff000000-0000-0000-0000-000000000001'
   AND primary_profile_id IS NOT NULL) THEN
   RAISE EXCEPTION 'FAIL: phone-only cross-church account inference survived';
 END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
