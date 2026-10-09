BEGIN;
CREATE OR REPLACE FUNCTION public.sync_profile_to_member()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
    if pg_trigger_depth() > 1 then
        return NEW;
    end if;

    -- A church transfer clears legacy profile fields; it is not an edit to
    -- the person's church-independent anniversary or avatar.
    if NEW.person_id is not null
       and NEW.person_id is not distinct from OLD.person_id
       and NEW.church_id is not distinct from OLD.church_id then
      update public.people
      set avatar_url = NEW.avatar_url,
          wedding_anniversary = NEW.wedding_anniversary,
          updated_at = clock_timestamp()
      where id = NEW.person_id;
    end if;

    update public.member_directory
    set
        full_name = NEW.full_name,
        phone = NEW.phone,
        avatar_url = NEW.avatar_url,
        wedding_anniversary = NEW.wedding_anniversary
    where person_id = NEW.person_id
      and church_id = NEW.church_id
      and is_active IS NOT FALSE;

    return NEW;
end;
$function$;
COMMIT;
