-- Replace the three group-leadership readers with canonical memberships.
-- This candidate deliberately leaves legacy group_members writes, triggers, and
-- foreign keys untouched. Apply only after reviewing the isolated test.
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
    SELECT p.person_id
    FROM public.profiles p
    WHERE p.id = auth.uid()
    LIMIT 1
  )
  SELECT coalesce(
    coalesce(auth.role(), '') = 'service_role'
    OR coalesce(public.check_is_master(), false)
    OR coalesce(public.is_admin_approved(p_church_id), false)
    OR EXISTS (
      SELECT 1
      FROM public.memberships m
      JOIN current_profile cp
        ON cp.person_id = m.person_id
      JOIN target_week tw
        ON true
      WHERE m.church_id = p_church_id
        AND m.group_id = p_group_id
        AND m.role IN ('leader', 'admin')
        AND m.status IN ('active', 'ended')
        -- Service weeks are KST [week_date, week_date + 7). A membership
        -- starting midweek still governs that week's records.
        AND (
          m.starts_at IS NULL
          OR m.starts_at < ((tw.week_date + 7)::timestamp AT TIME ZONE 'Asia/Seoul')
        )
        AND (
          m.ends_at IS NULL
          OR m.ends_at >= (tw.week_date::timestamp AT TIME ZONE 'Asia/Seoul')
        )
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
  -- Preserve the existing church-approved admin and global master bypass.
  IF EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = auth.uid()
      AND (
        (
          p.role = 'admin'
          AND p.admin_status = 'approved'
          AND p.church_id = target_church_id
        )
        OR p.is_master = true
      )
  ) THEN
    RETURN TRUE;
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
      AND m.role IN ('leader', 'admin')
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
      AND m.role IN ('leader', 'admin')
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
