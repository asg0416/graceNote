-- LOCAL NETWORK-NONE CLONE ONLY. Storage metadata below is a fileless simulation, never run on hosted Supabase. All fixtures roll back.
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
INSERT INTO public.account_admin_scopes(account_id,church_id,scope_role)
 VALUES('cc000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','church_admin');
INSERT INTO public.groups(id, church_id, department_id, name) VALUES
 ('dd000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic group');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic leader', 'Synthetic group', 'cc000000-0000-0000-0000-000000000002', 'leader');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic member', 'Synthetic group', 'cc000000-0000-0000-0000-000000000003', 'member');
INSERT INTO public.people(id, church_id, display_name) VALUES
 ('ee000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic outside person');

UPDATE auth.users SET raw_app_meta_data=jsonb_build_object('groo_erasure_test',true) WHERE id='cc000000-0000-0000-0000-000000000003';
CREATE TEMP TABLE erasure_target AS SELECT person_id FROM public.profiles WHERE id='cc000000-0000-0000-0000-000000000003';
GRANT SELECT ON erasure_target TO authenticated,service_role;
INSERT INTO public.weeks(id,church_id,week_date) VALUES('ff100000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','2026-09-06');
INSERT INTO public.prayer_entries(id,week_id,group_id,person_id,directory_member_id,member_id,author_id,content,status)
SELECT 'ff200000-0000-0000-0000-000000000001','ff100000-0000-0000-0000-000000000001','dd000000-0000-0000-0000-000000000001',person_id,id,profile_id,profile_id,'Synthetic private subject prayer','published'
FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000003';
INSERT INTO public.prayer_entries(id,week_id,group_id,person_id,directory_member_id,member_id,author_id,content,status)
SELECT 'ff200000-0000-0000-0000-000000000002','ff100000-0000-0000-0000-000000000001','dd000000-0000-0000-0000-000000000001',person_id,id,profile_id,'cc000000-0000-0000-0000-000000000003','Synthetic prayer for another person','published'
FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000002';
INSERT INTO public.attendance(week_id,person_id,directory_member_id,group_id,status)
SELECT 'ff100000-0000-0000-0000-000000000001',person_id,id,'dd000000-0000-0000-0000-000000000001','present'
FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000003';
CREATE TEMP TABLE erasure_attendance_ids AS SELECT id FROM public.attendance WHERE person_id IN(SELECT person_id FROM erasure_target);
INSERT INTO public.attendance_roster_snapshots(id,church_id,department_id,week_id)
VALUES('ff400000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','ff100000-0000-0000-0000-000000000001');
INSERT INTO public.attendance_roster_snapshot_members(id,snapshot_id,person_id,display_name,attendance_status)
SELECT 'ff400000-0000-0000-0000-000000000002','ff400000-0000-0000-0000-000000000001',person_id,'Synthetic erased snapshot name','present' FROM erasure_target;
INSERT INTO public.attendance_roster_snapshot_members(id,snapshot_id,person_id,display_name,attendance_status)
SELECT 'ff400000-0000-0000-0000-000000000003','ff400000-0000-0000-0000-000000000001',person_id,'Synthetic other snapshot name','late' FROM public.profiles WHERE id='cc000000-0000-0000-0000-000000000002';
INSERT INTO public.attendance_roster_snapshot_events(id,snapshot_id,person_id,event_type,"after")
SELECT 'ff400000-0000-0000-0000-000000000004',snapshot_id,person_id,'member_added',to_jsonb(sm) FROM public.attendance_roster_snapshot_members sm WHERE id='ff400000-0000-0000-0000-000000000002';
CREATE TEMP TABLE erasure_other_snapshot_before AS SELECT * FROM public.attendance_roster_snapshot_members WHERE id='ff400000-0000-0000-0000-000000000003';
INSERT INTO public.fcm_tokens(user_id,token) VALUES('cc000000-0000-0000-0000-000000000003','synthetic-erasure-token');
INSERT INTO public.phone_verifications(phone,code,user_id,expires_at) VALUES('01000000093','112233','cc000000-0000-0000-0000-000000000003',now()+interval '1 minute');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES('ff300000-0000-0000-0000-000000000001','cc000000-0000-0000-0000-000000000003',now()-interval '1 hour',now());
-- Fileless objects simulate Storage ordering solely in this isolated database.
INSERT INTO storage.buckets(id,name) VALUES('erasure-simulation','erasure-simulation');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}',true);
SELECT public.record_policy_consents('2026-09-07-draft.1',true,true,true,false,false);
CREATE TEMP TABLE erasure_request AS SELECT (public.request_account_deletion(true)).id;
GRANT SELECT ON erasure_request TO service_role;
DO $$ BEGIN
 BEGIN
  PERFORM public.prepare_account_erasure((SELECT id FROM erasure_request),auth.uid(),'ff300000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: client started worker directly';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: erasure worker is service only'; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'FAIL: stale login started erasure';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: recent sign-in required'; END;
END $$;
UPDATE auth.sessions SET created_at=now() WHERE id='ff300000-0000-0000-0000-000000000001';
SELECT public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001')->>'phase' AS prepared;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ BEGIN
 IF public.account_access_allowed() THEN RAISE EXCEPTION 'FAIL: deleting account still active'; END IF;
 IF EXISTS(SELECT 1 FROM public.profiles) THEN RAISE EXCEPTION 'FAIL: deleting account can still read private data'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.account_deletion_requests WHERE user_id=auth.uid() AND status='processing') THEN RAISE EXCEPTION 'FAIL: own processing status hidden'; END IF;
 BEGIN
  PERFORM public.record_policy_consents('2026-09-07-draft.1',true,true,true,false,false);
  RAISE EXCEPTION 'FAIL: old access token can write through definer RPC';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: erasing account cannot read private data or write via RPC'; END;
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  UPDATE public.member_directory SET notes='Synthetic forbidden rewrite' WHERE person_id IN(SELECT person_id FROM erasure_target);
  RAISE EXCEPTION 'FAIL: administrator can rewrite deleting person';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: another administrator cannot rewrite deleting person'; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.erase_account_database((SELECT id FROM erasure_request));
  RAISE EXCEPTION 'FAIL: data erased before session revocation';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: sessions must be revoked first'; END;
 BEGIN
  DELETE FROM auth.users WHERE id='cc000000-0000-0000-0000-000000000003';
  RAISE EXCEPTION 'FAIL: Auth deleted before database erasure';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM <> 'Finish database erasure before deleting Auth account' THEN RAISE; END IF;
  RAISE NOTICE 'PASS: premature Auth deletion rolls back';
 END;
