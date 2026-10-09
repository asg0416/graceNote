BEGIN;
DO $patch$
DECLARE definition text;
BEGIN
 SELECT pg_get_functiondef('public.phase2_upsert_person(uuid,uuid,uuid,uuid,text,text)'::regprocedure) INTO definition;
 IF position($fragment$
  -- Account linking authority is distinct from department record editing.
  IF p_profile_id IS NOT NULL
     AND v_profile_person_id IS DISTINCT FROM v_person_id
     AND coalesce(auth.role(),'') <> 'service_role'
     AND NOT coalesce(public.can_manage_department(p_church_id,NULL),false)
     AND NOT (
       auth.uid()=p_profile_id
       AND (v_person_id=p_profile_id OR coalesce(private.can_claim_verified_person(
         v_person_id,p_profile_id,p_display_name,p_phone),false))
     ) THEN
    RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Full church scope or verified self-claim is required for account linking';
  END IF;
$fragment$ IN definition)=0 THEN RAISE EXCEPTION 'Expected person writer anchor missing'; END IF;
 definition:=replace(definition,$fragment$
  -- Account linking authority is distinct from department record editing.
  IF p_profile_id IS NOT NULL
     AND v_profile_person_id IS DISTINCT FROM v_person_id
     AND coalesce(auth.role(),'') <> 'service_role'
     AND NOT coalesce(public.can_manage_department(p_church_id,NULL),false)
     AND NOT (
       auth.uid()=p_profile_id
       AND (v_person_id=p_profile_id OR coalesce(private.can_claim_verified_person(
         v_person_id,p_profile_id,p_display_name,p_phone),false))
     ) THEN
    RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Full church scope or verified self-claim is required for account linking';
  END IF;
$fragment$,$fragment$$fragment$);
 EXECUTE definition;
END $patch$;
COMMIT;
