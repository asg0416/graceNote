-- Isolated/local regression for the canonical writer's group-scoped
-- deactivation. Every fixture is synthetic and rolled back.
--
-- A group leader may end one active membership in the leader's own group.
-- The same person's other group membership and canonical prayer/attendance
-- history must remain unchanged. A member in another group must be rejected.

\set ON_ERROR_STOP on

BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO authenticated, service_role;

DO $shape$
DECLARE
  v_signature text :=
    'public.upsert_canonical_person_membership(uuid,uuid,uuid,uuid,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean,timestamptz,timestamptz,boolean,boolean,boolean)';
  v_definition text;
BEGIN
  IF to_regprocedure(v_signature) IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical person membership writer is missing.';
  END IF;

  SELECT pg_get_functiondef(v_signature::regprocedure) INTO v_definition;
  IF v_definition !~* 'p_is_active'
     OR v_definition !~* 'v_ends_at'
     OR v_definition !~* 'check_group_leader_permission' THEN
    RAISE EXCEPTION 'FAIL: canonical writer is missing the active-period or leader guard.';
  END IF;
  IF v_definition ~* '\mmember_directory\M' THEN
    RAISE EXCEPTION 'FAIL: canonical deactivation still depends on member_directory.';
  END IF;
END
$shape$;

INSERT INTO public.churches (id, name)
VALUES ('a9100000-0000-4000-8000-000000000001', 'Synthetic deactivation church');

INSERT INTO public.departments (id, church_id, name, is_active)
VALUES (
  'a9200000-0000-4000-8000-000000000001',
  'a9100000-0000-4000-8000-000000000001',
  'Synthetic deactivation department',
  true
);

INSERT INTO public.groups (
  id, church_id, department_id, name, is_active, active_from, ended_at
)
VALUES
  (
    'a9300000-0000-4000-8000-000000000001',
    'a9100000-0000-4000-8000-000000000001',
    'a9200000-0000-4000-8000-000000000001',
    'Synthetic leader group',
    true,
    NULL,
    NULL
  ),
  (
    'a9300000-0000-4000-8000-000000000002',
    'a9100000-0000-4000-8000-000000000001',
    'a9200000-0000-4000-8000-000000000001',
    'Synthetic other group',
    true,
    NULL,
    NULL
  );

INSERT INTO public.weeks (id, church_id, week_date, is_active)
VALUES (
  'a9700000-0000-4000-8000-000000000001',
  'a9100000-0000-4000-8000-000000000001',
  (CURRENT_DATE - 14),
  true
);

INSERT INTO public.people (id, church_id, display_name, normalized_phone)
VALUES
  (
    'a9400000-0000-4000-8000-000000000001',
    'a9100000-0000-4000-8000-000000000001',
    'Synthetic group leader',
    '01099100001'
  ),
  (
    'a9400000-0000-4000-8000-000000000002',
    'a9100000-0000-4000-8000-000000000001',
    'Synthetic target member',
    '01099100002'
  ),
  (
    'a9400000-0000-4000-8000-000000000003',
    'a9100000-0000-4000-8000-000000000001',
    'Synthetic other-group member',
    '01099100003'
  );

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES (
  'a9500000-0000-4000-8000-000000000001',
  'synthetic-deactivation-leader@example.invalid',
  '{"full_name":"Synthetic group leader"}'
);

-- The caller is an ordinary account. Its explicit person backlink plus the
-- leader membership below is the only leader authority used by the writer.
UPDATE public.profiles
SET church_id = 'a9100000-0000-4000-8000-000000000001',
    department_id = 'a9200000-0000-4000-8000-000000000001',
    person_id = 'a9400000-0000-4000-8000-000000000001',
    full_name = 'Synthetic group leader',
    role = 'member',
    admin_status = 'none',
    is_master = false,
    is_onboarding_complete = true
WHERE id = 'a9500000-0000-4000-8000-000000000001';

UPDATE public.people
SET primary_profile_id = 'a9500000-0000-4000-8000-000000000001'
WHERE id = 'a9400000-0000-4000-8000-000000000001';

