-- Candidate only: canonical read contract for the retiring member_directory table.
--
-- This candidate deliberately creates a new view and RPC. It never replaces,
-- renames, or mutates public.member_directory. Apply only after
-- person_department_details.sql and the final canonical RLS policies are in
-- place. No caller may treat legacy_member_directory_id as membership_id.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.departments') IS NULL
     OR to_regclass('public.groups') IS NULL
     OR to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical person, membership, organization, or department detail tables are missing; apply their candidates first.';
  END IF;

  IF (
    SELECT count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name IN ('birth_date', 'wedding_anniversary', 'avatar_url')
  ) <> 3 THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical people profile columns are missing; apply the person detail candidate first.';
  END IF;

  IF to_regclass('public.person_department_directory_read') IS NOT NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_directory_read already exists; inspect the existing read contract before rerunning this candidate.';
  END IF;
END;
$guard$;

-- The view is intentionally not named member_directory. A joined view with
-- security_invoker keeps the caller's RLS context on every canonical source.
CREATE VIEW public.person_department_directory_read
WITH (security_invoker = true)
AS
WITH canonical AS (
  SELECT
    m.id AS membership_id,
    m.legacy_member_directory_id,
    m.person_id,
    m.church_id,
    m.department_id,
    m.group_id,
    d.name AS department_name,
    g.name AS group_name,
    p.primary_profile_id AS profile_id,
    p.display_name,
    p.normalized_phone,
    p.birth_date,
    p.wedding_anniversary,
    p.avatar_url,
    m.role,
    m.status,
    m.starts_at,
    m.ends_at,
    m.created_at,
    m.updated_at,
    pd.created_at AS detail_created_at,
    pd.family_name,
    pd.spouse_name,
    pd.children_info,
    pd.notes,
    d.is_active AS department_is_active,
    d.ended_at AS department_ended_at,
    g.is_active AS group_is_active,
    g.active_from AS group_active_from,
    g.ended_at AS group_ended_at
  FROM public.memberships AS m
  JOIN public.people AS p
    ON p.id = m.person_id
  LEFT JOIN public.departments AS d
    ON d.id = m.department_id
   AND d.church_id = m.church_id
  LEFT JOIN public.groups AS g
    ON g.id = m.group_id
   AND g.church_id = m.church_id
   AND g.department_id IS NOT DISTINCT FROM m.department_id
  LEFT JOIN public.person_department_details AS pd
    ON pd.person_id = m.person_id
   AND pd.department_id = m.department_id
), classified AS (
  SELECT
    canonical.*,
    CASE
      WHEN canonical.status = 'ended' THEN 'ended'
      WHEN canonical.status = 'inactive'
       AND canonical.ends_at IS NOT NULL
       AND canonical.ends_at <= now() THEN 'ended'
      WHEN canonical.status <> 'active' THEN 'dormant'
      WHEN canonical.ends_at IS NOT NULL
       AND canonical.ends_at <= now() THEN 'ended'
      WHEN canonical.starts_at > now() THEN 'scheduled'
      WHEN canonical.department_id IS NOT NULL
       AND canonical.department_name IS NULL THEN 'dormant'
      WHEN canonical.department_is_active IS FALSE
        OR (canonical.department_ended_at IS NOT NULL
            AND canonical.department_ended_at <= now()) THEN 'dormant'
      WHEN canonical.group_id IS NOT NULL
       AND (
         canonical.group_name IS NULL
         OR canonical.group_is_active IS FALSE
         OR (canonical.group_active_from IS NOT NULL
             AND canonical.group_active_from >
               (now() AT TIME ZONE 'Asia/Seoul')::date)
         OR (canonical.group_ended_at IS NOT NULL
             AND canonical.group_ended_at <= now())
       ) THEN 'dormant'
      ELSE 'current'
    END::text AS membership_state
  FROM canonical
)
SELECT
  classified.membership_id,
  classified.legacy_member_directory_id,
  classified.person_id,
  classified.church_id,
  classified.department_id,
  classified.department_name,
  classified.group_id,
  classified.group_name,
  classified.profile_id,
  classified.display_name,
  classified.display_name AS full_name,
  classified.normalized_phone AS phone,
  classified.normalized_phone,
  classified.role,
  classified.role AS role_in_group,
  classified.status,
  classified.membership_state,
  classified.membership_state = 'current' AS is_current,
  classified.membership_state = 'dormant' AS is_dormant,
  classified.membership_state = 'ended' AS is_ended,
  classified.membership_state = 'scheduled' AS is_scheduled,
  (
    classified.status = 'active'
    AND classified.starts_at <= now()
    AND (classified.ends_at IS NULL OR classified.ends_at > now())
  ) AS is_active,
  classified.starts_at,
  classified.ends_at,
  classified.starts_at AS joined_at,
  classified.ends_at AS left_at,
  classified.created_at,
  classified.updated_at,
  classified.detail_created_at,
  classified.family_name,
  classified.spouse_name,
  classified.children_info,
  classified.notes,
  classified.birth_date,
  classified.wedding_anniversary,
  classified.avatar_url,
  classified.profile_id IS NOT NULL AS is_linked
