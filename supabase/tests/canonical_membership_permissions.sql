-- Run after canonical_membership_permissions.sql on an isolated local clone.
-- All fixtures are synthetic and rolled back. No production or remote access.
\set ON_ERROR_STOP on

BEGIN;

GRANT USAGE ON SCHEMA public, auth TO authenticated, service_role;
SET LOCAL TIME ZONE 'Asia/Seoul';

INSERT INTO public.churches(id, name)
VALUES
  ('a7100000-0000-0000-0000-000000000001', 'Synthetic permission church A'),
  ('a7100000-0000-0000-0000-000000000002', 'Synthetic permission church B');

INSERT INTO public.departments(id, church_id, name, is_active)
VALUES
  ('a7200000-0000-0000-0000-000000000001', 'a7100000-0000-0000-0000-000000000001', 'Synthetic permission department A', true),
  ('a7200000-0000-0000-0000-000000000002', 'a7100000-0000-0000-0000-000000000002', 'Synthetic permission department B', true);

INSERT INTO public.groups(
  id, church_id, department_id, name, is_active, active_from, ended_at
)
VALUES
  ('a7300000-0000-0000-0000-000000000001', 'a7100000-0000-0000-0000-000000000001', 'a7200000-0000-0000-0000-000000000001', 'Synthetic permission group', true, NULL, NULL),
  ('a7300000-0000-0000-0000-000000000002', 'a7100000-0000-0000-0000-000000000002', 'a7200000-0000-0000-0000-000000000002', 'Synthetic other church group', true, NULL, NULL),
  ('a7300000-0000-0000-0000-000000000003', 'a7100000-0000-0000-0000-000000000001', 'a7200000-0000-0000-0000-000000000001', 'Synthetic historical group', true, NULL, NULL),
  ('a7300000-0000-0000-0000-000000000004', 'a7100000-0000-0000-0000-000000000001', 'a7200000-0000-0000-0000-000000000001', 'Synthetic midweek group', true,
   (CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer), NULL),
  ('a7300000-0000-0000-0000-000000000005', 'a7100000-0000-0000-0000-000000000001', 'a7200000-0000-0000-0000-000000000001', 'Synthetic future group', true,
   (CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer + 7), NULL),
  ('a7300000-0000-0000-0000-000000000006', 'a7100000-0000-0000-0000-000000000001', 'a7200000-0000-0000-0000-000000000001', 'Synthetic ended group', false,
   (CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer - 14), now() - interval '1 day');

INSERT INTO public.weeks(id, church_id, week_date, is_active)
VALUES
  ('a7400000-0000-0000-0000-000000000001', 'a7100000-0000-0000-0000-000000000001', DATE '2026-02-15', true),
  ('a7400000-0000-0000-0000-000000000002', 'a7100000-0000-0000-0000-000000000001', DATE '2026-04-12', true),
  ('a7400000-0000-0000-0000-000000000003', 'a7100000-0000-0000-0000-000000000001', DATE '2026-07-12', true),
  ('a7400000-0000-0000-0000-000000000004', 'a7100000-0000-0000-0000-000000000001',
   (CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer), true);

-- auth.users creates the matching profiles row in the local harness. Keep the
-- person link explicit because profiles.person_id is the only account bridge.
INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('a7500000-0000-0000-0000-000000000001', 'canonical-leader@example.invalid', '{"full_name":"Synthetic canonical leader"}'),
  ('a7500000-0000-0000-0000-000000000002', 'legacy-only-leader@example.invalid', '{"full_name":"Synthetic legacy-only leader"}'),
  ('a7500000-0000-0000-0000-000000000003', 'approved-admin@example.invalid', '{"full_name":"Synthetic approved admin"}'),
  ('a7500000-0000-0000-0000-000000000004', 'master@example.invalid', '{"full_name":"Synthetic master"}'),
  ('a7500000-0000-0000-0000-000000000005', 'ended-group-leader@example.invalid', '{"full_name":"Synthetic ended-group leader"}'),
  ('a7500000-0000-0000-0000-000000000006', 'future-group-leader@example.invalid', '{"full_name":"Synthetic future-group leader"}');

