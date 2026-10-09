-- DEV-only tested cutover. Requires canonical season and church-transfer clients.

BEGIN;

SET LOCAL check_function_bodies = off;

DO $$ BEGIN
 IF to_regclass('private.retired_member_directory_20260909') IS NOT NULL THEN RAISE EXCEPTION 'Retirement backup exists; inspect before retry'; END IF;
 IF to_regprocedure('public.upsert_canonical_person_membership(uuid,uuid,uuid,uuid,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean,timestamptz,timestamptz,boolean,boolean,boolean)') IS NULL
 OR to_regprocedure('public.move_person_membership_to_group(uuid,uuid,date,uuid)') IS NULL
 OR to_regprocedure('public.save_regrouping_memberships_canonical(uuid,uuid,jsonb,jsonb,date)') IS NULL
 OR to_regprocedure('public.link_person_account(uuid,uuid)') IS NULL
 OR to_regprocedure('public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text)') IS NULL THEN
 RAISE EXCEPTION 'Canonical runtime replacements are missing'; END IF;
 IF EXISTS (SELECT 1 FROM public.member_directory d WHERE d.person_id IS NULL
 OR NOT EXISTS(SELECT 1 FROM public.memberships m WHERE m.person_id=d.person_id AND m.church_id=d.church_id AND m.department_id=d.department_id)
 OR NOT EXISTS(SELECT 1 FROM public.person_department_details p WHERE p.person_id=d.person_id AND p.department_id=d.department_id)) THEN
 RAISE EXCEPTION 'Legacy directory contains an unmigrated person or department'; END IF;
END $$;

CREATE TABLE private.retired_member_directory_20260909 (LIKE public.member_directory INCLUDING DEFAULTS);

INSERT INTO private.retired_member_directory_20260909 SELECT * FROM public.member_directory;

ALTER TABLE private.retired_member_directory_20260909 ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.retired_member_directory_20260909 FROM PUBLIC, anon, authenticated, service_role;

DO $$ BEGIN
 IF EXISTS ((SELECT * FROM public.member_directory EXCEPT SELECT * FROM private.retired_member_directory_20260909) UNION ALL (SELECT * FROM private.retired_member_directory_20260909 EXCEPT SELECT * FROM public.member_directory)) THEN
 RAISE EXCEPTION 'Retirement backup mismatch'; END IF;
END $$;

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



DROP TRIGGER account_directory_person_consistency ON public.member_directory;

DROP TRIGGER zzzzz_guard_directory_account_person ON public.member_directory;

DROP TRIGGER zzzz_guard_directory_person ON public.member_directory;

DROP TRIGGER on_member_insert_assign_person_id ON public.member_directory;

DROP TRIGGER account_erasure_write_guard ON public.member_directory;

DROP TRIGGER before_member_directory_inactive_assignment_release ON public.member_directory;

DROP TRIGGER before_member_directory_profile_same_church ON public.member_directory;

DROP TRIGGER on_directory_account_by_person ON public.member_directory;

DROP TRIGGER on_member_data_update ON public.member_directory;

DROP TRIGGER on_member_profile_linked ON public.member_directory;

DROP TRIGGER on_member_profile_unlinked ON public.member_directory;

DROP TRIGGER on_member_update_assign_person_id ON public.member_directory;

DROP TRIGGER phase2_member_directory_delete_sync ON public.member_directory;

DROP TRIGGER phase2_member_directory_sync ON public.member_directory;

DROP TRIGGER zz_member_directory_insert_current_season_assignment_sync ON public.member_directory;

DROP FUNCTION public.ensure_member_directory_profile_same_church();

DROP FUNCTION public.guard_directory_account_person_link();

DROP FUNCTION public.guard_directory_person_boundary();

DROP FUNCTION public.handle_member_directory_unlinking();

DROP FUNCTION public.handle_member_person_id_assignment();

DROP FUNCTION public.link_member_account(uuid,uuid);

DROP FUNCTION public.move_member_directory_to_group_unchecked(uuid,uuid,uuid,date);

DROP FUNCTION public.move_member_directory_to_group(uuid,uuid,uuid,date);

DROP FUNCTION public.phase2_end_memberships_on_member_directory_delete();

DROP FUNCTION public.phase2_sync_member_directory();

DROP FUNCTION public.release_inactive_member_directory_assignment();

DROP FUNCTION public.rename_member_directory_group_assignments(uuid,uuid,text,text);

DROP FUNCTION public.set_member_directory_active_status(uuid,boolean);

DROP FUNCTION public.sync_active_member_directory_to_current_season_assignment();

DROP FUNCTION public.sync_directory_account_by_person();

DROP FUNCTION public.sync_member_linkage_to_others();

DROP FUNCTION public.sync_person_data();

DROP FUNCTION public.transfer_person_to_church(uuid,uuid,uuid,uuid,text);

DROP FUNCTION public.upsert_member_person_membership(uuid,uuid,uuid,text,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean);

ALTER TABLE public."department_transfer_members" DROP CONSTRAINT "department_transfer_members_destination_member_directory_i_fkey";

ALTER TABLE public."memberships" DROP CONSTRAINT "memberships_legacy_member_directory_id_fkey";

ALTER TABLE public."attendance" DROP CONSTRAINT "attendance_directory_member_id_fkey";

ALTER TABLE public."attendance_roster_snapshot_members" DROP CONSTRAINT "attendance_roster_snapshot_memb_legacy_member_directory_id_fkey";

ALTER TABLE public."prayer_entries" DROP CONSTRAINT "prayer_entries_directory_member_id_fkey";

ALTER TABLE public."regrouping_plan_assignments" DROP CONSTRAINT "regrouping_plan_assignments_source_member_directory_id_fkey";

DROP TABLE public.member_directory;

DO $$ DECLARE remaining text; BEGIN
 SELECT string_agg(p.oid::regprocedure::text, ', ') INTO remaining
 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname IN ('public','private') AND p.prokind='f'
 AND p.prosrc ~* '(from|join|update|into)\s+public\.member_directory\M';
 IF remaining IS NOT NULL THEN RAISE EXCEPTION 'Active legacy directory dependencies: %',remaining; END IF;
END $$;

NOTIFY pgrst, 'reload schema';

COMMIT;
