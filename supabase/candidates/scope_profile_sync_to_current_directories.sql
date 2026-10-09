-- DEV/local: account edits must not relink or rewrite ended church directory projections.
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

    update public.group_members
    set profile_id = new.id
    where member_directory_id in (
        select id
        from public.member_directory
        where person_id = new.person_id
          and church_id = new.church_id
      and is_active IS NOT FALSE
      )
      and (profile_id is null or profile_id <> new.id);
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