INSERT INTO public.people(id, church_id, display_name)
VALUES
  ('a7600000-0000-0000-0000-000000000001', 'a7100000-0000-0000-0000-000000000001', 'Synthetic canonical leader'),
  ('a7600000-0000-0000-0000-000000000002', 'a7100000-0000-0000-0000-000000000001', 'Synthetic legacy-only leader'),
  ('a7600000-0000-0000-0000-000000000003', 'a7100000-0000-0000-0000-000000000001', 'Synthetic approved admin'),
  ('a7600000-0000-0000-0000-000000000004', 'a7100000-0000-0000-0000-000000000001', 'Synthetic master'),
  ('a7600000-0000-0000-0000-000000000005', 'a7100000-0000-0000-0000-000000000001', 'Synthetic ended-group leader'),
  ('a7600000-0000-0000-0000-000000000006', 'a7100000-0000-0000-0000-000000000001', 'Synthetic future-group leader');

UPDATE public.profiles
SET church_id = 'a7100000-0000-0000-0000-000000000001',
    person_id = CASE id
      WHEN 'a7500000-0000-0000-0000-000000000001' THEN 'a7600000-0000-0000-0000-000000000001'::uuid
      WHEN 'a7500000-0000-0000-0000-000000000002' THEN 'a7600000-0000-0000-0000-000000000002'::uuid
      WHEN 'a7500000-0000-0000-0000-000000000003' THEN 'a7600000-0000-0000-0000-000000000003'::uuid
      WHEN 'a7500000-0000-0000-0000-000000000004' THEN 'a7600000-0000-0000-0000-000000000004'::uuid
      WHEN 'a7500000-0000-0000-0000-000000000005' THEN 'a7600000-0000-0000-0000-000000000005'::uuid
      WHEN 'a7500000-0000-0000-0000-000000000006' THEN 'a7600000-0000-0000-0000-000000000006'::uuid
    END
WHERE id IN (
  'a7500000-0000-0000-0000-000000000001',
  'a7500000-0000-0000-0000-000000000002',
  'a7500000-0000-0000-0000-000000000003',
  'a7500000-0000-0000-0000-000000000004',
  'a7500000-0000-0000-0000-000000000005',
  'a7500000-0000-0000-0000-000000000006'
);

UPDATE public.profiles
SET role = 'admin', admin_status = 'approved'
WHERE id = 'a7500000-0000-0000-0000-000000000003';

UPDATE public.profiles
SET is_master = true
WHERE id = 'a7500000-0000-0000-0000-000000000004';

