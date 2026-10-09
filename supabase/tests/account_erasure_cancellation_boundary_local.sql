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

-- Every subtransaction rolls back its fileless metadata without touching actual files.
DO $$ DECLARE result jsonb; BEGIN
 BEGIN
  INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('iam-images','erasure-shared-test.png','cc000000-0000-0000-0000-000000000003');
  result:=public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
  IF result->>'phase'<>'needs_handoff' THEN RAISE EXCEPTION 'FAIL: former admin public file enters deletion plan'; END IF;
  IF EXISTS(SELECT 1 FROM private.account_erasure_jobs WHERE user_id='cc000000-0000-0000-0000-000000000003') THEN RAISE EXCEPTION 'FAIL: handoff created erasure job'; END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback synthetic media';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN RAISE NOTICE 'PASS: former admin shared media needs handoff before preparation'; END;
 BEGIN
  INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('inquiry_images','cc000000-0000-0000-0000-000000000002/admin-reply-test.png','cc000000-0000-0000-0000-000000000003');
  result:=public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
  IF result->>'phase'<>'needs_handoff' THEN RAISE EXCEPTION 'FAIL: reply in another user folder enters deletion plan'; END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback synthetic media';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN RAISE NOTICE 'PASS: other person inquiry reply needs handoff'; END;
 BEGIN
  INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('inquiry_images','cc000000-0000-0000-0000-000000000003/personal-test.png','cc000000-0000-0000-0000-000000000003');
  result:=public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
  IF result->>'phase'<>'prepared' OR jsonb_array_length(result->'storage_objects')<>1 THEN RAISE EXCEPTION 'FAIL: personal inquiry deletion regressed'; END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback synthetic media';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN RAISE NOTICE 'PASS: personal inquiry remains deletable'; END;
 BEGIN
  INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('inquiry-private-images','cc000000-0000-0000-0000-000000000003/private-test.png','cc000000-0000-0000-0000-000000000003');
  result:=public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
  IF result->>'phase'<>'prepared' OR NOT EXISTS(
    SELECT 1 FROM jsonb_to_recordset(result->'storage_objects') AS planned(bucket_id text,name text)
    WHERE planned.bucket_id='inquiry-private-images' AND planned.name='cc000000-0000-0000-0000-000000000003/private-test.png'
  ) THEN RAISE EXCEPTION 'FAIL: owned private inquiry image missing from erasure plan'; END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback synthetic media';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN RAISE NOTICE 'PASS: private inquiry media with matching owner folder is deletable'; END;
 BEGIN
  INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('inquiry-private-images','cc000000-0000-0000-0000-000000000002/wrong-folder-test.png','cc000000-0000-0000-0000-000000000003');
  result:=public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
  IF result->>'phase'<>'needs_handoff' THEN RAISE EXCEPTION 'FAIL: private object with another user folder enters deletion plan'; END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback synthetic media';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN RAISE NOTICE 'PASS: private object with mismatched owner folder is protected'; END;
 result:=public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
 IF result->>'phase'<>'prepared' THEN RAISE EXCEPTION 'FAIL: ordinary account cannot prepare erasure'; END IF;
 BEGIN
  INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('iam-images','erasure-prepared-owned.png','cc000000-0000-0000-0000-000000000003');
  UPDATE private.account_erasure_jobs SET storage_objects='[{"bucket_id":"iam-images","name":"erasure-prepared-owned.png"}]' WHERE request_id=(SELECT id FROM erasure_request);
  result:=public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
  IF result->>'phase'<>'needs_handoff' THEN RAISE EXCEPTION 'FAIL: prepared retry bypassed handoff'; END IF;
  IF (SELECT status FROM public.account_deletion_requests WHERE id=(SELECT id FROM erasure_request))<>'processing' THEN
   RAISE EXCEPTION 'FAIL: started erasure was advertised as cancellable handoff';
  END IF;
  PERFORM set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}',true);
  BEGIN
   PERFORM public.cancel_account_deletion((SELECT id FROM erasure_request));
   RAISE EXCEPTION 'FAIL: started erasure cancelled';
  EXCEPTION WHEN insufficient_privilege THEN
   IF SQLERRM<>'Deletion has started and cannot be cancelled.' THEN RAISE; END IF;
  END;
  PERFORM set_config('request.jwt.claims','{"role":"service_role"}',true);
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback synthetic media';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN RAISE NOTICE 'PASS: existing prepared job still requires shared media handoff'; END;
 INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('iam-images','erasure-old-plan-test.png','cc000000-0000-0000-0000-000000000001');
 UPDATE private.account_erasure_jobs SET storage_objects='[{"bucket_id":"iam-images","name":"erasure-old-plan-test.png"}]' WHERE request_id=(SELECT id FROM erasure_request);
 UPDATE public.account_deletion_requests SET status='needs_handoff' WHERE id=(SELECT id FROM erasure_request);
 result:=public.prepare_account_erasure((SELECT id FROM erasure_request),'cc000000-0000-0000-0000-000000000003','ff300000-0000-0000-0000-000000000001');
 IF result->>'phase'<>'prepared' OR jsonb_array_length(result->'storage_objects')<>0 THEN RAISE EXCEPTION 'FAIL: transferred file retained in old deletion plan or resume blocked'; END IF;
 IF (SELECT status FROM public.account_deletion_requests WHERE id=(SELECT id FROM erasure_request))<>'processing' THEN RAISE EXCEPTION 'FAIL: old handoff status not normalized on resume'; END IF;
 RAISE NOTICE 'PASS: ownership handoff removes stale target and resumes personal erasure';
 PERFORM public.record_account_erasure_cache_cleanup(
  (SELECT id FROM erasure_request),'public_cache_expiry_unconfirmed',1,0,1);
 IF NOT EXISTS (
  SELECT 1 FROM (SELECT public.get_account_erasure_receipt((SELECT id FROM erasure_request)) AS receipt) saved
  WHERE saved.receipt->>'phase'='prepared'
    AND saved.receipt->>'cache_cleanup_state'='public_cache_expiry_unconfirmed'
    AND (saved.receipt->>'public_object_count')::integer=1
    AND NOT (saved.receipt ? 'user_id')
    AND NOT (saved.receipt ? 'storage_objects')
 ) THEN RAISE EXCEPTION 'FAIL: cache receipt leaks identity or omits status'; END IF;
 PERFORM public.record_account_erasure_cache_cleanup(
  (SELECT id FROM erasure_request),'public_cache_expiry_unconfirmed',1,0,1);
 BEGIN
  PERFORM public.record_account_erasure_cache_cleanup(
   (SELECT id FROM erasure_request),'private_media_removed',0,1,0);
  RAISE EXCEPTION 'FAIL: cache cleanup receipt is mutable';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: cache receipt is idempotent and immutable'; END;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
