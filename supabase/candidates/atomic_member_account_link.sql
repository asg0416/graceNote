-- Apply after backfill_explicit_profile_person_links.sql.
BEGIN;
CREATE OR REPLACE FUNCTION public.handle_profile_upsert_assign_person_id()
RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $function$
BEGIN
 IF NEW.person_id IS NOT NULL THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.person_id IS NOT NULL THEN NEW.person_id:=OLD.person_id; RETURN NEW; END IF;
 IF NEW.church_id IS NOT NULL THEN NEW.person_id:=gen_random_uuid(); END IF;
 RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS on_profile_upsert_assign_person_id ON public.profiles;
CREATE TRIGGER on_profile_upsert_assign_person_id BEFORE INSERT OR UPDATE OF church_id,phone,full_name,person_id
 ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.handle_profile_upsert_assign_person_id();

CREATE OR REPLACE FUNCTION private.profile_person_has_history(p_person_id uuid,p_profile_id uuid,p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $function$
 SELECT p_person_id IS NOT NULL AND (

    EXISTS(SELECT 1 FROM public.member_directory WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.memberships WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.prayer_entries WHERE person_id=p_person_id OR member_id=p_profile_id)
    OR EXISTS(SELECT 1 FROM public.attendance WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.attendance_roster_snapshot_members WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.attendance_roster_snapshot_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.regrouping_plan_assignments WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.regrouping_plan_groups WHERE leader_person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.person_department_lifecycle_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM private.person_church_transfer_events WHERE person_id=p_person_id)
    OR EXISTS(SELECT 1 FROM public.profiles WHERE person_id=p_person_id AND id<>p_profile_id)
    OR EXISTS(SELECT 1 FROM public.member_profiles WHERE person_id=p_person_id AND (profile_id IS DISTINCT FROM p_profile_id OR member_directory_id IS NOT NULL OR church_id IS DISTINCT FROM p_church_id))
    OR EXISTS(SELECT 1 FROM public.person_identifiers WHERE person_id=p_person_id AND (source_table IS DISTINCT FROM 'profiles' OR source_id IS DISTINCT FROM p_profile_id OR church_id IS DISTINCT FROM p_church_id))
 );
$function$;
REVOKE ALL ON FUNCTION private.profile_person_has_history(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.link_member_account(p_member_directory_id uuid,p_profile_id uuid)
RETURNS public.member_directory LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE directory public.member_directory; account public.profiles; old_person uuid; target public.people;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 SELECT * INTO account FROM public.profiles WHERE id=p_profile_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account not found.'; END IF;
 SELECT * INTO directory FROM public.member_directory WHERE id=p_member_directory_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Directory not found.'; END IF;
 IF NOT coalesce(public.is_admin_approved(directory.church_id),false) AND NOT coalesce(public.check_is_master(),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Approved church administrator required.';
 END IF;
 IF account.church_id IS DISTINCT FROM directory.church_id OR directory.person_id IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account and directory church must match.';
 END IF;
 IF directory.profile_id IS NOT NULL AND directory.profile_id<>account.id THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Directory already belongs to another account.';
 END IF;
 SELECT * INTO target FROM public.people WHERE id=directory.person_id FOR UPDATE;
 IF NOT FOUND OR (target.primary_profile_id IS NOT NULL AND target.primary_profile_id<>account.id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person already belongs to another account or is missing.';
 END IF;
 IF account.person_id IS DISTINCT FROM directory.person_id THEN
  IF public.phase2_normalize_phone(account.phone) IS NULL
    OR public.phase2_normalize_phone(account.phone) IS DISTINCT FROM public.phase2_normalize_phone(directory.phone)
    OR btrim(account.full_name) IS DISTINCT FROM btrim(directory.full_name) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Confirm the same name and verified account phone before linking.';
  END IF;
  IF EXISTS(SELECT 1 FROM public.memberships WHERE person_id=directory.person_id AND church_id<>directory.church_id)
    AND NOT coalesce(private.can_claim_verified_person(directory.person_id,account.id,account.full_name,account.phone),false) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Verified ownership required for cross-church history.';
  END IF;
  old_person:=account.person_id;
  PERFORM 1 FROM public.people WHERE id=old_person FOR UPDATE;
  IF private.profile_person_has_history(old_person,account.id,account.church_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account already has person history; an explicit reviewed merge is required.';
  END IF;
  UPDATE public.profiles SET person_id=directory.person_id WHERE id=account.id;
  -- Profile sync moves its own detail and identifiers, then links this person's directory rows.
  IF old_person IS NOT NULL THEN DELETE FROM public.people WHERE id=old_person; END IF;
 END IF;
 UPDATE public.member_directory SET profile_id=account.id,is_linked=true WHERE id=directory.id;
 SELECT * INTO directory FROM public.member_directory WHERE id=directory.id;
 RETURN directory;
END;
$function$;
REVOKE ALL ON FUNCTION public.link_member_account(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.link_member_account(uuid,uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.check_account_directory_person_consistency()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
BEGIN
 IF TG_TABLE_NAME='profiles' THEN
  IF EXISTS(SELECT 1 FROM public.member_directory md JOIN public.profiles p ON p.id=md.profile_id
    WHERE p.id=NEW.id AND md.person_id IS DISTINCT FROM p.person_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account and directory person links must match.';
  END IF;
 ELSE
  IF EXISTS(SELECT 1 FROM public.member_directory md JOIN public.profiles p ON p.id=md.profile_id
    WHERE md.id=NEW.id AND md.person_id IS DISTINCT FROM p.person_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Use the explicit account linking workflow.';
  END IF;
 END IF;
 RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION public.check_account_directory_person_consistency() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS account_directory_person_consistency ON public.profiles;
CREATE CONSTRAINT TRIGGER account_directory_person_consistency AFTER INSERT OR UPDATE ON public.profiles
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_account_directory_person_consistency();
DROP TRIGGER IF EXISTS account_directory_person_consistency ON public.member_directory;
CREATE CONSTRAINT TRIGGER account_directory_person_consistency AFTER INSERT OR UPDATE ON public.member_directory
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_account_directory_person_consistency();
CREATE OR REPLACE FUNCTION public.guard_directory_account_person_link()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
BEGIN
 IF NEW.profile_id IS NOT NULL AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=NEW.profile_id AND p.person_id IS DISTINCT FROM NEW.person_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Use the explicit account linking workflow.';
 END IF;
 RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.guard_directory_account_person_link() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS zzzzz_guard_directory_account_person ON public.member_directory;
CREATE TRIGGER zzzzz_guard_directory_account_person BEFORE INSERT OR UPDATE OF person_id,profile_id
 ON public.member_directory FOR EACH ROW EXECUTE FUNCTION public.guard_directory_account_person_link();
CREATE OR REPLACE FUNCTION public.guard_profile_person_identity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_person public.people%rowtype;
BEGIN
 IF TG_OP='UPDATE' AND coalesce(auth.role(),'')='authenticated'
   AND OLD.person_id IS NOT NULL AND NEW.person_id IS DISTINCT FROM OLD.person_id
   AND private.profile_person_has_history(OLD.person_id,OLD.id,OLD.church_id) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Existing person history cannot be detached through a profile edit.';
 END IF;
 IF coalesce(auth.role(),'')<>'authenticated' OR public.check_is_master()
    OR public.is_admin_approved(NEW.church_id) THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND NEW.person_id IS NOT DISTINCT FROM OLD.person_id THEN RETURN NEW; END IF;
 IF NEW.person_id IS NULL THEN
  IF TG_OP='UPDATE' AND OLD.person_id IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Person identity cannot be removed through a profile edit';
  END IF;
  RETURN NEW;
 END IF;
 SELECT * INTO v_person FROM public.people WHERE id=NEW.person_id;
 IF FOUND THEN
  IF v_person.primary_profile_id=NEW.id
    OR private.can_claim_verified_person(NEW.person_id,NEW.id,NEW.full_name,NEW.phone) THEN RETURN NEW; END IF;
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Verify ownership before linking an existing person';
 END IF;
 IF TG_OP='UPDATE' AND OLD.person_id IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Existing person identity cannot be replaced';
 END IF;
 RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.cleanup_empty_profile_person()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
BEGIN
 IF OLD.person_id IS NOT NULL AND NEW.person_id IS DISTINCT FROM OLD.person_id
   AND NOT private.profile_person_has_history(OLD.person_id,OLD.id,OLD.church_id) THEN
  DELETE FROM public.people WHERE id=OLD.person_id AND primary_profile_id=OLD.id;
 END IF;
 RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.cleanup_empty_profile_person() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS zzzzzz_cleanup_empty_profile_person ON public.profiles;
CREATE TRIGGER zzzzzz_cleanup_empty_profile_person AFTER UPDATE OF person_id ON public.profiles
 FOR EACH ROW EXECUTE FUNCTION public.cleanup_empty_profile_person();
COMMIT;
