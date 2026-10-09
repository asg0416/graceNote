-- Exact pre-transition worker and transfer definitions.
BEGIN;
CREATE OR REPLACE FUNCTION public.erase_account_database(p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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

CREATE OR REPLACE FUNCTION public.prepare_account_erasure(p_request_id uuid, p_user_id uuid, p_session_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  WHERE EXISTS(SELECT 1 FROM storage.objects current_object
    WHERE current_object.bucket_id=planned.object->>'bucket_id'
      AND current_object.name=planned.object->>'name'
      AND (current_object.owner_id=p_user_id::text OR current_object.owner=p_user_id
        OR (current_object.bucket_id='avatars' AND current_object.owner_id IS NULL
          AND current_object.owner IS NULL AND starts_with(current_object.name,p_user_id::text||'_'))))
 ),updated_at=clock_timestamp()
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
    AND (object.bucket_id NOT IN ('avatars','inquiry_images')
      OR (object.bucket_id='inquiry_images' AND split_part(object.name,'/',1)<>p_user_id::text))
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

CREATE OR REPLACE FUNCTION public.transfer_person_to_church(p_person_id uuid, p_destination_church_id uuid, p_destination_department_id uuid, p_destination_group_id uuid DEFAULT NULL::uuid, p_reason text DEFAULT NULL::text)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_person public.people%rowtype;
 v_profile public.profiles%rowtype;
 v_source uuid;
 v_source_churches uuid[];
 v_group_name text;
 v_prior_memberships jsonb;
 v_result public.member_directory;
 v_now timestamptz:=now();
 v_week date:=(now() AT TIME ZONE 'Asia/Seoul')::date-extract(dow FROM now() AT TIME ZONE 'Asia/Seoul')::integer;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' AND NOT coalesce(public.check_is_master(),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Only the platform administrator can transfer a person between churches.';
 END IF;
 IF nullif(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A transfer reason is required'; END IF;
 SELECT * INTO v_person FROM public.people WHERE id=p_person_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Person not found'; END IF;
 -- The person's church_id is a nullable compatibility cache, not the source
 -- of affiliation truth. Require current periods and explicit projections to
 -- agree; never guess from names, phone numbers or the cached church.
 SELECT array_agg(DISTINCT source.church_id) INTO v_source_churches FROM (
  SELECT m.church_id FROM public.memberships m WHERE m.person_id=p_person_id
   AND m.starts_at<=v_now AND (m.ends_at IS NULL OR m.ends_at>v_now)
   AND m.status IN ('active','inactive')
  UNION
  SELECT d.church_id FROM public.member_directory d WHERE d.person_id=p_person_id
   AND d.is_active IS NOT FALSE
  UNION
  SELECT p.church_id FROM public.profiles p WHERE (p.person_id=p_person_id OR p.id=v_person.primary_profile_id)
   AND p.church_id IS NOT NULL
 ) source WHERE source.church_id IS NOT NULL;
 IF coalesce(cardinality(v_source_churches),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Resolve conflicting current church affiliations before transferring';
 END IF;
 v_source:=v_source_churches[1];
 IF v_source=p_destination_church_id THEN RAISE EXCEPTION 'The person already belongs to the destination church'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.departments WHERE id=p_destination_department_id AND church_id=p_destination_church_id AND is_active IS NOT FALSE) THEN
  RAISE EXCEPTION 'Destination department is not active in the destination church';
 END IF;
 IF p_destination_group_id IS NOT NULL THEN
  SELECT name INTO v_group_name FROM public.groups WHERE id=p_destination_group_id
   AND church_id=p_destination_church_id AND department_id=p_destination_department_id AND is_active IS NOT FALSE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Destination group is not active in the destination department'; END IF;
 END IF;
 IF (SELECT count(*) FROM public.profiles WHERE person_id=p_person_id OR id=v_person.primary_profile_id)>1 THEN RAISE EXCEPTION 'Resolve multiple linked accounts before transferring'; END IF;
 SELECT * INTO v_profile FROM public.profiles WHERE person_id=p_person_id OR id=v_person.primary_profile_id FOR UPDATE;
 IF FOUND AND v_profile.person_id IS NOT NULL AND v_profile.person_id<>p_person_id THEN
  RAISE EXCEPTION 'Conflicting canonical account link';
 END IF;
 IF FOUND AND (v_profile.is_master OR v_profile.admin_status='approved') THEN
  RAISE EXCEPTION 'Revoke church administrator authority before transferring this account';
 END IF;
 IF EXISTS(SELECT 1 FROM public.regrouping_plan_assignments a JOIN public.regrouping_seasons s ON s.id=a.season_id
   WHERE a.person_id=p_person_id AND s.church_id=v_source AND coalesce(a.starts_week_date,s.effective_week_date)>v_week) THEN
  RAISE EXCEPTION 'Remove future source-church season assignments before transferring';
 END IF;
 -- Lock the affected legacy projections while canonical history is transitioned.
 PERFORM 1 FROM public.member_directory WHERE person_id=p_person_id FOR UPDATE;
 PERFORM 1 FROM public.memberships WHERE person_id=p_person_id FOR UPDATE;
 SELECT coalesce(jsonb_agg(to_jsonb(m)),'[]'::jsonb) INTO v_prior_memberships
 FROM public.memberships m WHERE m.person_id=p_person_id;
 -- Existing projection guards still read this cache. Derive it from the
 -- validated source before touching legacy rows, within the same transaction.
 UPDATE public.people SET church_id=v_source WHERE id=p_person_id
  AND church_id IS DISTINCT FROM v_source;
 UPDATE public.member_directory SET is_active=false,left_at=coalesce(left_at,v_now),profile_id=NULL,is_linked=false
 WHERE person_id=p_person_id AND church_id=v_source;
 UPDATE public.group_members SET is_active=false,profile_id=NULL
 WHERE member_directory_id IN(SELECT id FROM public.member_directory WHERE person_id=p_person_id AND church_id=v_source);
 -- Legacy projection triggers may have created an inactive directory-only row.
 -- Drop only rows created during this transition, then restore original historical fields.
 DELETE FROM public.memberships m WHERE m.person_id=p_person_id
 AND NOT EXISTS(SELECT 1 FROM jsonb_populate_recordset(NULL::public.memberships,v_prior_memberships) old WHERE old.id=m.id);
 UPDATE public.memberships m SET
  status=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN 'ended' ELSE old.status END,
  starts_at=old.starts_at,
  ends_at=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN greatest(old.starts_at,v_now) ELSE old.ends_at END,
  group_id=old.group_id,department_id=old.department_id,role=old.role,
  legacy_member_directory_id=old.legacy_member_directory_id,
  updated_at=CASE WHEN old.church_id=v_source AND (old.ends_at IS NULL OR old.ends_at>v_now) THEN v_now ELSE old.updated_at END
 FROM jsonb_populate_recordset(NULL::public.memberships,v_prior_memberships) old WHERE m.id=old.id;
 UPDATE public.regrouping_plan_assignments a SET ends_week_date=v_week,updated_at=v_now
 FROM public.regrouping_seasons s WHERE s.id=a.season_id AND a.person_id=p_person_id AND s.church_id=v_source
 AND coalesce(a.starts_week_date,s.effective_week_date)<=v_week AND (a.ends_week_date IS NULL OR a.ends_week_date>v_week);
 UPDATE public.people SET church_id=p_destination_church_id,updated_at=v_now WHERE id=p_person_id;
 IF v_profile.id IS NOT NULL THEN
  UPDATE public.profiles SET person_id=p_person_id,church_id=p_destination_church_id,department_id=p_destination_department_id,
   role='member',admin_status=NULL,family_id=NULL,spouse_id=NULL,notes=NULL,children_info=NULL,wedding_anniversary=NULL
  WHERE id=v_profile.id;
 END IF;
 -- A transfer always starts a new period. The general upsert may reuse an old
 -- directory projection when returning to the same church/group, reopening its
 -- ended membership through compatibility triggers and destroying the gap.
 INSERT INTO public.member_directory(
  church_id,department_id,full_name,phone,group_name,role_in_group,
  profile_id,person_id,is_linked,is_active,joined_at,left_at)
 VALUES(p_destination_church_id,p_destination_department_id,
  v_person.display_name,v_person.normalized_phone,v_group_name,'member',
  v_profile.id,p_person_id,v_profile.id IS NOT NULL,true,v_now,NULL)
 RETURNING * INTO v_result;
 INSERT INTO private.person_church_transfer_events(person_id,from_church_id,to_church_id,actor_id,reason)
 VALUES(p_person_id,v_source,p_destination_church_id,auth.uid(),btrim(p_reason));
 RETURN v_result;
END;
$function$;
COMMIT;
