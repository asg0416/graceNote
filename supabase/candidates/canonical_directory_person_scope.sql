BEGIN;
CREATE OR REPLACE FUNCTION public.guard_directory_person_boundary()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_person public.people%rowtype;
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.person_id IS NOT NULL AND NEW.person_id IS DISTINCT FROM OLD.person_id THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Existing directory identity cannot be replaced by an update.';
  END IF;
  IF NEW.department_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.departments d WHERE d.id = NEW.department_id AND d.church_id = NEW.church_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Department belongs to another church.';
  END IF;
  IF NEW.profile_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.id = NEW.profile_id AND p.church_id = NEW.church_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Profile belongs to another church.';
  END IF;
  SELECT * INTO v_person FROM public.people WHERE id = NEW.person_id FOR UPDATE;
  IF FOUND THEN
    IF private.resolve_person_write_church(NEW.person_id) IS DISTINCT FROM NEW.church_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Church transfer requires a dedicated workflow.';
    END IF;
    IF coalesce(auth.role(), '') = 'authenticated'
       AND NOT coalesce(public.can_manage_department(NEW.church_id, NEW.department_id), false)
       AND v_person.primary_profile_id IS DISTINCT FROM auth.uid()
       AND NOT coalesce(private.can_claim_verified_person(NEW.person_id, NEW.profile_id, NEW.full_name, NEW.phone), false)
       AND NOT EXISTS (
         SELECT 1 FROM public.memberships m
         LEFT JOIN public.groups g ON g.id=m.group_id AND g.church_id=m.church_id
         WHERE m.person_id = NEW.person_id AND m.church_id = NEW.church_id
           AND public.check_group_leader_permission(m.church_id, m.department_id, g.name)
       )
       AND NOT EXISTS (
         -- Only a server-created affiliation for this exact pending directory.
         -- Authenticated clients have no membership write policy.
         SELECT 1 FROM public.memberships m
         WHERE TG_OP='INSERT' AND m.legacy_member_directory_id=NEW.id
           AND m.person_id=NEW.person_id AND m.church_id=NEW.church_id
           AND m.department_id IS NOT DISTINCT FROM NEW.department_id
           AND public.check_group_leader_permission(NEW.church_id,NEW.department_id,NEW.group_name)
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Person is outside your management scope.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

COMMIT;
