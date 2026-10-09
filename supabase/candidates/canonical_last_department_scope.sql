-- Department-aware authority cutover for the three final member-directory RPCs.
-- Caller/account-person proof and the existing group-leader fallback remain
-- unchanged.  This candidate does not edit any unchecked writer or helper.
BEGIN;

DO $guard$
BEGIN
  IF to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'can_manage_department(uuid, uuid) must be installed first.';
  END IF;

  IF to_regprocedure('public.move_member_directory_to_group(uuid,uuid,uuid,date)') IS NULL
     OR to_regprocedure('public.set_member_directory_active_status(uuid,boolean)') IS NULL
     OR to_regprocedure('public.link_member_account(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'One or more targeted member-directory RPCs are missing.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.link_member_account(p_member_directory_id uuid, p_profile_id uuid)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE directory public.member_directory; account public.profiles; old_person uuid; target public.people;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 SELECT * INTO account FROM public.profiles WHERE id=p_profile_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account not found.'; END IF;
 SELECT * INTO directory FROM public.member_directory WHERE id=p_member_directory_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Directory not found.'; END IF;
 IF NOT coalesce(public.can_manage_department(directory.church_id,NULL),false) AND NOT coalesce(public.check_is_master(),false) THEN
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
  -- Release only the verified empty placeholder before assigning the same account.
  -- The transaction restores this link if any subsequent write fails.
  UPDATE public.people SET primary_profile_id=NULL
  WHERE id=old_person AND primary_profile_id=account.id;
  UPDATE public.profiles SET person_id=directory.person_id WHERE id=account.id;
  -- Profile sync moves its own detail and identifiers, then links this person's directory rows.
  IF old_person IS NOT NULL THEN DELETE FROM public.people WHERE id=old_person; END IF;
 END IF;
 UPDATE public.member_directory SET profile_id=account.id,is_linked=true WHERE id=directory.id;
 SELECT * INTO directory FROM public.member_directory WHERE id=directory.id;
 RETURN directory;
END;
$function$;

CREATE OR REPLACE FUNCTION public.move_member_directory_to_group(p_member_directory_id uuid, p_source_group_id uuid, p_target_group_id uuid, p_effective_week_date date)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_member public.member_directory%rowtype;
  v_target_group public.groups%rowtype;
begin
  if p_member_directory_id is null then
    raise exception 'member_directory_id is required.';
  end if;

  if p_target_group_id is null then
    raise exception 'target_group_id is required.';
  end if;

  select *
  into v_member
  from public.member_directory
  where id = p_member_directory_id;

  if not found then
    raise exception 'Member directory row % does not exist.', p_member_directory_id;
  end if;

  select *
  into v_target_group
  from public.groups
  where id = p_target_group_id;

  if not found then
    raise exception 'Target group % does not exist.', p_target_group_id;
  end if;

  if v_target_group.church_id <> v_member.church_id
     or v_target_group.department_id <> v_member.department_id then
    raise exception 'Target group belongs to another church or department.';
  end if;

  if not (
    coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(v_member.church_id, v_member.department_id)
  ) then
    raise exception 'not allowed to move member directory group.';
  end if;

  return public.move_member_directory_to_group_unchecked(
    p_member_directory_id,
    p_source_group_id,
    p_target_group_id,
    p_effective_week_date
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.set_member_directory_active_status(p_member_directory_id uuid, p_is_active boolean)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_existing public.member_directory%rowtype;
  v_saved public.member_directory%rowtype;
begin
  if p_member_directory_id is null then
    raise exception 'member_directory_id is required.';
  end if;

  select *
  into v_existing
  from public.member_directory
  where id = p_member_directory_id
  for update;

  if not found then
    raise exception 'Member directory row % does not exist.', p_member_directory_id;
  end if;

  if coalesce(auth.role(), '') <> 'service_role' and not (
    auth.uid() is not null and (
      coalesce(public.check_is_master(), false)
      or coalesce(public.can_manage_department(v_existing.church_id,v_existing.department_id), false)
      or coalesce(public.check_group_leader_permission(v_existing.church_id,v_existing.department_id,v_existing.group_name), false)
    )
  ) then raise exception using errcode='42501',message='Member management permission required.'; end if;

  update public.member_directory
  set
    is_active = coalesce(p_is_active, true),
    left_at = case
      when coalesce(p_is_active, true) then null
      else coalesce(left_at, now())
    end
  where id = p_member_directory_id
  returning * into v_saved;

  return v_saved;
end;
$function$;

COMMIT;
