-- Staged erasure worker. Call only from a trusted server after explicit user confirmation.
-- Never delete Storage metadata in SQL: the worker must remove objects with Storage API.
BEGIN;
CREATE TABLE IF NOT EXISTS private.account_erasure_deployment (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 ready boolean NOT NULL DEFAULT false
);
ALTER TABLE private.account_erasure_deployment ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.account_erasure_deployment FROM PUBLIC,anon,authenticated;
INSERT INTO private.account_erasure_deployment(singleton,ready) VALUES(true,false) ON CONFLICT(singleton) DO NOTHING;
CREATE TABLE IF NOT EXISTS private.account_erasure_jobs (
 request_id uuid PRIMARY KEY REFERENCES public.account_deletion_requests(id),
 user_id uuid NOT NULL,
 person_id uuid,
 directory_ids uuid[] NOT NULL DEFAULT '{}',
 group_member_ids uuid[] NOT NULL DEFAULT '{}',
 storage_objects jsonb NOT NULL DEFAULT '[]',
 phase text NOT NULL DEFAULT 'prepared' CHECK(phase IN ('prepared','database_erased','completed')),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 completed_at timestamptz
);
CREATE UNIQUE INDEX IF NOT EXISTS account_erasure_user_once ON private.account_erasure_jobs(user_id);
ALTER TABLE private.account_erasure_jobs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.account_erasure_jobs FROM PUBLIC,anon,authenticated;
COMMENT ON TABLE private.account_erasure_jobs IS '[탈퇴 내부] 재개·복원 시 삭제 재적용을 위한 UUID/파일 경로 작업표. 연락처·본문 미복제. 운영 백업 보존기간 확정 및 작업표 파기 절차는 출시 전 필수.';

CREATE OR REPLACE FUNCTION public.account_access_allowed()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $function$
 SELECT auth.uid() IS NOT NULL AND NOT EXISTS(SELECT 1 FROM private.account_erasure_jobs WHERE user_id=auth.uid());
$function$;
REVOKE ALL ON FUNCTION public.account_access_allowed() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.account_access_allowed() TO authenticated,service_role;

CREATE OR REPLACE FUNCTION private.guard_erasing_actor()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE row_data jsonb;
BEGIN
 IF coalesce(auth.role(),'')='authenticated' AND NOT public.account_access_allowed() THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Account deletion is processing; writes are disabled.';
 END IF;
 IF coalesce(auth.role(),'')='authenticated' THEN
  row_data:=CASE WHEN TG_OP='DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
  IF EXISTS(SELECT 1 FROM private.account_erasure_jobs j WHERE
    j.user_id::text IN(row_data->>'profile_id',row_data->>'user_id',row_data->>'member_id')
    OR (TG_TABLE_NAME='profiles' AND j.user_id::text=row_data->>'id')
    OR j.person_id::text=row_data->>'person_id'
    OR EXISTS(SELECT 1 FROM unnest(j.directory_ids) d WHERE d::text IN(row_data->>'member_directory_id',row_data->>'directory_member_id',row_data->>'legacy_member_directory_id'))
    OR EXISTS(SELECT 1 FROM unnest(j.group_member_ids) g WHERE g::text=row_data->>'group_member_id')
  ) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='This person is being erased; related writes are disabled.'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.guard_erasing_actor() FROM PUBLIC,anon,authenticated;
DO $function$ DECLARE tab record; BEGIN
 FOR tab IN SELECT c.relname FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relkind='r'
 LOOP
  EXECUTE format('DROP TRIGGER IF EXISTS account_erasure_write_guard ON public.%I',tab.relname);
  EXECUTE format('CREATE TRIGGER account_erasure_write_guard BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION private.guard_erasing_actor()',tab.relname);
  -- Own request status and public policy remain readable during processing.
  IF tab.relname NOT IN ('account_deletion_requests','service_policy_versions') THEN
   EXECUTE format('DROP POLICY IF EXISTS "Account erasure access guard" ON public.%I',tab.relname);
   EXECUTE format('CREATE POLICY "Account erasure access guard" ON public.%I AS RESTRICTIVE FOR ALL TO authenticated USING ((select public.account_access_allowed())) WITH CHECK ((select public.account_access_allowed()))',tab.relname);
  END IF;
 END LOOP;