FROM classified;

COMMENT ON VIEW public.person_department_directory_read IS
  'Canonical read-only directory projection. One row per memberships row; membership_id is canonical and legacy_member_directory_id is an opaque compatibility reference. security_invoker preserves source-table RLS.';
COMMENT ON COLUMN public.person_department_directory_read.membership_id IS
  'Canonical memberships.id. Use this for canonical record scope and writes; it is never a member_directory.id.';
COMMENT ON COLUMN public.person_department_directory_read.legacy_member_directory_id IS
  'Nullable historical member_directory.id reference only. Never use it as membership_id or derive a person from its name.';
COMMENT ON COLUMN public.person_department_directory_read.membership_state IS
  'current, dormant, ended, or scheduled. Classification keeps every membership period and does not deduplicate a person across groups.';
COMMENT ON COLUMN public.person_department_directory_read.is_active IS
  'Canonical membership status/period flag. A membership can be active while dormant because its department or group is inactive.';

REVOKE ALL ON TABLE public.person_department_directory_read
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.person_department_directory_read
  TO authenticated, service_role;

-- Explicit RPC boundary for clients. The required church argument narrows the
-- request; security_invoker on the view and SECURITY INVOKER here retain the
-- underlying RLS authority and do not grant cross-church access.
CREATE FUNCTION public.get_person_department_directory(
  p_church_id uuid,
  p_department_id uuid DEFAULT NULL,
  p_group_id uuid DEFAULT NULL,
  p_person_id uuid DEFAULT NULL,
  p_state text DEFAULT NULL,
  p_include_ended boolean DEFAULT true
)
RETURNS TABLE (
  membership_id uuid,
  legacy_member_directory_id uuid,
  person_id uuid,
  church_id uuid,
  department_id uuid,
  department_name text,
  group_id uuid,
  group_name text,
  profile_id uuid,
  display_name text,
  full_name text,
  phone text,
  normalized_phone text,
  role text,
  role_in_group text,
  status text,
  membership_state text,
  is_current boolean,
  is_dormant boolean,
  is_ended boolean,
  is_scheduled boolean,
  is_active boolean,
  starts_at timestamptz,
  ends_at timestamptz,
  joined_at timestamptz,
  left_at timestamptz,
  created_at timestamptz,
  updated_at timestamptz,
  detail_created_at timestamptz,
  family_name text,
  spouse_name text,
  children_info text,
  notes text,
  birth_date date,
  wedding_anniversary date,
  avatar_url text,
  is_linked boolean
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $function$
  SELECT
    v.membership_id,
    v.legacy_member_directory_id,
    v.person_id,
    v.church_id,
    v.department_id,
    v.department_name,
    v.group_id,
    v.group_name,
    v.profile_id,
    v.display_name,
    v.full_name,
    v.phone,
    v.normalized_phone,
    v.role,
    v.role_in_group,
    v.status,
    v.membership_state,
    v.is_current,
    v.is_dormant,
    v.is_ended,
    v.is_scheduled,
    v.is_active,
    v.starts_at,
    v.ends_at,
    v.joined_at,
    v.left_at,
    v.created_at,
    v.updated_at,
    v.detail_created_at,
    v.family_name,
    v.spouse_name,
    v.children_info,
    v.notes,
    v.birth_date,
    v.wedding_anniversary,
    v.avatar_url,
    v.is_linked
  FROM public.person_department_directory_read AS v
  WHERE v.church_id = p_church_id
    AND (p_department_id IS NULL OR v.department_id = p_department_id)
    AND (p_group_id IS NULL OR v.group_id = p_group_id)
    AND (p_person_id IS NULL OR v.person_id = p_person_id)
    AND (p_state IS NULL OR v.membership_state = p_state)
    AND (p_include_ended OR v.membership_state <> 'ended')
  ORDER BY
    v.display_name,
    v.department_name NULLS LAST,
    v.group_name NULLS LAST,
    v.starts_at DESC,
    v.membership_id;
$function$;

REVOKE ALL ON FUNCTION public.get_person_department_directory(
  uuid, uuid, uuid, uuid, text, boolean
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_person_department_directory(
  uuid, uuid, uuid, uuid, text, boolean
) TO authenticated, service_role;

COMMENT ON FUNCTION public.get_person_department_directory(
  uuid, uuid, uuid, uuid, text, boolean
) IS
  'Explicit canonical directory read. Requires church scope, keeps one row per membership period, and never aliases a legacy member_directory ID as membership_id.';

COMMIT;