-- No account_admin_scopes row is intentional: the fixture must exercise the
-- explicit group-leader path rather than a department-admin bypass.
INSERT INTO public.memberships (
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES
  (
    'a9600000-0000-4000-8000-000000000001',
    'a9400000-0000-4000-8000-000000000001',
    'a9100000-0000-4000-8000-000000000001',
    'a9200000-0000-4000-8000-000000000001',
    'a9300000-0000-4000-8000-000000000001',
    'leader',
    'active',
    now() - interval '45 days',
    NULL,
    NULL
  ),
  (
    'a9600000-0000-4000-8000-000000000002',
    'a9400000-0000-4000-8000-000000000002',
    'a9100000-0000-4000-8000-000000000001',
    'a9200000-0000-4000-8000-000000000001',
    'a9300000-0000-4000-8000-000000000001',
    'member',
    'active',
    now() - interval '30 days',
    NULL,
    NULL
  ),
  (
    'a9600000-0000-4000-8000-000000000003',
    'a9400000-0000-4000-8000-000000000002',
    'a9100000-0000-4000-8000-000000000001',
    'a9200000-0000-4000-8000-000000000001',
    'a9300000-0000-4000-8000-000000000002',
    'member',
    'active',
    now() - interval '21 days',
    NULL,
    NULL
  ),
  (
    'a9600000-0000-4000-8000-000000000004',
    'a9400000-0000-4000-8000-000000000003',
    'a9100000-0000-4000-8000-000000000001',
    'a9200000-0000-4000-8000-000000000001',
    'a9300000-0000-4000-8000-000000000002',
    'member',
    'active',
    now() - interval '14 days',
    NULL,
    NULL
  );

-- These rows represent historical records tied to the membership being
-- closed. Deactivation must preserve every canonical record column.
INSERT INTO public.prayer_entries (
  id, week_id, group_id, content, status, person_id, membership_id,
  recorded_group_id, recorded_department_id
)
VALUES (
  'a9800000-0000-4000-8000-000000000001',
  'a9700000-0000-4000-8000-000000000001',
  'a9300000-0000-4000-8000-000000000001',
  'Synthetic historical prayer',
  'published',
  'a9400000-0000-4000-8000-000000000002',
  'a9600000-0000-4000-8000-000000000002',
  'a9300000-0000-4000-8000-000000000001',
  'a9200000-0000-4000-8000-000000000001'
);

INSERT INTO public.attendance (
  id, week_id, group_id, person_id, membership_id,
  recorded_group_id, recorded_department_id, status
)
VALUES (
  'a9900000-0000-4000-8000-000000000001',
  'a9700000-0000-4000-8000-000000000001',
  'a9300000-0000-4000-8000-000000000001',
  'a9400000-0000-4000-8000-000000000002',
  'a9600000-0000-4000-8000-000000000002',
  'a9300000-0000-4000-8000-000000000001',
  'a9200000-0000-4000-8000-000000000001',
  'present'
);

CREATE TEMP TABLE deactivation_memberships_before AS
SELECT id, to_jsonb(m) AS row_data
FROM public.memberships AS m
WHERE m.id IN (
  'a9600000-0000-4000-8000-000000000001',
  'a9600000-0000-4000-8000-000000000002',
  'a9600000-0000-4000-8000-000000000003',
  'a9600000-0000-4000-8000-000000000004'
);

CREATE TEMP TABLE deactivation_records_before AS
SELECT 'prayer'::text AS record_type, id, to_jsonb(p) AS row_data
FROM public.prayer_entries AS p
WHERE p.id = 'a9800000-0000-4000-8000-000000000001'
UNION ALL
SELECT 'attendance'::text, id, to_jsonb(a)
FROM public.attendance AS a
WHERE a.id = 'a9900000-0000-4000-8000-000000000001';

DO $fixture_assertions$
BEGIN
  IF (SELECT count(*) FROM deactivation_memberships_before) <> 4
     OR (SELECT count(*) FROM deactivation_records_before) <> 2 THEN
    RAISE EXCEPTION 'FAIL: canonical deactivation fixture is incomplete.';
  END IF;
  IF (SELECT role FROM public.memberships
      WHERE id = 'a9600000-0000-4000-8000-000000000001') IS DISTINCT FROM 'leader' THEN
    RAISE EXCEPTION 'FAIL: explicit leader membership was not created.';
  END IF;
  IF (SELECT person_id FROM public.profiles
      WHERE id = 'a9500000-0000-4000-8000-000000000001') IS DISTINCT FROM
      'a9400000-0000-4000-8000-000000000001'::uuid THEN
    RAISE EXCEPTION 'FAIL: leader profile person backlink was not created.';
  END IF;
END
$fixture_assertions$;

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"a9500000-0000-4000-8000-000000000001"}',
  true
);

DO $leader_deactivation$
DECLARE
  v_before_started timestamptz;
  v_before_ends timestamptz;
  v_after_ends timestamptz;
  v_saved record;
  v_call_started timestamptz := clock_timestamp();
