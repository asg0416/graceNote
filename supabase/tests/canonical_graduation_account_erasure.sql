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

INSERT INTO public.departments(id,church_id,name) VALUES
 ('d8100000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','Synthetic graduated department');
INSERT INTO public.person_department_details(person_id,department_id,notes)
 VALUES('d5000000-0000-0000-0000-000000000001','d8100000-0000-0000-0000-000000000001','Synthetic private department note');
INSERT INTO public.personal_devotion_prayer_days(devotion_id,owner_profile_id,prayer_date)
 VALUES('d6000000-0000-0000-0000-000000000001','d4000000-0000-0000-0000-000000000001',(now() AT TIME ZONE 'Asia/Seoul')::date);
INSERT INTO public.department_transfers(id,church_id,source_department_id,graduation_year,status) VALUES
 ('d8200000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','d8100000-0000-0000-0000-000000000001',2026,'pending');
INSERT INTO public.department_transfer_members(transfer_id,person_id) VALUES
 ('d8200000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001');
INSERT INTO public.people(id,church_id,display_name) VALUES
 ('d5000000-0000-0000-0000-000000000003','d1000000-0000-0000-0000-000000000001','Synthetic other graduate');
INSERT INTO public.department_transfers(id,church_id,source_department_id,graduation_year,status) VALUES
 ('d8200000-0000-0000-0000-000000000002','d1000000-0000-0000-0000-000000000001','d8100000-0000-0000-0000-000000000001',2025,'partial');
INSERT INTO public.department_transfer_members(transfer_id,person_id,status,destination_department_id,accepted_at) VALUES
 ('d8200000-0000-0000-0000-000000000002','d5000000-0000-0000-0000-000000000001','accepted','d8100000-0000-0000-0000-000000000001',now());
INSERT INTO public.department_transfer_members(transfer_id,person_id) VALUES
 ('d8200000-0000-0000-0000-000000000002','d5000000-0000-0000-0000-000000000003');
INSERT INTO public.account_deletion_requests(id,user_id,status)
 VALUES('d7000000-0000-0000-0000-000000000001','d4000000-0000-0000-0000-000000000001','processing');
INSERT INTO private.account_erasure_jobs(request_id,user_id,person_id)
 VALUES('d7000000-0000-0000-0000-000000000001','d4000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001');
SELECT public.erase_account_database('d7000000-0000-0000-0000-000000000001')->>'phase' AS result;
SELECT public.erase_account_database('d7000000-0000-0000-0000-000000000001')->>'phase' AS retry;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.people WHERE id='d5000000-0000-0000-0000-000000000001')
 OR EXISTS(SELECT 1 FROM public.person_department_details WHERE person_id='d5000000-0000-0000-0000-000000000001')
 OR EXISTS(SELECT 1 FROM public.personal_devotions WHERE owner_profile_id='d4000000-0000-0000-0000-000000000001')
 OR EXISTS(SELECT 1 FROM public.personal_devotion_prayer_days WHERE owner_profile_id='d4000000-0000-0000-0000-000000000001')
 OR EXISTS(SELECT 1 FROM public.department_transfer_members WHERE person_id='d5000000-0000-0000-0000-000000000001')
 OR EXISTS(SELECT 1 FROM public.department_transfers WHERE id='d8200000-0000-0000-0000-000000000001') THEN
  RAISE EXCEPTION 'FAIL: personal new-feature data remains';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.people WHERE id='d5000000-0000-0000-0000-000000000002') THEN
  RAISE EXCEPTION 'FAIL: other person removed';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.department_transfer_members WHERE person_id='d5000000-0000-0000-0000-000000000003' AND status='pending')
 OR NOT EXISTS(SELECT 1 FROM public.department_transfers WHERE id='d8200000-0000-0000-0000-000000000002' AND status='pending') THEN
  RAISE EXCEPTION 'FAIL: shared graduation batch or other graduate damaged';
 END IF;
 RAISE NOTICE 'PASS: graduate account erasure and retry clear own new features, preserve other person';
END $$;
ROLLBACK;
