-- Canonical account-erasure reads without member_directory ownership lookup.
--
-- This bounded candidate replaces only the two account-erasure worker
-- definitions.  It keeps the member_directory DELETE write, all storage and
-- record cleanup guards, graduation-transfer cleanup, and service-role-only
-- execution unchanged.  person ownership comes from profiles/people;
-- directory_ids come from distinct memberships.legacy_member_directory_id;
-- family existence is checked through person_department_details joined to the
-- owning departments.  No DEV or remote database is accessed by this file.
--
-- Apply only on the isolated local clone after the canonical graduation
-- account-erasure definition is present.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE
  v_name text;
  v_definition text;
  v_kind "char";
  v_volatility "char";
  v_security boolean;
  v_erase_without_delete text;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.profiles') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.person_department_details') IS NULL
     OR to_regclass('public.departments') IS NULL
     OR to_regclass('public.member_directory') IS NULL
     OR to_regclass('private.account_erasure_jobs') IS NULL
     OR to_regprocedure('public.prepare_account_erasure(uuid,uuid,uuid)') IS NULL
     OR to_regprocedure('public.erase_account_database(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'canonical account-erasure source, job type, legacy table, or worker is missing';
  END IF;

  FOREACH v_name IN ARRAY ARRAY[
    'public.prepare_account_erasure(uuid,uuid,uuid)',
    'public.erase_account_database(uuid)'
  ] LOOP
    SELECT p.prokind, p.provolatile, p.prosecdef, pg_get_functiondef(p.oid)
      INTO v_kind, v_volatility, v_security, v_definition
    FROM pg_proc p
    WHERE p.oid = v_name::regprocedure;
    IF v_kind <> 'f' OR v_volatility <> 'v' OR NOT v_security THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('erasure worker lost its SECURITY DEFINER contract: %s', v_name);
    END IF;
    IF coalesce(v_definition, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('erasure worker has a retired group/profile dependency: %s', v_name);
    END IF;
  END LOOP;

  SELECT pg_get_functiondef('public.prepare_account_erasure(uuid,uuid,uuid)'::regprocedure)
    INTO v_definition;
  IF position('public.member_directory' IN lower(coalesce(v_definition, ''))) = 0
     OR position('profile_id=p_user_id' IN lower(coalesce(v_definition, ''))) = 0
     OR position('array_agg(id)' IN lower(coalesce(v_definition, ''))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'prepare worker legacy ownership/directory source is not recognizable';
  END IF;
  SELECT pg_get_functiondef('public.erase_account_database(uuid)'::regprocedure)
    INTO v_definition;
  IF position('DELETE FROM public.member_directory WHERE id=ANY(job.directory_ids);' IN v_definition) = 0
     OR position('public.member_directory' IN lower(coalesce(v_definition, ''))) = 0
     OR position('md.family_name=f.name' IN lower(coalesce(v_definition, ''))) = 0
     OR position('v_transfer_id' IN coalesce(v_definition, '')) = 0
     OR position('department_transfer_members' IN lower(coalesce(v_definition, ''))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'erase worker legacy cleanup, family, or graduation guard is not recognizable';
  END IF;
END
$guard$;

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
 ) ids;
 IF coalesce(cardinality(person_ids),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting person links require review before erasure.';
 END IF;
 job.person_id:=person_ids[1];
 IF job.person_id IS NOT NULL AND (
  EXISTS(SELECT 1 FROM public.profiles WHERE person_id=job.person_id AND id<>p_user_id)
  OR EXISTS(SELECT 1 FROM public.people WHERE id=job.person_id AND primary_profile_id IS NOT NULL AND primary_profile_id<>p_user_id)
 ) THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Another account is linked to this person; review required.'; END IF;
 SELECT coalesce(array_agg(DISTINCT m.legacy_member_directory_id) FILTER (WHERE m.legacy_member_directory_id IS NOT NULL), '{}'::uuid[]) INTO job.directory_ids FROM public.memberships m WHERE m.person_id=job.person_id;
 -- Refuse contradictory legacy snapshots instead of guessing ownership.
 IF EXISTS(SELECT 1 FROM public.prayer_entries WHERE (member_id=p_user_id OR directory_member_id=ANY(job.directory_ids)) AND person_id IS NOT NULL AND person_id IS DISTINCT FROM job.person_id)
 OR EXISTS(SELECT 1 FROM public.attendance WHERE directory_member_id=ANY(job.directory_ids) AND person_id IS NOT NULL AND person_id IS DISTINCT FROM job.person_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting record ownership requires review.';
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('bucket_id',bucket_id,'name',name)),'[]') INTO job.storage_objects
 FROM storage.objects WHERE owner_id=p_user_id::text OR owner=p_user_id
   OR (bucket_id='avatars' AND starts_with(name,p_user_id::text||'_'));
 INSERT INTO private.account_erasure_jobs(request_id,user_id,person_id,directory_ids,storage_objects)
 VALUES(p_request_id,p_user_id,job.person_id,job.directory_ids,job.storage_objects) RETURNING * INTO job;
 UPDATE public.account_deletion_requests SET status='processing',updated_at=clock_timestamp() WHERE id=p_request_id;
 RETURN to_jsonb(job);
END;
$function$;

CREATE OR REPLACE FUNCTION public.erase_account_database(p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE job private.account_erasure_jobs; family uuid; v_transfer_id uuid;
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
 OR EXISTS(SELECT 1 FROM public.people WHERE id=job.person_id AND primary_profile_id IS NOT NULL AND primary_profile_id<>job.user_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person ownership changed; review required.';
 END IF;
 SELECT family_id INTO family FROM public.profiles WHERE id=job.user_id;
 -- Delete the subject's records; prayers authored for other people stay intact.
 DELETE FROM public.prayer_entries WHERE person_id=job.person_id
   OR (person_id IS NULL AND (member_id=job.user_id OR directory_member_id=ANY(job.directory_ids)));
 DELETE FROM public.attendance WHERE person_id=job.person_id
   OR (person_id IS NULL AND directory_member_id=ANY(job.directory_ids));
 DELETE FROM public.attendance_roster_snapshot_events WHERE person_id=job.person_id
   OR "before"->>'person_id'=job.person_id::text OR "after"->>'person_id'=job.person_id::text;
 DELETE FROM public.attendance_roster_snapshot_members WHERE person_id=job.person_id;
 UPDATE public.attendance_roster_snapshot_events SET created_by=NULL WHERE created_by=job.user_id;

 -- Remove the withdrawing person's graduation links explicitly. The person FK
 -- remains RESTRICT so ordinary person deletion cannot silently erase handoffs.
 FOR v_transfer_id IN
  DELETE FROM public.department_transfer_members WHERE person_id=job.person_id
  RETURNING transfer_id
 LOOP
  DELETE FROM public.department_transfers b WHERE b.id=v_transfer_id
   AND NOT EXISTS(SELECT 1 FROM public.department_transfer_members t WHERE t.transfer_id=b.id);
  UPDATE public.department_transfers b SET
   status=CASE
    WHEN NOT EXISTS(SELECT 1 FROM public.department_transfer_members t WHERE t.transfer_id=b.id AND t.status='pending') THEN 'completed'
    WHEN EXISTS(SELECT 1 FROM public.department_transfer_members t WHERE t.transfer_id=b.id AND t.status='accepted') THEN 'partial'
    ELSE 'pending' END,
   completed_at=CASE
    WHEN NOT EXISTS(SELECT 1 FROM public.department_transfer_members t WHERE t.transfer_id=b.id AND t.status='pending') THEN coalesce(b.completed_at,clock_timestamp())
    ELSE NULL END,
   updated_at=clock_timestamp()
  WHERE b.id=v_transfer_id;
 END LOOP;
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
  DELETE FROM public.families f WHERE f.id=family AND NOT EXISTS(SELECT 1
    FROM public.person_department_details pdd
    JOIN public.departments d ON d.id=pdd.department_id
    WHERE pdd.family_name=f.name AND d.church_id=f.church_id);
 END IF;
 DELETE FROM public.phone_verifications WHERE user_id=job.user_id;
 DELETE FROM private.verified_phone_claims WHERE user_id=job.user_id;
 DELETE FROM public.user_policy_consents WHERE user_id=job.user_id;
 UPDATE private.account_erasure_jobs SET phase='database_erased',updated_at=clock_timestamp() WHERE request_id=job.request_id RETURNING * INTO job;
 RETURN to_jsonb(job);
END;
$function$;

DO $verify$
DECLARE
  v_prepare text;
  v_erase text;
  v_erase_without_delete text;
BEGIN
  SELECT pg_get_functiondef('public.prepare_account_erasure(uuid,uuid,uuid)'::regprocedure)
    INTO v_prepare;
  SELECT pg_get_functiondef('public.erase_account_database(uuid)'::regprocedure)
    INTO v_erase;
  IF position('public.member_directory' IN lower(coalesce(v_prepare, ''))) > 0
     OR coalesce(v_prepare, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'prepare worker still directly reads a retired directory/profile source';
  END IF;
  v_erase_without_delete := replace(
    lower(coalesce(v_erase, '')),
    lower('DELETE FROM public.member_directory WHERE id=ANY(job.directory_ids);'),
    ''
  );
  IF position('public.member_directory' IN v_erase_without_delete) > 0
     OR coalesce(v_erase, '') ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'erase worker still directly reads a retired directory/profile source';
  END IF;
  IF position('DELETE FROM public.member_directory WHERE id=ANY(job.directory_ids);' IN v_erase) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'erase worker member_directory deletion write was removed';
  END IF;
  IF position('array_agg(DISTINCT m.legacy_member_directory_id)' IN coalesce(v_prepare, '')) = 0
     OR position('FILTER (WHERE m.legacy_member_directory_id IS NOT NULL)' IN coalesce(v_prepare, '')) = 0
     OR position('public.memberships m' IN lower(coalesce(v_prepare, ''))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'prepare worker is not using distinct canonical membership pointers';
  END IF;
  IF position('primary_profile_id' IN lower(coalesce(v_erase, ''))) = 0
     OR position('public.person_department_details' IN lower(coalesce(v_erase, ''))) = 0
     OR position('public.departments' IN lower(coalesce(v_erase, ''))) = 0
     OR position('department_transfer_members' IN lower(coalesce(v_erase, ''))) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'erase worker canonical ownership/family/graduation guards changed';
  END IF;
  RAISE NOTICE 'PASS: account-erasure reads use canonical profiles/people/memberships and pdd/departments; member_directory delete and graduation safeguards remain.';
END
$verify$;

COMMIT;
