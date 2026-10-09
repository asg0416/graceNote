-- LOCAL network-none clone only: Storage rows below simulate files, never run on hosted Storage.
\set ON_ERROR_STOP on
BEGIN;
-- The archive was restored with --no-acl: restore only the worker privileges
-- needed by this local transaction; the grant rolls back with the fixture.
GRANT SELECT, UPDATE ON auth.users TO postgres;
GRANT SELECT ON auth.sessions TO postgres;
-- Fileless Storage simulation on a network-isolated local clone only.
SET LOCAL storage.allow_delete_query = 'true';
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $test$
<<fixture>>
DECLARE
 account_id uuid := gen_random_uuid(); other_id uuid := gen_random_uuid();
 person_id uuid := gen_random_uuid(); request_id uuid := gen_random_uuid();
 session_id uuid := gen_random_uuid(); church_id uuid := gen_random_uuid();
 result jsonb; file_name text;
BEGIN
 IF to_regclass('public.member_directory') IS NOT NULL OR to_regclass('public.group_members') IS NOT NULL THEN
  RAISE EXCEPTION 'Test requires retired legacy tables';
 END IF;
 INSERT INTO auth.users(id,email,raw_user_meta_data,raw_app_meta_data) VALUES
  (account_id,'canonical-erasure-'||account_id||'@example.invalid','{}','{"groo_erasure_test":true}'),
  (other_id,'canonical-erasure-'||other_id||'@example.invalid','{}','{"groo_erasure_test":true}');
 INSERT INTO public.churches(id,name) VALUES(church_id,'Synthetic canonical erasure church');
 INSERT INTO public.people(id,church_id,display_name,primary_profile_id)
 VALUES(person_id,church_id,'Synthetic erasure person',account_id);
 UPDATE public.profiles SET person_id=fixture.person_id,church_id=fixture.church_id,role='member',is_master=false WHERE id=account_id;
 INSERT INTO public.account_deletion_requests(id,user_id,status) VALUES(request_id,account_id,'requested');
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES(session_id,account_id,now(),now());
 file_name:=account_id::text||'/synthetic.png';
 INSERT INTO storage.objects(bucket_id,name,owner_id)
 VALUES('inquiry-private-images',file_name,account_id::text);

 BEGIN
  PERFORM public.prepare_account_erasure(request_id,other_id,session_id);
  RAISE EXCEPTION 'FAIL: another account prepared this request';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 result:=public.prepare_account_erasure(request_id,account_id,session_id);
 IF result->>'phase'<>'prepared' OR (result->>'person_id')::uuid<>person_id
    OR jsonb_array_length(result->'storage_objects')<>1 THEN
  RAISE EXCEPTION 'FAIL: person-only preparation or private media plan failed';
 END IF;
 RAISE NOTICE 'PASS: person-only preparation and private attachment plan';

 PERFORM public.record_account_erasure_cache_cleanup(request_id,'private_cache_expiry_unconfirmed',0,0,1);
 -- Simulate Storage API removal. Retried preparation must retain the cache receipt.
 DELETE FROM storage.objects WHERE bucket_id='inquiry-private-images' AND name=file_name;
 result:=public.prepare_account_erasure(request_id,account_id,session_id);
 IF result->>'cache_cleanup_state'<>'private_cache_expiry_unconfirmed'
    OR (result->>'purge_failed_count')::integer<>1 THEN
  RAISE EXCEPTION 'FAIL: retry lost the original cache receipt';
 END IF;
 BEGIN
  PERFORM public.record_account_erasure_cache_cleanup(request_id,'no_owned_media',0,0,0);
  RAISE EXCEPTION 'FAIL: retry rewrote the immutable cache receipt';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 DELETE FROM auth.sessions WHERE id=session_id;
 result:=public.erase_account_database(request_id);
 IF result->>'phase'<>'database_erased' THEN RAISE EXCEPTION 'FAIL: database erasure'; END IF;
 IF EXISTS(SELECT 1 FROM public.people p WHERE p.id=person_id) THEN RAISE EXCEPTION 'FAIL: erased identity remains'; END IF;
 IF NOT EXISTS(SELECT 1 FROM auth.users WHERE id=other_id) THEN RAISE EXCEPTION 'FAIL: another account erased'; END IF;
 RAISE NOTICE 'PASS: receipt survives retry; own identity erased; other account preserved';
END;
$test$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