END $$;
-- Simulate Auth signOut and Storage remove only for fileless local fixtures.
DELETE FROM auth.sessions WHERE user_id='cc000000-0000-0000-0000-000000000003';
DO $$ BEGIN
 INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('erasure-simulation','synthetic-file.txt','cc000000-0000-0000-0000-000000000003');
 BEGIN
  PERFORM public.erase_account_database((SELECT id FROM erasure_request));
  RAISE EXCEPTION 'FAIL: data erased before Storage removal';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: Storage must be removed first'; END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='Rollback fileless Storage simulation';
EXCEPTION WHEN SQLSTATE 'ZX001' THEN RAISE NOTICE 'PASS: Storage fixture rolled back without direct deletion';
END $$;
SELECT public.erase_account_database((SELECT id FROM erasure_request))->>'phase' AS erased;
SELECT public.erase_account_database((SELECT id FROM erasure_request))->>'phase' AS idempotent_retry;
DELETE FROM auth.users WHERE id='cc000000-0000-0000-0000-000000000003';
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM auth.users WHERE id='cc000000-0000-0000-0000-000000000003')
  OR EXISTS(SELECT 1 FROM public.profiles WHERE id='cc000000-0000-0000-0000-000000000003')
  OR EXISTS(SELECT 1 FROM public.people WHERE id IN(SELECT person_id FROM erasure_target))
  OR EXISTS(SELECT 1 FROM public.member_directory WHERE person_id IN(SELECT person_id FROM erasure_target))
  OR EXISTS(SELECT 1 FROM public.memberships WHERE person_id IN(SELECT person_id FROM erasure_target))
  OR EXISTS(SELECT 1 FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000001')
  OR EXISTS(SELECT 1 FROM public.attendance WHERE id IN(SELECT id FROM erasure_attendance_ids))
  OR EXISTS(SELECT 1 FROM public.attendance_roster_snapshot_members WHERE id='ff400000-0000-0000-0000-000000000002')
  OR EXISTS(SELECT 1 FROM public.attendance_roster_snapshot_events WHERE id='ff400000-0000-0000-0000-000000000004')
  OR EXISTS(SELECT 1 FROM public.fcm_tokens WHERE token='synthetic-erasure-token')
  OR EXISTS(SELECT 1 FROM public.phone_verifications WHERE user_id='cc000000-0000-0000-0000-000000000003')
  OR EXISTS(SELECT 1 FROM public.user_policy_consents WHERE user_id='cc000000-0000-0000-0000-000000000003') THEN
   RAISE EXCEPTION 'FAIL: own structured data remains'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000002' AND content='Synthetic prayer for another person' AND author_id IS NULL AND person_id IS NOT NULL) THEN
  RAISE EXCEPTION 'FAIL: other person prayer changed or lost'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.account_deletion_requests WHERE id IN(SELECT id FROM erasure_request) AND status='completed' AND user_id IS NULL AND completed_at IS NOT NULL) THEN
  RAISE EXCEPTION 'FAIL: completed receipt missing'; END IF;
 IF EXISTS((SELECT * FROM public.attendance_roster_snapshot_members WHERE id='ff400000-0000-0000-0000-000000000003' EXCEPT SELECT * FROM erasure_other_snapshot_before)
  UNION ALL(SELECT * FROM erasure_other_snapshot_before EXCEPT SELECT * FROM public.attendance_roster_snapshot_members WHERE id='ff400000-0000-0000-0000-000000000003')) THEN RAISE EXCEPTION 'FAIL: other person snapshot changed'; END IF;
 RAISE NOTICE 'PASS: account and own structured records erased; other person prayer and snapshot preserved; receipt completed';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