END;
$function$;
DROP POLICY IF EXISTS "Account erasure access guard" ON storage.objects;
CREATE POLICY "Account erasure access guard" ON storage.objects AS RESTRICTIVE FOR ALL TO authenticated
 USING ((select public.account_access_allowed())) WITH CHECK ((select public.account_access_allowed()));

CREATE OR REPLACE FUNCTION public.prepare_account_erasure(p_request_id uuid,p_user_id uuid,p_session_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE req public.account_deletion_requests; account public.profiles; job private.account_erasure_jobs; person_ids uuid[];
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Erasure worker only.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM private.account_erasure_deployment WHERE ready) THEN RAISE EXCEPTION USING ERRCODE='55000',MESSAGE='Erasure worker installation is not ready.'; END IF;
 PERFORM 1 FROM auth.users WHERE id=p_user_id FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM public.service_policy_versions WHERE is_current AND publication_ready)
   AND NOT EXISTS(SELECT 1 FROM auth.users WHERE id=p_user_id AND raw_app_meta_data->>'groo_erasure_test'='true') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Draft erasure only accepts synthetic accounts.';
 END IF;
 SELECT * INTO req FROM public.account_deletion_requests WHERE id=p_request_id AND user_id=p_user_id FOR UPDATE;
 IF NOT FOUND OR req.status NOT IN ('requested','needs_handoff','processing') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Active own deletion request required.';
 END IF;
 SELECT * INTO job FROM private.account_erasure_jobs WHERE request_id=p_request_id;
 IF FOUND THEN
  IF job.phase='prepared' THEN
   UPDATE private.account_erasure_jobs j SET storage_objects=(
    SELECT coalesce(jsonb_agg(DISTINCT object),'[]') FROM (
     SELECT value AS object FROM jsonb_array_elements(j.storage_objects)
     UNION SELECT jsonb_build_object('bucket_id',bucket_id,'name',name) FROM storage.objects
      WHERE owner_id=p_user_id::text OR owner=p_user_id OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'))
    ) pending
   ),updated_at=clock_timestamp() WHERE request_id=p_request_id RETURNING * INTO job;
  END IF;
  RETURN to_jsonb(job);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM auth.sessions WHERE id=p_session_id AND user_id=p_user_id AND created_at>now()-interval '15 minutes') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Recent sign-in required.';
 END IF;
 SELECT * INTO account FROM public.profiles WHERE id=p_user_id FOR UPDATE;
 IF coalesce(account.is_master,false) OR account.role::text IN ('admin','master') THEN
  UPDATE public.account_deletion_requests SET status='needs_handoff',updated_at=clock_timestamp() WHERE id=p_request_id;
  RETURN jsonb_build_object('phase','needs_handoff','request_id',p_request_id);
 END IF;
 SELECT array_agg(DISTINCT id) INTO person_ids FROM (
  SELECT id FROM public.people WHERE primary_profile_id=p_user_id
  UNION SELECT person_id FROM public.profiles WHERE id=p_user_id AND person_id IS NOT NULL
  UNION SELECT person_id FROM public.member_directory WHERE profile_id=p_user_id AND person_id IS NOT NULL
 ) ids;
 IF coalesce(cardinality(person_ids),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting person links require review before erasure.';
 END IF;
 job.person_id:=person_ids[1];
 IF job.person_id IS NOT NULL AND (
  EXISTS(SELECT 1 FROM public.profiles WHERE person_id=job.person_id AND id<>p_user_id)
  OR EXISTS(SELECT 1 FROM public.people WHERE id=job.person_id AND primary_profile_id IS NOT NULL AND primary_profile_id<>p_user_id)
  OR EXISTS(SELECT 1 FROM public.member_directory WHERE person_id=job.person_id AND profile_id IS NOT NULL AND profile_id<>p_user_id)
 ) THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Another account is linked to this person; review required.'; END IF;
 SELECT coalesce(array_agg(id),'{}') INTO job.directory_ids FROM public.member_directory WHERE person_id=job.person_id OR profile_id=p_user_id;
 SELECT coalesce(array_agg(id),'{}') INTO job.group_member_ids FROM public.group_members WHERE profile_id=p_user_id OR member_directory_id=ANY(job.directory_ids);
 -- Refuse contradictory legacy snapshots instead of guessing ownership.
 IF EXISTS(SELECT 1 FROM public.prayer_entries WHERE (member_id=p_user_id OR directory_member_id=ANY(job.directory_ids)) AND person_id IS NOT NULL AND person_id IS DISTINCT FROM job.person_id)
 OR EXISTS(SELECT 1 FROM public.attendance WHERE (directory_member_id=ANY(job.directory_ids) OR group_member_id=ANY(job.group_member_ids)) AND person_id IS NOT NULL AND person_id IS DISTINCT FROM job.person_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting record ownership requires review.';
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('bucket_id',bucket_id,'name',name)),'[]') INTO job.storage_objects
 FROM storage.objects WHERE owner_id=p_user_id::text OR owner=p_user_id
   OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'));
 INSERT INTO private.account_erasure_jobs(request_id,user_id,person_id,directory_ids,group_member_ids,storage_objects)
 VALUES(p_request_id,p_user_id,job.person_id,job.directory_ids,job.group_member_ids,job.storage_objects) RETURNING * INTO job;
 UPDATE public.account_deletion_requests SET status='processing',updated_at=clock_timestamp() WHERE id=p_request_id;
 RETURN to_jsonb(job);
