-- Preserve the irreversible processing state while a started job waits for handoff.
-- Local candidate only; apply after account_erasure_shared_media_handoff.sql.
BEGIN;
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
 -- A previous plan is not proof of current ownership. After an explicit
 -- service-side handoff, discard transferred objects before resuming deletion.
 UPDATE private.account_erasure_jobs saved
 SET storage_objects=(
  SELECT coalesce(jsonb_agg(planned.object),'[]'::jsonb)
  FROM jsonb_array_elements(saved.storage_objects) AS planned(object)
  WHERE NOT EXISTS(SELECT 1 FROM storage.objects current_object
    WHERE current_object.bucket_id=planned.object->>'bucket_id'
      AND current_object.name=planned.object->>'name'
      AND NOT coalesce((current_object.owner_id=p_user_id::text OR current_object.owner=p_user_id
        OR (current_object.bucket_id='avatars' AND current_object.owner_id IS NULL
          AND current_object.owner IS NULL AND starts_with(current_object.name,p_user_id::text||'_'))
        OR (current_object.bucket_id='inquiry-private-images'
          AND current_object.owner_id=p_user_id::text
          AND split_part(current_object.name,'/',1)=p_user_id::text)),false)
  )),updated_at=clock_timestamp()
 WHERE saved.request_id=p_request_id AND saved.phase='prepared';
 -- A service-role worker bypasses Storage RLS. Do not erase church media or
 -- another person's inquiry replies merely because the uploader has left office.
 -- Also inspect saved plans: ownership transfer cannot authorize an old plan.
 IF EXISTS(
  SELECT 1 FROM storage.objects object
  WHERE (object.owner_id=p_user_id::text OR object.owner=p_user_id
    OR EXISTS(SELECT 1 FROM private.account_erasure_jobs saved,
      jsonb_to_recordset(saved.storage_objects) AS planned(bucket_id text,name text)
      WHERE saved.request_id=p_request_id AND planned.bucket_id=object.bucket_id AND planned.name=object.name))
    AND (object.bucket_id NOT IN ('avatars','inquiry_images','inquiry-private-images')
      OR (object.bucket_id='inquiry_images' AND split_part(object.name,'/',1)<>p_user_id::text)
      OR (object.bucket_id='inquiry-private-images'
        AND (split_part(object.name,'/',1)<>p_user_id::text OR object.owner_id<>p_user_id::text)))
 ) THEN
  UPDATE public.account_deletion_requests
  SET status=CASE WHEN EXISTS(SELECT 1 FROM private.account_erasure_jobs WHERE request_id=p_request_id)
    THEN 'processing' ELSE 'needs_handoff' END,updated_at=clock_timestamp()
  WHERE id=p_request_id;
  RETURN jsonb_build_object('phase','needs_handoff','request_id',p_request_id);
 END IF;
 SELECT * INTO job FROM private.account_erasure_jobs WHERE request_id=p_request_id;
 IF FOUND THEN
  UPDATE public.account_deletion_requests SET status='processing',updated_at=clock_timestamp() WHERE id=p_request_id;
  IF job.phase='prepared' THEN
   UPDATE private.account_erasure_jobs j SET storage_objects=(
    SELECT coalesce(jsonb_agg(DISTINCT object),'[]') FROM (
     SELECT value AS object FROM jsonb_array_elements(j.storage_objects)
     UNION SELECT jsonb_build_object('bucket_id',bucket_id,'name',name) FROM storage.objects
      WHERE owner_id=p_user_id::text OR owner=p_user_id
        OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'))
        OR (bucket_id='inquiry-private-images' AND owner_id=p_user_id::text
          AND split_part(name,'/',1)=p_user_id::text)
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
   OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'))
   OR (bucket_id='inquiry-private-images' AND owner_id=p_user_id::text
     AND split_part(name,'/',1)=p_user_id::text);
 INSERT INTO private.account_erasure_jobs(request_id,user_id,person_id,directory_ids,group_member_ids,storage_objects)
 VALUES(p_request_id,p_user_id,job.person_id,job.directory_ids,job.group_member_ids,job.storage_objects) RETURNING * INTO job;
 UPDATE public.account_deletion_requests SET status='processing',updated_at=clock_timestamp() WHERE id=p_request_id;
 RETURN to_jsonb(job);
END;
$function$;
REVOKE ALL ON FUNCTION public.prepare_account_erasure(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.prepare_account_erasure(uuid,uuid,uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.cancel_account_deletion(p_request_id uuid)
RETURNS public.account_deletion_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE saved public.account_deletion_requests;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 PERFORM 1 FROM auth.users WHERE id=auth.uid() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 IF EXISTS(SELECT 1 FROM private.account_erasure_jobs WHERE user_id=auth.uid()) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Deletion has started and cannot be cancelled.';
 END IF;
 UPDATE public.account_deletion_requests SET status='cancelled',updated_at=clock_timestamp()
 WHERE id=p_request_id AND user_id=auth.uid() AND status IN ('requested','needs_handoff') RETURNING * INTO saved;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Request cannot be cancelled.'; END IF;
 RETURN saved;
END;
$function$;
REVOKE ALL ON FUNCTION public.cancel_account_deletion(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.cancel_account_deletion(uuid) TO authenticated;
COMMIT;
