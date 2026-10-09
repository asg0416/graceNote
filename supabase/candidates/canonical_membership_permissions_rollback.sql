-- Restore the exact three function bodies present before
-- canonical_membership_permissions.sql.
BEGIN;

CREATE OR REPLACE FUNCTION public.can_manage_group_week_record_submission(
  p_group_id uuid,
  p_week_id uuid,
  p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  WITH target_week AS (
    SELECT w.week_date
    FROM public.weeks w
    WHERE w.id = p_week_id
      AND w.church_id = p_church_id
    LIMIT 1
  ),
  current_profile AS (
    SELECT p.id, p.person_id
    FROM public.profiles p
    WHERE p.id = auth.uid()
    LIMIT 1
  )
  SELECT coalesce(
    current_setting('request.jwt.claim.role', true) = 'service_role'
    OR coalesce(public.check_is_master(), false)
    OR coalesce(public.is_admin_approved(p_church_id), false)
    OR EXISTS (
      SELECT 1
      FROM public.group_members gm
      JOIN current_profile cp
        ON cp.id = gm.profile_id
      WHERE gm.group_id = p_group_id
        AND gm.role_in_group IN ('leader', 'admin')
        AND gm.is_active = true
    )
    OR EXISTS (
      SELECT 1
      FROM public.memberships m
      JOIN current_profile cp
        ON cp.person_id = m.person_id
      JOIN target_week tw
        ON true
      WHERE m.group_id = p_group_id
        AND m.role IN ('leader', 'admin')
        AND m.status IN ('active', 'ended')
        AND (m.starts_at IS NULL OR m.starts_at::date <= tw.week_date)
        AND (m.ends_at IS NULL OR m.ends_at::date >= tw.week_date)
    ),
    false
  );
$function$;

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
  -- A. Check if user is a Church Admin (Global Admin)
  -- Reusing existing helper if available, or manual check for safety
  IF EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid()
    AND (
      (role = 'admin' AND admin_status = 'approved' AND church_id = target_church_id)
      OR is_master = true
    )
  ) THEN
    RETURN TRUE;
  END IF;

  -- B. Check if user is a Leader/Board of the specific group
  RETURN EXISTS (
    SELECT 1
    FROM public.group_members gm
    JOIN public.groups g ON gm.group_id = g.id
    WHERE gm.profile_id = auth.uid()
      AND gm.role_in_group IN ('leader', 'admin') -- Check role in group
      AND gm.is_active = true
      AND g.church_id = target_church_id
      AND g.department_id = target_department_id
      AND g.name = target_group_name -- String match on Group Name
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.is_leader(
  target_church_id uuid DEFAULT NULL::uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.group_members gm
    JOIN public.groups g ON gm.group_id = g.id
    WHERE gm.profile_id = auth.uid()
    AND gm.role_in_group IN ('leader', 'admin')
    AND gm.is_active = true
    AND (target_church_id IS NULL OR g.church_id = target_church_id)
  );
END;
$function$;

COMMIT;