END;
$function$;
REVOKE ALL ON FUNCTION public.prepare_account_erasure(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.prepare_account_erasure(uuid,uuid,uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.erase_account_database(p_request_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE job private.account_erasure_jobs; family uuid;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Erasure worker only.'; END IF;
 SELECT * INTO job FROM private.account_erasure_jobs WHERE request_id=p_request_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Prepared erasure job required.'; END IF;
 IF job.phase<>'prepared' THEN RETURN to_jsonb(job); END IF;
 IF EXISTS(SELECT 1 FROM auth.sessions WHERE user_id=job.user_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Revoke all sessions before erasure.';
 END IF;
 IF EXISTS(SELECT 1 FROM storage.objects WHERE owner_id=job.user_id::text OR owner=job.user_id OR (bucket_id='avatars' AND starts_with(name,job.user_id::text||'_')))
 OR EXISTS(SELECT 1 FROM storage.objects o JOIN jsonb_to_recordset(job.storage_objects) AS planned(bucket_id text,name text) ON planned.bucket_id=o.bucket_id AND planned.name=o.name) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove Storage objects through Storage API before erasure.';
 END IF;
 PERFORM 1 FROM public.profiles WHERE id=job.user_id FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.profiles WHERE id=job.user_id AND (coalesce(is_master,false) OR role::text IN ('admin','master'))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Administrator handoff required.';
 END IF;
 IF EXISTS(SELECT 1 FROM public.profiles WHERE person_id=job.person_id AND id<>job.user_id)
 OR EXISTS(SELECT 1 FROM public.member_directory WHERE person_id=job.person_id AND profile_id IS NOT NULL AND profile_id<>job.user_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person ownership changed; review required.';
 END IF;
 SELECT family_id INTO family FROM public.profiles WHERE id=job.user_id;
 -- Delete the subject's records; prayers authored for other people stay intact.
 DELETE FROM public.prayer_entries WHERE person_id=job.person_id
   OR (person_id IS NULL AND (member_id=job.user_id OR directory_member_id=ANY(job.directory_ids)));
 DELETE FROM public.attendance WHERE person_id=job.person_id
   OR (person_id IS NULL AND (directory_member_id=ANY(job.directory_ids) OR group_member_id=ANY(job.group_member_ids)));
 DELETE FROM public.attendance_roster_snapshot_events WHERE person_id=job.person_id
   OR "before"->>'person_id'=job.person_id::text OR "after"->>'person_id'=job.person_id::text;
 DELETE FROM public.attendance_roster_snapshot_members WHERE person_id=job.person_id;
 UPDATE public.attendance_roster_snapshot_events SET created_by=NULL WHERE created_by=job.user_id;
 DELETE FROM public.group_members WHERE id=ANY(job.group_member_ids);
 DELETE FROM public.member_directory WHERE id=ANY(job.directory_ids);
 DELETE FROM public.memberships WHERE person_id=job.person_id;
 DELETE FROM private.person_church_transfer_events WHERE person_id=job.person_id;
 UPDATE private.person_church_transfer_events SET actor_id=NULL WHERE actor_id=job.user_id;
 DELETE FROM public.fcm_tokens WHERE user_id=job.user_id;
 UPDATE public.no_meeting_days SET created_by=NULL WHERE created_by=job.user_id;
 -- Prevent profile FK updates from rehydrating a person while erasing it.
 DELETE FROM public.profiles WHERE id=job.user_id;
 DELETE FROM public.people WHERE id=job.person_id;
 IF family IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.profiles WHERE family_id=family) THEN
  DELETE FROM public.families f WHERE f.id=family AND NOT EXISTS(SELECT 1 FROM public.member_directory md WHERE md.family_name=f.name AND md.church_id=f.church_id);
 END IF;
 DELETE FROM public.phone_verifications WHERE user_id=job.user_id;
 DELETE FROM private.verified_phone_claims WHERE user_id=job.user_id;
 DELETE FROM public.user_policy_consents WHERE user_id=job.user_id;
 UPDATE private.account_erasure_jobs SET phase='database_erased',updated_at=clock_timestamp() WHERE request_id=job.request_id RETURNING * INTO job;
 RETURN to_jsonb(job);
END;
$function$;
REVOKE ALL ON FUNCTION public.erase_account_database(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.erase_account_database(uuid) TO service_role;

CREATE OR REPLACE FUNCTION private.finish_account_erasure_after_auth_delete()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE job private.account_erasure_jobs;
BEGIN
 SELECT * INTO job FROM private.account_erasure_jobs WHERE user_id=OLD.id FOR UPDATE;
 IF NOT FOUND THEN RETURN OLD; END IF;
 IF job.phase<>'database_erased' THEN RAISE EXCEPTION 'Finish database erasure before deleting Auth account'; END IF;
 UPDATE private.account_erasure_jobs SET phase='completed',completed_at=clock_timestamp(),updated_at=clock_timestamp() WHERE request_id=job.request_id;
 UPDATE public.account_deletion_requests SET status='completed',completed_at=clock_timestamp(),updated_at=clock_timestamp() WHERE id=job.request_id;
 RETURN OLD;
END;
$function$;
REVOKE ALL ON FUNCTION private.finish_account_erasure_after_auth_delete() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS finish_account_erasure ON auth.users;
CREATE TRIGGER finish_account_erasure AFTER DELETE ON auth.users FOR EACH ROW EXECUTE FUNCTION private.finish_account_erasure_after_auth_delete();
CREATE OR REPLACE FUNCTION public.get_account_erasure_receipt(p_request_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Erasure worker only.'; END IF;
 RETURN (SELECT jsonb_build_object('request_id',request_id,'phase',phase,'completed_at',completed_at) FROM private.account_erasure_jobs WHERE request_id=p_request_id);
END;
$function$;
REVOKE ALL ON FUNCTION public.get_account_erasure_receipt(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_account_erasure_receipt(uuid) TO service_role;
-- Enable only after every installed table has its protections and Auth completion trigger.
DO $function$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relkind='r'
  AND NOT EXISTS(SELECT 1 FROM pg_trigger t WHERE t.tgrelid=c.oid AND t.tgname='account_erasure_write_guard' AND NOT t.tgisinternal)) THEN
  RAISE EXCEPTION 'Missing erasure write guard';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relkind='r' AND c.relname NOT IN ('account_deletion_requests','service_policy_versions')
  AND NOT EXISTS(SELECT 1 FROM pg_policy p WHERE p.polrelid=c.oid AND p.polname='Account erasure access guard' AND NOT p.polpermissive)) THEN
  RAISE EXCEPTION 'Missing erasure access policy';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='auth.users'::regclass AND tgname='finish_account_erasure') THEN RAISE EXCEPTION 'Missing completion trigger'; END IF;
 UPDATE private.account_erasure_deployment SET ready=true WHERE singleton;
END;
$function$;
COMMIT;
