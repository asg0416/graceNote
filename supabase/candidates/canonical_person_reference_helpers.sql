BEGIN;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.member_directory d WHERE NOT EXISTS(SELECT 1 FROM public.memberships m WHERE m.person_id=d.person_id AND m.legacy_member_directory_id=d.id)) THEN
  RAISE EXCEPTION 'A directory has no canonical membership; reconcile before retiring reference branches'; END IF;
END $$;
CREATE OR REPLACE FUNCTION private.person_has_direct_reference(p_person_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
SELECT p_person_id IS NOT NULL AND (
  EXISTS (
    SELECT 1 FROM public.profiles account
    WHERE account.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.memberships membership
    WHERE membership.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.prayer_entries prayer
    WHERE prayer.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.attendance attendance
    WHERE attendance.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.attendance_roster_snapshot_members snapshot_member
    WHERE snapshot_member.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.attendance_roster_snapshot_events snapshot_event
    WHERE snapshot_event.person_id = p_person_id
       OR snapshot_event."before" ->> 'person_id' = p_person_id::text
       OR snapshot_event."after" ->> 'person_id' = p_person_id::text
  )
  OR EXISTS (
    SELECT 1 FROM public.regrouping_plan_assignments assignment
    WHERE assignment.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.regrouping_plan_groups plan_group
    WHERE plan_group.leader_person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.person_department_lifecycle_events lifecycle
    WHERE lifecycle.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM private.person_church_transfer_events transfer_event
    WHERE transfer_event.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.department_transfer_members transfer_member
    WHERE transfer_member.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM public.personal_devotions devotion
    WHERE devotion.person_id = p_person_id
  )
  OR EXISTS (
    SELECT 1 FROM private.account_erasure_jobs erasure_job
    WHERE erasure_job.person_id = p_person_id
  )
);
$function$;

CREATE OR REPLACE FUNCTION private.profile_person_has_history(p_person_id uuid, p_profile_id uuid, p_church_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT p_person_id IS NOT NULL AND (

    EXISTS(SELECT 1 FROM public.memberships WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.personal_devotions WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.department_transfer_members WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.prayer_entries WHERE person_id=p_person_id OR member_id=p_profile_id)
    OR EXISTS(SELECT 1 FROM public.attendance WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.attendance_roster_snapshot_members WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.attendance_roster_snapshot_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.regrouping_plan_assignments WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.regrouping_plan_groups WHERE leader_person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.person_department_lifecycle_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM private.person_church_transfer_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.profiles WHERE person_id=p_person_id AND id<>p_profile_id)
 );
$function$;

CREATE OR REPLACE FUNCTION private.resolve_person_write_church(p_person_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_churches uuid[]; v_cache uuid;
BEGIN
 SELECT church_id INTO v_cache FROM public.people WHERE id=p_person_id FOR UPDATE;
 SELECT array_agg(DISTINCT source.church_id) INTO v_churches FROM (
  SELECT m.church_id FROM public.memberships m WHERE m.person_id=p_person_id
   AND m.starts_at<=now() AND (m.ends_at IS NULL OR m.ends_at>now())
   AND m.status IN ('active','inactive')

  UNION
  SELECT p.church_id FROM public.profiles p WHERE p.person_id=p_person_id
   OR p.id=(SELECT primary_profile_id FROM public.people WHERE id=p_person_id)
 ) source WHERE source.church_id IS NOT NULL;
 IF coalesce(cardinality(v_churches),0)>1 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Resolve conflicting current church affiliations before writing a person';
 END IF;
 RETURN coalesce(v_churches[1],v_cache);
END;
$function$;


COMMIT;
