-- Master-only, explicit church transfer. Keep person identity and historical records.
BEGIN;
CREATE TABLE IF NOT EXISTS private.person_church_transfer_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 person_id uuid NOT NULL REFERENCES public.people(id),
 from_church_id uuid,
 to_church_id uuid NOT NULL,
 actor_id uuid,
 reason text NOT NULL,
 occurred_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.person_church_transfer_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.person_church_transfer_events FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.transfer_person_to_church(
 p_person_id uuid, p_destination_church_id uuid, p_destination_department_id uuid,
 p_destination_group_id uuid DEFAULT NULL, p_reason text DEFAULT NULL
) RETURNS public.member_directory
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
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
$$;
REVOKE ALL ON FUNCTION public.transfer_person_to_church(uuid,uuid,uuid,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.transfer_person_to_church(uuid,uuid,uuid,uuid,text) TO authenticated,service_role;
COMMIT;
