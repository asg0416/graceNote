-- Canonical account projection for current church directory rows.
--
-- Keep account/person validation in the existing linking guards and RPCs. These
-- triggers only project an already verified profile link to active directory
-- rows in that profile's church. group_members is outside this account
-- projection and is intentionally not written here.
BEGIN;

CREATE OR REPLACE FUNCTION public.sync_profile_to_all_memberships()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if pg_trigger_depth() > 1 then
    return new;
  end if;

  if new.person_id is not null then
    update public.member_directory
    set profile_id = new.id,
        is_linked = true
    where person_id = new.person_id
      and church_id = new.church_id
      and is_active IS NOT FALSE
      and (profile_id is null or profile_id <> new.id);
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_member_linkage_to_others()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
    IF pg_trigger_depth() > 1 THEN
        RETURN NEW;
    END IF;

    IF NEW.profile_id IS NOT NULL AND NEW.person_id IS NOT NULL THEN
        UPDATE public.member_directory
        SET profile_id = NEW.profile_id,
            is_linked = true
        WHERE person_id = NEW.person_id
          AND church_id = NEW.church_id
          AND is_active IS NOT FALSE
          AND (profile_id IS NULL OR profile_id != NEW.profile_id);
    END IF;

    RETURN NEW;
END;
$function$;

COMMIT;
