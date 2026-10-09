-- Explicit administrator scopes and real leader memberships.
BEGIN;
CREATE OR REPLACE FUNCTION public.check_group_leader_permission(
  target_church_id uuid,
  target_department_id uuid,
  target_group_name text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.role(), '') = 'service_role' THEN RETURN true; END IF;
  IF NOT coalesce(public.account_access_allowed(), false) THEN RETURN false; END IF;
  IF public.check_is_master() OR public.can_manage_department(target_church_id, target_department_id) THEN
    RETURN true;
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM public.profiles p
    JOIN public.memberships m
      ON m.person_id = p.person_id
     AND m.church_id = target_church_id
    JOIN public.groups g
      ON g.id = m.group_id
     AND g.church_id = target_church_id
    WHERE p.id = auth.uid()
      AND m.department_id = target_department_id
      AND m.role = 'leader'
      AND m.status = 'active'
      AND (m.starts_at IS NULL OR m.starts_at <= now())
      AND (m.ends_at IS NULL OR m.ends_at > now())
      AND g.is_active = true
      AND (
        g.active_from IS NULL
        OR g.active_from <= (now() AT TIME ZONE 'Asia/Seoul')::date
      )
      AND (g.ended_at IS NULL OR g.ended_at > now())
      AND g.department_id = target_department_id
      AND g.name = target_group_name
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.is_leader(
  target_church_id uuid DEFAULT NULL::uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  RETURN EXISTS (
    SELECT 1
    FROM public.profiles p
    JOIN public.memberships m
      ON m.person_id = p.person_id
    JOIN public.groups g
      ON g.id = m.group_id
     AND g.church_id = m.church_id
    WHERE p.id = auth.uid()
      AND m.role = 'leader'
      AND m.status = 'active'
      AND (m.starts_at IS NULL OR m.starts_at <= now())
      AND (m.ends_at IS NULL OR m.ends_at > now())
      AND g.is_active = true
      AND (
        g.active_from IS NULL
        OR g.active_from <= (now() AT TIME ZONE 'Asia/Seoul')::date
      )
      AND (g.ended_at IS NULL OR g.ended_at > now())
      AND (target_church_id IS NULL OR m.church_id = target_church_id)
  );
END;
$function$;


COMMIT;