BEGIN
  SELECT starts_at, ends_at
  INTO v_before_started, v_before_ends
  FROM public.memberships
  WHERE id = 'a9600000-0000-4000-8000-000000000002';

  SELECT * INTO v_saved
  FROM public.upsert_canonical_person_membership(
    p_membership_id => 'a9600000-0000-4000-8000-000000000002',
    p_church_id => 'a9100000-0000-4000-8000-000000000001',
    p_department_id => 'a9200000-0000-4000-8000-000000000001',
    p_group_id => 'a9300000-0000-4000-8000-000000000001',
    p_person_id => 'a9400000-0000-4000-8000-000000000002',
    p_full_name => 'Synthetic target member',
    p_is_active => false,
    p_update_person_basics => false,
    p_update_department_details => false
  );

  SELECT ends_at INTO v_after_ends
  FROM public.memberships
  WHERE id = 'a9600000-0000-4000-8000-000000000002';

  IF v_saved.membership_id IS DISTINCT FROM
       'a9600000-0000-4000-8000-000000000002'::uuid
     OR v_saved.status IS DISTINCT FROM 'inactive'
     OR v_saved.ends_at IS NULL
     OR v_after_ends IS NULL
     OR v_after_ends < v_call_started
     OR v_after_ends > clock_timestamp()
     OR v_before_ends IS NOT DISTINCT FROM v_after_ends
     OR (SELECT starts_at FROM public.memberships
         WHERE id = 'a9600000-0000-4000-8000-000000000002')
        IS DISTINCT FROM v_before_started THEN
    RAISE EXCEPTION 'FAIL: own-group deactivation did not close only the selected period.';
  END IF;
END
$leader_deactivation$;

-- The snapshots were created by the fixture owner. Read them as the same
-- owner while checking exact historical rows, then return to authenticated for
-- the out-of-scope leader attempt below.
RESET ROLE;

DO $history_assertions$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM deactivation_memberships_before b
    JOIN public.memberships m ON m.id = b.id
    WHERE b.id <> 'a9600000-0000-4000-8000-000000000002'::uuid
      AND to_jsonb(m) IS DISTINCT FROM b.row_data
  ) THEN
    RAISE EXCEPTION 'FAIL: leader deactivation changed another membership period.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM deactivation_records_before b
    LEFT JOIN public.prayer_entries p
      ON b.record_type = 'prayer' AND p.id = b.id
    LEFT JOIN public.attendance a
      ON b.record_type = 'attendance' AND a.id = b.id
    WHERE coalesce(to_jsonb(p), to_jsonb(a)) IS DISTINCT FROM b.row_data
  ) THEN
    RAISE EXCEPTION 'FAIL: deactivation changed historical prayer or attendance.';
  END IF;

  IF (SELECT status FROM public.memberships
      WHERE id = 'a9600000-0000-4000-8000-000000000003') IS DISTINCT FROM 'active'
     OR (SELECT ends_at FROM public.memberships
         WHERE id = 'a9600000-0000-4000-8000-000000000003') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: same-person membership in the other group was changed.';
  END IF;
END
$history_assertions$;

SET LOCAL ROLE authenticated;

DO $other_group_guard$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.upsert_canonical_person_membership(
      p_membership_id => 'a9600000-0000-4000-8000-000000000004',
      p_church_id => 'a9100000-0000-4000-8000-000000000001',
      p_department_id => 'a9200000-0000-4000-8000-000000000001',
      p_group_id => 'a9300000-0000-4000-8000-000000000002',
      p_person_id => 'a9400000-0000-4000-8000-000000000003',
      p_full_name => 'Synthetic other-group member',
      p_is_active => false,
      p_update_person_basics => false,
      p_update_department_details => false
    );
    RAISE EXCEPTION 'FAIL: leader deactivated a member outside the leader group.';
  EXCEPTION WHEN insufficient_privilege THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF position('scope' IN lower(v_message)) = 0
       AND position('allowed' IN lower(v_message)) = 0 THEN
      RAISE EXCEPTION 'FAIL: unexpected other-group rejection: %', v_message;
    END IF;
  END;

  IF (SELECT status FROM public.memberships
      WHERE id = 'a9600000-0000-4000-8000-000000000004') IS DISTINCT FROM 'active'
     OR (SELECT ends_at FROM public.memberships
         WHERE id = 'a9600000-0000-4000-8000-000000000004') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: rejected other-group deactivation changed the membership.';
  END IF;
END
$other_group_guard$;

RESET ROLE;
DO $pass$
BEGIN
  RAISE NOTICE 'PASS: group leader deactivation closes one membership period, preserves other affiliations and records, and rejects another group.';
END
$pass$;

ROLLBACK;
