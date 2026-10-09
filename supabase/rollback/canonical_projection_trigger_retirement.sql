CREATE OR REPLACE FUNCTION public.handle_department_soft_end()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ended_at timestamp with time zone;
begin
  if NEW.is_active = true then
    NEW.ended_at := null;
    return NEW;
  end if;

  if OLD.is_active is distinct from NEW.is_active and NEW.is_active = false then
    v_ended_at := coalesce(NEW.ended_at, now());
    NEW.ended_at := v_ended_at;

    update public.groups
    set is_active = false,
        ended_at = coalesce(ended_at, v_ended_at)
    where department_id = NEW.id
      and is_active = true;

    update public.memberships
    set status = 'ended',
        ends_at = coalesce(ends_at, v_ended_at),
        updated_at = now()
    where department_id = NEW.id
      and status = 'active';

    update public.member_directory
    set is_active = false,
        left_at = coalesce(left_at, v_ended_at)
    where department_id = NEW.id
      and is_active = true;

    update public.profiles
    set department_id = null
    where department_id = NEW.id;
  end if;

  return NEW;
end;
$function$;

CREATE OR REPLACE FUNCTION public.handle_group_soft_end()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ended_at timestamp with time zone;
begin
  NEW.active_from := coalesce(NEW.active_from, OLD.active_from, OLD.created_at::date, current_date);

  if NEW.is_active = true then
    NEW.ended_at := null;
    return NEW;
  end if;

  if OLD.is_active is distinct from NEW.is_active and NEW.is_active = false then
    v_ended_at := coalesce(NEW.ended_at, now());
    NEW.ended_at := v_ended_at;

    update public.memberships
    set status = case when starts_at > v_ended_at then 'inactive' else 'ended' end,
        ends_at = case
          when starts_at is null then least(coalesce(ends_at, v_ended_at), v_ended_at)
          else greatest(least(coalesce(ends_at, v_ended_at), v_ended_at), starts_at)
        end,
        updated_at = now()
    where group_id = NEW.id
      and status = 'active';

    update public.member_directory
    set group_name = null,
        left_at = coalesce(left_at, v_ended_at)
    where church_id = NEW.church_id
      and department_id = NEW.department_id
      and group_name = OLD.name
      and is_active = true;
  end if;

  return NEW;
end;
$function$;

CREATE OR REPLACE FUNCTION public.phase2_sync_group_delete()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_department_still_exists boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1
    FROM public.departments
    WHERE id = OLD.department_id
  )
  INTO v_department_still_exists;

  UPDATE public.memberships
  SET status = 'ended',
      ends_at = COALESCE(ends_at, now()),
      updated_at = now()
  WHERE group_id = OLD.id
    AND status = 'active';

  IF v_department_still_exists THEN
    UPDATE public.member_directory
    SET group_name = NULL
    WHERE church_id = OLD.church_id
      AND department_id = OLD.department_id
      AND group_name = OLD.name
      AND is_active = true;
  END IF;

  RETURN OLD;
END;
$function$;

CREATE OR REPLACE FUNCTION private.sync_group_name_projection()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF NEW.church_id IS DISTINCT FROM OLD.church_id OR NEW.department_id IS DISTINCT FROM OLD.department_id THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Rename and group relocation require separate workflows.';
 END IF;
 IF nullif(btrim(NEW.name),'') IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Group name cannot be blank.';
 END IF;
 IF EXISTS(SELECT 1 FROM public.groups g WHERE g.id<>NEW.id AND g.church_id=OLD.church_id
  AND g.department_id=OLD.department_id AND btrim(g.name) IN (btrim(OLD.name),btrim(NEW.name))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Resolve ambiguous group names before renaming.';
 END IF;
 -- RLS on the triggering groups write authorizes the actor. This trigger is not callable as an RPC.
 UPDATE public.member_directory SET group_name=NEW.name
 WHERE church_id=OLD.church_id AND department_id=OLD.department_id
  AND btrim(group_name)=btrim(OLD.name) AND is_active IS NOT FALSE;
 RETURN NEW;
END $function$;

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

CREATE TRIGGER sync_profile_to_memberships_trigger AFTER INSERT OR UPDATE OF person_id, full_name, phone ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.sync_profile_to_all_memberships();
