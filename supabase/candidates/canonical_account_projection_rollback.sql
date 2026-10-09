-- Restore the immediately preceding account projection functions.
-- This rollback deliberately leaves the existing account/person guards and all
-- other triggers untouched.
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
        -- 같은 person_id를 가진 다른 명부에도 똑같은 profile_id 전파
        UPDATE public.member_directory
        SET
            profile_id = NEW.profile_id,
            is_linked = true
        WHERE person_id = NEW.person_id AND church_id = NEW.church_id
          AND (profile_id IS NULL OR profile_id != NEW.profile_id);

        -- 해당 인물의 모든 그룹 멤버십에도 profile_id 전파
        UPDATE public.group_members
        SET profile_id = NEW.profile_id
        WHERE member_directory_id IN (
            SELECT id FROM public.member_directory
            WHERE person_id = NEW.person_id AND church_id = NEW.church_id
        ) AND (profile_id IS NULL OR profile_id != NEW.profile_id);
    END IF;

    RETURN NEW;
END;
$function$;

COMMIT;
