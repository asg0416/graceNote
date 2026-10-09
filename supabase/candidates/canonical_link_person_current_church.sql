-- Manual account linking uses the person identity directly, including people
-- without a legacy directory projection. History merging remains forbidden.
BEGIN;
CREATE OR REPLACE FUNCTION public.link_person_account(p_person_id uuid,p_profile_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE account public.profiles; target public.people; old_person uuid; v_church_id uuid;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 SELECT * INTO account FROM public.profiles WHERE id=p_profile_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account not found.'; END IF;
 SELECT * INTO target FROM public.people WHERE id=p_person_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person not found.'; END IF;
 v_church_id := private.canonical_current_person_church(target.id);
 IF NOT coalesce(public.can_manage_department(v_church_id,NULL),false) AND NOT coalesce(public.check_is_master(),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Approved church administrator required.';
 END IF;
 IF account.church_id IS DISTINCT FROM v_church_id THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account and person church must match.';
 END IF;
 IF target.primary_profile_id IS NOT NULL AND target.primary_profile_id<>account.id THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person already belongs to another account.';
 END IF;
 IF account.person_id IS DISTINCT FROM target.id THEN
  IF public.phase2_normalize_phone(account.phone) IS NULL
    OR public.phase2_normalize_phone(account.phone) IS DISTINCT FROM target.normalized_phone
    OR btrim(account.full_name) IS DISTINCT FROM btrim(target.display_name) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Confirm the same name and verified account phone before linking.';
  END IF;
  IF EXISTS(SELECT 1 FROM public.memberships WHERE person_id=target.id AND church_id<>v_church_id)
    AND NOT coalesce(private.can_claim_verified_person(target.id,account.id,account.full_name,account.phone),false) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Verified ownership required for cross-church history.';
  END IF;
  old_person:=account.person_id;
  PERFORM 1 FROM public.people WHERE id=old_person FOR UPDATE;
  IF private.profile_person_has_history(old_person,account.id,account.church_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account already has person history; an explicit reviewed merge is required.';
  END IF;
  UPDATE public.people SET primary_profile_id=NULL WHERE id=old_person AND primary_profile_id=account.id;
  UPDATE public.profiles SET person_id=target.id WHERE id=account.id;
  IF old_person IS NOT NULL THEN DELETE FROM public.people WHERE id=old_person; END IF;
 END IF;
 UPDATE public.people SET primary_profile_id=account.id WHERE id=target.id;
 RETURN target.id;
END;
$function$;
ALTER FUNCTION public.link_person_account(uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.link_person_account(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.link_person_account(uuid,uuid) TO authenticated,service_role;
COMMIT;
