-- Run against an isolated local clone after applying
-- supabase/candidates/personal_devotion.sql. Every synthetic row is rolled back.
\set ON_ERROR_STOP on
BEGIN;

GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

INSERT INTO public.churches(id, name) VALUES
  ('d1000000-0000-0000-0000-000000000001', 'Synthetic personal A'),
  ('d1000000-0000-0000-0000-000000000002', 'Synthetic personal B');

INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
  ('d4000000-0000-0000-0000-000000000001',
   'personal-a@example.invalid', '{"full_name":"Synthetic personal A"}'),
  ('d4000000-0000-0000-0000-000000000002',
   'personal-b@example.invalid', '{"full_name":"Synthetic personal B"}');

INSERT INTO public.people(id, church_id, display_name) VALUES
  ('d5000000-0000-0000-0000-000000000001',
   'd1000000-0000-0000-0000-000000000001', 'Synthetic person A'),
  ('d5000000-0000-0000-0000-000000000002',
   'd1000000-0000-0000-0000-000000000002', 'Synthetic person B');

INSERT INTO public.profiles(
  id, church_id, full_name, person_id, is_onboarding_complete
) VALUES
  ('d4000000-0000-0000-0000-000000000001',
   'd1000000-0000-0000-0000-000000000001', 'Synthetic profile A',
   'd5000000-0000-0000-0000-000000000001', true),
  ('d4000000-0000-0000-0000-000000000002',
   'd1000000-0000-0000-0000-000000000002', 'Synthetic profile B',
   'd5000000-0000-0000-0000-000000000002', true)
ON CONFLICT (id) DO UPDATE SET
  church_id = EXCLUDED.church_id,
  full_name = EXCLUDED.full_name,
  person_id = EXCLUDED.person_id,
  is_onboarding_complete = EXCLUDED.is_onboarding_complete;


SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO public.personal_devotions(id,owner_profile_id,person_id,kind,title,body,entry_date)
VALUES('d6000000-0000-0000-0000-000000000001','d4000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001','prayer','Synthetic guard','Synthetic',CURRENT_DATE);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"d4000000-0000-0000-0000-000000000001"}',true);
DO $$ BEGIN
 IF (SELECT count(*) FROM public.personal_devotions)<>1 THEN RAISE EXCEPTION 'Active account cannot read own note'; END IF;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO public.account_deletion_requests(id,user_id,status)
VALUES('d7000000-0000-0000-0000-000000000001','d4000000-0000-0000-0000-000000000001','processing');
INSERT INTO private.account_erasure_jobs(request_id,user_id,person_id)
VALUES('d7000000-0000-0000-0000-000000000001','d4000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"d4000000-0000-0000-0000-000000000001"}',true);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.personal_devotions) THEN RAISE EXCEPTION 'Erasing account can read note'; END IF;
 BEGIN
  INSERT INTO public.personal_devotions(owner_profile_id,person_id,kind,title,body,entry_date)
  VALUES('d4000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001','prayer','Blocked','Synthetic',CURRENT_DATE);
  RAISE EXCEPTION 'Erasing account can create note';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  INSERT INTO public.personal_devotion_prayer_days(devotion_id,owner_profile_id,prayer_date)
  VALUES('d6000000-0000-0000-0000-000000000001','d4000000-0000-0000-0000-000000000001',(now() AT TIME ZONE 'Asia/Seoul')::date);
  RAISE EXCEPTION 'Erasing account can add prayer day';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE target text; BEGIN
 FOREACH target IN ARRAY ARRAY['department_transfers','department_transfer_members','personal_devotions','personal_devotion_prayer_days','weekly_joint_groups'] LOOP
  IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid=format('public.%I',target)::regclass AND tgname='account_erasure_write_guard' AND tgenabled='O') THEN RAISE EXCEPTION 'Missing guard %',target; END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_policy WHERE polrelid=format('public.%I',target)::regclass AND polname='Account erasure access guard' AND NOT polpermissive) THEN RAISE EXCEPTION 'Missing restrictive policy %',target; END IF;
 END LOOP;
 RAISE NOTICE 'PASS: pending erasure cannot read/write private features; five feature guards installed';
END $$;
ROLLBACK;