-- Canonical-only active leader: there is no group_members row for this group.
INSERT INTO public.memberships(
  person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES (
  'a7600000-0000-0000-0000-000000000001',
  'a7100000-0000-0000-0000-000000000001',
  'a7200000-0000-0000-0000-000000000001',
  'a7300000-0000-0000-0000-000000000001',
  'leader', 'active', now() - interval '365 days', NULL
);

-- A leader who joined on Monday must govern the Sunday-started service week.
INSERT INTO public.memberships(
  person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES (
  'a7600000-0000-0000-0000-000000000001',
  'a7100000-0000-0000-0000-000000000001',
  'a7200000-0000-0000-0000-000000000001',
  'a7300000-0000-0000-0000-000000000004',
  'leader', 'active',
  ((CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer + 1)::timestamp AT TIME ZONE 'Asia/Seoul'),
  NULL
);

-- Canonical historical leader: the old week is inside the membership period,
-- while the later week is outside it. This covers ended history semantics.
INSERT INTO public.memberships(
  person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES (
  'a7600000-0000-0000-0000-000000000001',
  'a7100000-0000-0000-0000-000000000001',
  'a7200000-0000-0000-0000-000000000001',
  'a7300000-0000-0000-0000-000000000003',
  'leader', 'ended',
  TIMESTAMPTZ '2026-01-01 00:00:00+09',
  TIMESTAMPTZ '2026-03-01 23:59:59+09'
);

-- This membership starts in the next service week and must not govern the
-- current week or pass current group-leader checks.
INSERT INTO public.memberships(
  person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES (
  'a7600000-0000-0000-0000-000000000006',
  'a7100000-0000-0000-0000-000000000001',
  'a7200000-0000-0000-0000-000000000001',
  'a7300000-0000-0000-0000-000000000005',
  'leader', 'active',
  ((CURRENT_DATE - EXTRACT(DOW FROM CURRENT_DATE)::integer + 9)::timestamp AT TIME ZONE 'Asia/Seoul'),
  NULL
);

-- An active membership on an ended group must not grant current access.
INSERT INTO public.memberships(
  person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES (
  'a7600000-0000-0000-0000-000000000005',
  'a7100000-0000-0000-0000-000000000001',
  'a7200000-0000-0000-0000-000000000001',
  'a7300000-0000-0000-0000-000000000006',
  'leader', 'active', now() - interval '365 days', NULL
);

-- The trigger creates a canonical membership for this row. Removing that
-- canonical row leaves an active GM-only leader for the negative-path check.
INSERT INTO public.group_members(
  id, group_id, profile_id, role_in_group, is_active, joined_at
)
VALUES (
  'a7700000-0000-0000-0000-000000000001',
  'a7300000-0000-0000-0000-000000000001',
  'a7500000-0000-0000-0000-000000000002',
  'leader', true, now()
);
DELETE FROM public.memberships
WHERE person_id = 'a7600000-0000-0000-0000-000000000002'
  AND group_id = 'a7300000-0000-0000-0000-000000000001';

DO $function$
DECLARE
  v_function regprocedure;
BEGIN
  FOREACH v_function IN ARRAY ARRAY[
    'public.can_manage_group_week_record_submission(uuid,uuid,uuid)'::regprocedure,
    'public.check_group_leader_permission(uuid,uuid,text)'::regprocedure,
    'public.is_leader(uuid)'::regprocedure
  ] LOOP
    IF pg_get_functiondef(v_function) ~* 'group_members' THEN
      RAISE EXCEPTION 'FAIL: % still references group_members', v_function;
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS: all three permission readers are canonical-only.';
END
$function$;

SET LOCAL ROLE authenticated;

-- Canonical active leader works without a legacy group_members row.
SELECT set_config('request.jwt.claims', '{"sub":"a7500000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $function$
BEGIN
  IF NOT public.check_group_leader_permission(
    'a7100000-0000-0000-0000-000000000001',
    'a7200000-0000-0000-0000-000000000001',
    'Synthetic permission group'
  ) THEN
    RAISE EXCEPTION 'FAIL: canonical active leader was denied group permission';
  END IF;
  IF NOT public.is_leader('a7100000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'FAIL: canonical active leader was denied is_leader';
  END IF;
  IF NOT public.can_manage_group_week_record_submission(
    'a7300000-0000-0000-0000-000000000001',
    'a7400000-0000-0000-0000-000000000003',
    'a7100000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: canonical active leader was denied current week';
  END IF;
  RAISE NOTICE 'PASS: canonical active leader works without group_members.';
END
$function$;

-- A Monday start still overlaps the Sunday-started current service week.
DO $function$
BEGIN
  IF NOT public.can_manage_group_week_record_submission(
    'a7300000-0000-0000-0000-000000000004',
    'a7400000-0000-0000-0000-000000000004',
    'a7100000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: midweek leader was denied the current service week';
  END IF;
  RAISE NOTICE 'PASS: midweek leader is allowed for the overlapping service week.';
END
$function$;

-- The ended membership remains valid only for its historical week range.
DO $function$
BEGIN
  IF NOT public.can_manage_group_week_record_submission(
    'a7300000-0000-0000-0000-000000000003',
    'a7400000-0000-0000-0000-000000000001',
    'a7100000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: ended leader lost historical week permission';
  END IF;
  IF public.can_manage_group_week_record_submission(
    'a7300000-0000-0000-0000-000000000003',
    'a7400000-0000-0000-0000-000000000002',
    'a7100000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: ended leader gained permission outside period';
  END IF;
  RAISE NOTICE 'PASS: ended membership honors the historical week boundary.';
END
$function$;

-- A leader whose membership begins in the next service week cannot manage the
-- current week and is not a current group leader.
SELECT set_config('request.jwt.claims', '{"sub":"a7500000-0000-0000-0000-000000000006","role":"authenticated"}', true);
DO $function$
BEGIN
  IF public.can_manage_group_week_record_submission(
    'a7300000-0000-0000-0000-000000000005',
    'a7400000-0000-0000-0000-000000000004',
    'a7100000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: next-week future leader managed the current week';
  END IF;
  IF public.check_group_leader_permission(
    'a7100000-0000-0000-0000-000000000001',
    'a7200000-0000-0000-0000-000000000001',
    'Synthetic future group'
  ) THEN
    RAISE EXCEPTION 'FAIL: next-week future leader passed group permission';
  END IF;
  IF public.is_leader('a7100000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'FAIL: next-week future leader passed is_leader';
  END IF;
  RAISE NOTICE 'PASS: next-week future leader is denied current access.';
END
$function$;

-- Group period flags also bound current leader permissions.
SELECT set_config('request.jwt.claims', '{"sub":"a7500000-0000-0000-0000-000000000005","role":"authenticated"}', true);
DO $function$
BEGIN
  IF public.check_group_leader_permission(
    'a7100000-0000-0000-0000-000000000001',
    'a7200000-0000-0000-0000-000000000001',
    'Synthetic ended group'
  ) THEN
    RAISE EXCEPTION 'FAIL: ended group retained group permission';
  END IF;
  IF public.is_leader('a7100000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'FAIL: ended group retained is_leader';
  END IF;
  RAISE NOTICE 'PASS: ended group does not retain current leader access.';
END
$function$;

-- A GM-only leader must not be revived when the canonical membership is gone.
SELECT set_config('request.jwt.claims', '{"sub":"a7500000-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $function$
BEGIN
  IF public.check_group_leader_permission(
    'a7100000-0000-0000-0000-000000000001',
    'a7200000-0000-0000-0000-000000000001',
    'Synthetic permission group'
  ) THEN
    RAISE EXCEPTION 'FAIL: GM-only leader passed group permission';
  END IF;
  IF public.is_leader('a7100000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'FAIL: GM-only leader passed is_leader';
  END IF;
  IF public.can_manage_group_week_record_submission(
    'a7300000-0000-0000-0000-000000000001',
    'a7400000-0000-0000-0000-000000000003',
    'a7100000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: GM-only leader passed current week permission';
  END IF;
  RAISE NOTICE 'PASS: GM-only leader is denied by all canonical readers.';
END
$function$;

-- Approved church admin bypass remains available without memberships.
SELECT set_config('request.jwt.claims', '{"sub":"a7500000-0000-0000-0000-000000000003","role":"authenticated"}', true);
DO $function$
BEGIN
  IF NOT public.check_group_leader_permission(
    'a7100000-0000-0000-0000-000000000001',
    'a7200000-0000-0000-0000-000000000001',
    'Synthetic permission group'
  ) OR NOT public.can_manage_group_week_record_submission(
    'a7300000-0000-0000-0000-000000000001',
    'a7400000-0000-0000-0000-000000000003',
    'a7100000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: approved church admin bypass changed';
  END IF;
  IF public.is_leader('a7100000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'FAIL: approved admin changed is_leader semantics';
  END IF;
  RAISE NOTICE 'PASS: approved church admin bypass is preserved.';
END
$function$;

-- Master remains a global bypass, including a different church target.
SELECT set_config('request.jwt.claims', '{"sub":"a7500000-0000-0000-0000-000000000004","role":"authenticated"}', true);
DO $function$
BEGIN
  IF NOT public.check_group_leader_permission(
    'a7100000-0000-0000-0000-000000000002',
    'a7200000-0000-0000-0000-000000000002',
    'Synthetic other church group'
  ) OR NOT public.can_manage_group_week_record_submission(
    'a7300000-0000-0000-0000-000000000002',
    'a7400000-0000-0000-0000-000000000003',
    'a7100000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: master bypass changed';
  END IF;
  IF public.is_leader('a7100000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'FAIL: master changed is_leader semantics';
  END IF;
  RAISE NOTICE 'PASS: master bypass is preserved.';
END
$function$;

RESET ROLE;
ROLLBACK;
