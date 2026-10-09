BEGIN;
CREATE OR REPLACE FUNCTION public.sync_person_data()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if pg_trigger_depth() > 1 then
    return new;
  end if;

  update public.member_directory
  set
    full_name = new.full_name,
    phone = new.phone,
    spouse_name = new.spouse_name,
    children_info = new.children_info,
    birth_date = new.birth_date,
    wedding_anniversary = new.wedding_anniversary,
    notes = new.notes,
    avatar_url = new.avatar_url,
    profile_id = new.profile_id,
    is_linked = new.is_linked
  where person_id = new.person_id
    and church_id = new.church_id
    and id <> new.id;

  if new.profile_id is not null then
    update public.profiles p
    set
      full_name = new.full_name,
      avatar_url = new.avatar_url,
      wedding_anniversary = new.wedding_anniversary,
      children_info = new.children_info,
      notes = new.notes,
      department_id = new.department_id
    where p.id = new.profile_id;
  end if;

  return new;
end;
$function$;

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

    update public.member_directory
    set
        full_name = NEW.full_name,
        phone = NEW.phone,
        avatar_url = NEW.avatar_url,
        wedding_anniversary = NEW.wedding_anniversary,
        children_info = NEW.children_info,
        notes = NEW.notes
    where person_id = NEW.person_id
      and church_id = NEW.church_id
      and is_active IS NOT FALSE;

    return NEW;
end;
$function$;


COMMIT;
