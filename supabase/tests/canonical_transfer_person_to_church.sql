-- Isolated/local regression test for candidates/canonical_transfer_person_to_church.sql.
-- All fixtures are synthetic and the transaction is rolled back.
\set ON_ERROR_STOP on

BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

DO $shape$
DECLARE
  v_signature regprocedure;
  v_definition text;
BEGIN
  v_signature := to_regprocedure(
    'public.transfer_person_to_church_canonical(uuid,uuid,uuid,uuid,text)'
  );
  IF v_signature IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical church-transfer RPC is not installed.';
  END IF;

  v_definition := pg_get_functiondef(v_signature);
  IF v_definition ~* '\m(member_directory|group_members|member_profiles)\M' THEN
    RAISE EXCEPTION 'FAIL: canonical church-transfer RPC reads a retired membership mirror.';
  END IF;
  IF v_definition !~* 'canonical_current_person_church'
     OR v_definition !~* 'check_is_master'
     OR v_definition !~* 'account_admin_scopes'
     OR v_definition !~* 'sync_membership_to_current_season' THEN
    RAISE EXCEPTION 'FAIL: canonical church-transfer RPC is missing canonical scope or season checks.';
  END IF;
  IF v_definition !~* 'person_church_transfer_events'
     OR v_definition !~* 'person_department_details' THEN
    RAISE EXCEPTION 'FAIL: canonical church-transfer RPC is missing audit or department-detail handling.';
  END IF;
  IF has_function_privilege('anon', v_signature, 'EXECUTE')
     OR NOT has_function_privilege('authenticated', v_signature, 'EXECUTE')
     OR NOT has_function_privilege('service_role', v_signature, 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: canonical church-transfer RPC grants are not least privilege.';
  END IF;
END
$shape$;

INSERT INTO public.churches(id, name)
VALUES
  ('c9100000-0000-0000-0000-000000000001', 'Synthetic source church'),
  ('c9100000-0000-0000-0000-000000000002', 'Synthetic destination church');

INSERT INTO public.departments(id, church_id, name, is_active)
VALUES
  ('d9100000-0000-0000-0000-000000000001', 'c9100000-0000-0000-0000-000000000001', 'Synthetic source department', true),
  ('d9100000-0000-0000-0000-000000000002', 'c9100000-0000-0000-0000-000000000002', 'Synthetic destination department', true);

INSERT INTO public.groups(id, church_id, department_id, name, active_from, is_active)
VALUES
  ('e9100000-0000-0000-0000-000000000001', 'c9100000-0000-0000-0000-000000000001', 'd9100000-0000-0000-0000-000000000001', 'Synthetic source group', public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date), true),
  ('e9100000-0000-0000-0000-000000000002', 'c9100000-0000-0000-0000-000000000002', 'd9100000-0000-0000-0000-000000000002', 'Synthetic destination group', public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date), true);

INSERT INTO public.people(id, church_id, display_name, normalized_phone)
VALUES
  ('f9100000-0000-0000-0000-000000000001', 'c9100000-0000-0000-0000-000000000001', 'Canonical transfer person', '01091000001'),
  ('f9100000-0000-0000-0000-000000000002', 'c9100000-0000-0000-0000-000000000001', 'Future assignment person', NULL),
  ('f9100000-0000-0000-0000-000000000003', 'c9100000-0000-0000-0000-000000000001', 'Approved administrator person', NULL),
  ('f9100000-0000-0000-0000-000000000004', NULL, 'Null cache person', NULL),
  ('f9100000-0000-0000-0000-000000000005', 'c9100000-0000-0000-0000-000000000002', 'Stale cache person', NULL),
  ('f9100000-0000-0000-0000-000000000006', 'c9100000-0000-0000-0000-000000000001', 'Historical only person', NULL),
  ('f9100000-0000-0000-0000-000000000007', 'c9100000-0000-0000-0000-000000000001', 'Conflicting current person', NULL),
  ('f9100000-0000-0000-0000-000000000008', 'c9100000-0000-0000-0000-000000000001', 'Scoped administrator person', NULL);

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('a9200000-0000-0000-0000-000000000001', 'canonical-transfer-master@example.invalid', '{"full_name":"Synthetic master"}'),
  ('a9200000-0000-0000-0000-000000000002', 'canonical-transfer-person@example.invalid', '{"full_name":"Canonical transfer person"}'),
  ('a9200000-0000-0000-0000-000000000003', 'canonical-transfer-approved@example.invalid', '{"full_name":"Approved administrator"}'),
  ('a9200000-0000-0000-0000-000000000004', 'canonical-transfer-scoped@example.invalid', '{"full_name":"Scoped administrator"}'),
  ('a9200000-0000-0000-0000-000000000005', 'canonical-transfer-member@example.invalid', '{"full_name":"Synthetic member"}');

-- Keep the master account outside the person fixture. The other linked
-- profiles intentionally exercise the profile update trigger during transfer.
UPDATE public.profiles
SET full_name = 'Synthetic master',
    role = 'admin',
    admin_status = 'approved',
    is_master = true,
    is_onboarding_complete = true
WHERE id = 'a9200000-0000-0000-0000-000000000001';

UPDATE public.profiles
SET church_id = 'c9100000-0000-0000-0000-000000000001',
    department_id = 'd9100000-0000-0000-0000-000000000001',
    full_name = 'Canonical transfer account',
    phone = '010-9100-0001',
    role = 'member',
    admin_status = NULL,
    person_id = 'f9100000-0000-0000-0000-000000000001',
    is_onboarding_complete = true,
    notes = 'source profile note',
    children_info = 'source children',
    wedding_anniversary = DATE '2020-01-01'
WHERE id = 'a9200000-0000-0000-0000-000000000002';

UPDATE public.profiles
SET church_id = 'c9100000-0000-0000-0000-000000000001',
    department_id = 'd9100000-0000-0000-0000-000000000001',
    full_name = 'Approved administrator',
    role = 'admin',
    admin_status = 'approved',
    person_id = 'f9100000-0000-0000-0000-000000000003',
    is_onboarding_complete = true
WHERE id = 'a9200000-0000-0000-0000-000000000003';

UPDATE public.profiles
SET church_id = 'c9100000-0000-0000-0000-000000000001',
    department_id = 'd9100000-0000-0000-0000-000000000001',
    full_name = 'Scoped administrator',
    role = 'member',
    admin_status = NULL,
    person_id = 'f9100000-0000-0000-0000-000000000008',
    is_onboarding_complete = true
WHERE id = 'a9200000-0000-0000-0000-000000000004';

UPDATE public.profiles
SET full_name = 'Synthetic member',
    role = 'member',
    admin_status = NULL,
    is_onboarding_complete = true
WHERE id = 'a9200000-0000-0000-0000-000000000005';

INSERT INTO public.account_admin_scopes(
  account_id, church_id, department_id, scope_role, status, starts_at,
  grant_source, granted_by
)
VALUES (
  'a9200000-0000-0000-0000-000000000004',
  'c9100000-0000-0000-0000-000000000001',
  'd9100000-0000-0000-0000-000000000001',
  'department_pastor', 'active', now(), 'manual',
  'a9200000-0000-0000-0000-000000000001'
);

INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES
  (
    'b9200000-0000-0000-0000-000000000001',
    'f9100000-0000-0000-0000-000000000001',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'leader', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL, NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000002',
    'f9100000-0000-0000-0000-000000000001',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'member', 'ended',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 70)::timestamp AT TIME ZONE 'Asia/Seoul',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 42)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000003',
    'f9100000-0000-0000-0000-000000000001',
    'c9100000-0000-0000-0000-000000000002',
    'd9100000-0000-0000-0000-000000000002',
    'e9100000-0000-0000-0000-000000000002',
    'member', 'ended',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 140)::timestamp AT TIME ZONE 'Asia/Seoul',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 112)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000004',
    'f9100000-0000-0000-0000-000000000002',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL, NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000005',
    'f9100000-0000-0000-0000-000000000003',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL, NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000006',
    'f9100000-0000-0000-0000-000000000004',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL, NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000007',
    'f9100000-0000-0000-0000-000000000005',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL, NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000008',
    'f9100000-0000-0000-0000-000000000006',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'member', 'ended',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 70)::timestamp AT TIME ZONE 'Asia/Seoul',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 42)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000009',
    'f9100000-0000-0000-0000-000000000007',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL, NULL
  ),
  (
    'b9200000-0000-0000-0000-000000000010',
    'f9100000-0000-0000-0000-000000000008',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL, NULL
  );

INSERT INTO public.person_department_details(
  person_id, department_id, family_name, spouse_name, children_info, notes
)
VALUES (
  'f9100000-0000-0000-0000-000000000001',
  'd9100000-0000-0000-0000-000000000001',
  'source family', 'source spouse', 'source children', 'source department note'
);

INSERT INTO public.weeks(id, church_id, week_date, is_active)
VALUES (
  'f9300000-0000-0000-0000-000000000001',
  'c9100000-0000-0000-0000-000000000001',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  true
);

INSERT INTO public.prayer_entries(
  id, week_id, group_id, content, status, person_id, membership_id,
  recorded_group_id, recorded_department_id
)
VALUES (
  'a9400000-0000-0000-0000-000000000001',
  'f9300000-0000-0000-0000-000000000001',
  'e9100000-0000-0000-0000-000000000001',
  'historical prayer survives church transfer', 'published',
  'f9100000-0000-0000-0000-000000000001',
  'b9200000-0000-0000-0000-000000000001',
  'e9100000-0000-0000-0000-000000000001',
  'd9100000-0000-0000-0000-000000000001'
);

INSERT INTO public.regrouping_seasons(
  id, church_id, department_id, title, status, effective_week_date,
  end_week_date, applied_at, created_at, updated_at
)
VALUES
  (
    'c9300000-0000-0000-0000-000000000001',
    'c9100000-0000-0000-0000-000000000001',
    'd9100000-0000-0000-0000-000000000001',
    'Synthetic source season', 'applied',
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
    now(), now(), now()
  ),
  (
    'c9300000-0000-0000-0000-000000000002',
    'c9100000-0000-0000-0000-000000000002',
    'd9100000-0000-0000-0000-000000000002',
    'Synthetic destination season', 'applied',
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
    now(), now(), now()
  );

INSERT INTO public.regrouping_plan_groups(
  id, season_id, source_group_id, name, sort_order, starts_week_date,
  ends_week_date, plan_status, is_new_member_group
)
VALUES
  (
    'd9300000-0000-0000-0000-000000000001',
    'c9300000-0000-0000-0000-000000000001',
    'e9100000-0000-0000-0000-000000000001',
    'Synthetic source plan group', 0,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
    'active', false
  ),
  (
    'd9300000-0000-0000-0000-000000000002',
    'c9300000-0000-0000-0000-000000000002',
    'e9100000-0000-0000-0000-000000000002',
    'Synthetic destination plan group', 0,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
    'active', false
  );

-- This future assignment blocks the transfer before any source write occurs.
INSERT INTO public.regrouping_plan_assignments(
  id, season_id, plan_group_id, person_id, role_in_group, sort_order,
  source_membership_id, starts_week_date, ends_week_date, change_type
)
VALUES (
  'e9300000-0000-0000-0000-000000000001',
  'c9300000-0000-0000-0000-000000000001',
  'd9300000-0000-0000-0000-000000000001',
  'f9100000-0000-0000-0000-000000000002',
  'member', 0, 'b9200000-0000-0000-0000-000000000004',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 7,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 14,
  'added'
);

CREATE TEMP TABLE church_transfer_prayer_before AS
SELECT id, person_id, membership_id, group_id, recorded_group_id, recorded_department_id, content, status
FROM public.prayer_entries
WHERE id = 'a9400000-0000-0000-0000-000000000001';

CREATE TEMP TABLE church_transfer_memberships_before AS
SELECT id, person_id, church_id, department_id, group_id, role, status, starts_at, ends_at
FROM public.memberships
WHERE id IN (
  'b9200000-0000-0000-0000-000000000001',
  'b9200000-0000-0000-0000-000000000002',
  'b9200000-0000-0000-0000-000000000003'
);

CREATE TEMP TABLE church_transfer_pdd_before AS
SELECT person_id, department_id, family_name, spouse_name, children_info, notes
FROM public.person_department_details
WHERE person_id = 'f9100000-0000-0000-0000-000000000001'
  AND department_id = 'd9100000-0000-0000-0000-000000000001';

CREATE TEMP TABLE church_transfer_event_count_before AS
SELECT count(*)::bigint AS count
FROM private.person_church_transfer_events
WHERE person_id = 'f9100000-0000-0000-0000-000000000001';

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"a9200000-0000-0000-0000-000000000001"}',
  true
);

CREATE TEMP TABLE church_transfer_result AS
SELECT *
FROM public.transfer_person_to_church_canonical(
  'f9100000-0000-0000-0000-000000000001',
  'c9100000-0000-0000-0000-000000000002',
  'd9100000-0000-0000-0000-000000000002',
  'e9100000-0000-0000-0000-000000000002',
  'Synthetic requested church transfer'
);
RESET ROLE;

DO $assert_first_transfer$
DECLARE
  v_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date);
  v_new_id uuid;
  v_event_count bigint;
BEGIN
  SELECT membership_id INTO v_new_id FROM church_transfer_result;
  IF (SELECT count(*) FROM church_transfer_result) <> 1
     OR v_new_id IS NULL
     OR v_new_id IN (SELECT id FROM church_transfer_memberships_before)
     OR (SELECT person_id FROM church_transfer_result) <> 'f9100000-0000-0000-0000-000000000001'
     OR (SELECT church_id FROM church_transfer_result) <> 'c9100000-0000-0000-0000-000000000002'
     OR (SELECT department_id FROM church_transfer_result) <> 'd9100000-0000-0000-0000-000000000002'
     OR (SELECT group_id FROM church_transfer_result) <> 'e9100000-0000-0000-0000-000000000002'
     OR (SELECT role FROM church_transfer_result) <> 'member'
     OR (SELECT status FROM church_transfer_result) <> 'active'
     OR (SELECT ends_at FROM church_transfer_result) IS NOT NULL
     OR (SELECT starts_at FROM church_transfer_result) > clock_timestamp() THEN
    RAISE EXCEPTION 'FAIL: canonical transfer did not return a new destination membership.';
  END IF;

  IF (SELECT status FROM public.memberships WHERE id = 'b9200000-0000-0000-0000-000000000001') <> 'ended'
     OR (SELECT ends_at FROM public.memberships WHERE id = 'b9200000-0000-0000-0000-000000000001') IS NULL
     OR (SELECT starts_at FROM public.memberships WHERE id = 'b9200000-0000-0000-0000-000000000001') IS DISTINCT FROM
        (SELECT starts_at FROM church_transfer_memberships_before WHERE id = 'b9200000-0000-0000-0000-000000000001')
     OR (SELECT group_id FROM public.memberships WHERE id = 'b9200000-0000-0000-0000-000000000001') IS DISTINCT FROM
        (SELECT group_id FROM church_transfer_memberships_before WHERE id = 'b9200000-0000-0000-0000-000000000001')
     OR (SELECT role FROM public.memberships WHERE id = 'b9200000-0000-0000-0000-000000000001') IS DISTINCT FROM
        (SELECT role FROM church_transfer_memberships_before WHERE id = 'b9200000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'FAIL: source membership period or role was not preserved while closing it.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM church_transfer_memberships_before b
    JOIN public.memberships m ON m.id = b.id
    WHERE b.id <> 'b9200000-0000-0000-0000-000000000001'
      AND (m.person_id IS DISTINCT FROM b.person_id
        OR m.church_id IS DISTINCT FROM b.church_id
        OR m.department_id IS DISTINCT FROM b.department_id
        OR m.group_id IS DISTINCT FROM b.group_id
        OR m.role IS DISTINCT FROM b.role
        OR m.status IS DISTINCT FROM b.status
        OR m.starts_at IS DISTINCT FROM b.starts_at
        OR m.ends_at IS DISTINCT FROM b.ends_at)
  ) THEN
    RAISE EXCEPTION 'FAIL: historical memberships were rewritten during the transfer.';
  END IF;

  IF (SELECT count(*) FROM public.memberships WHERE person_id = 'f9100000-0000-0000-0000-000000000001' AND status = 'active') <> 1
     OR NOT EXISTS (
       SELECT 1 FROM public.memberships
       WHERE id = v_new_id AND church_id = 'c9100000-0000-0000-0000-000000000002'
         AND department_id = 'd9100000-0000-0000-0000-000000000002'
         AND group_id = 'e9100000-0000-0000-0000-000000000002'
         AND starts_at <= clock_timestamp() AND ends_at IS NULL
     ) THEN
    RAISE EXCEPTION 'FAIL: canonical active destination membership invariant is broken.';
  END IF;

  IF (SELECT church_id FROM public.people WHERE id = 'f9100000-0000-0000-0000-000000000001') IS DISTINCT FROM 'c9100000-0000-0000-0000-000000000002'
     OR (SELECT primary_profile_id FROM public.people WHERE id = 'f9100000-0000-0000-0000-000000000001') IS DISTINCT FROM 'a9200000-0000-0000-0000-000000000002'
     OR (SELECT person_id FROM public.profiles WHERE id = 'a9200000-0000-0000-0000-000000000002') IS DISTINCT FROM 'f9100000-0000-0000-0000-000000000001'
     OR (SELECT church_id FROM public.profiles WHERE id = 'a9200000-0000-0000-0000-000000000002') IS DISTINCT FROM 'c9100000-0000-0000-0000-000000000002'
     OR (SELECT department_id FROM public.profiles WHERE id = 'a9200000-0000-0000-0000-000000000002') IS DISTINCT FROM 'd9100000-0000-0000-0000-000000000002'
     OR (SELECT role FROM public.profiles WHERE id = 'a9200000-0000-0000-0000-000000000002') IS DISTINCT FROM 'member'
     OR (SELECT admin_status FROM public.profiles WHERE id = 'a9200000-0000-0000-0000-000000000002') IS NOT NULL
     OR (SELECT notes FROM public.profiles WHERE id = 'a9200000-0000-0000-0000-000000000002') IS NOT NULL
     OR (SELECT children_info FROM public.profiles WHERE id = 'a9200000-0000-0000-0000-000000000002') IS NOT NULL
     OR (SELECT wedding_anniversary FROM public.profiles WHERE id = 'a9200000-0000-0000-0000-000000000002') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: profile trigger or account context was not updated canonically.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.person_department_details
    WHERE person_id = 'f9100000-0000-0000-0000-000000000001'
      AND department_id = 'd9100000-0000-0000-0000-000000000002'
      AND family_name IS NULL AND spouse_name IS NULL
      AND children_info IS NULL AND notes IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: destination department details were not created empty.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM church_transfer_pdd_before b
    WHERE NOT EXISTS (
      SELECT 1 FROM public.person_department_details d
      WHERE d.person_id = b.person_id AND d.department_id = b.department_id
        AND d.family_name IS NOT DISTINCT FROM b.family_name
        AND d.spouse_name IS NOT DISTINCT FROM b.spouse_name
        AND d.children_info IS NOT DISTINCT FROM b.children_info
        AND d.notes IS NOT DISTINCT FROM b.notes
    )
  ) THEN
    RAISE EXCEPTION 'FAIL: source department details were copied or overwritten.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM church_transfer_prayer_before b
    WHERE NOT EXISTS (
      SELECT 1 FROM public.prayer_entries p
      WHERE p.id = b.id
        AND p.person_id IS NOT DISTINCT FROM b.person_id
        AND p.membership_id IS NOT DISTINCT FROM b.membership_id
        AND p.group_id IS NOT DISTINCT FROM b.group_id
        AND p.recorded_group_id IS NOT DISTINCT FROM b.recorded_group_id
        AND p.recorded_department_id IS NOT DISTINCT FROM b.recorded_department_id
        AND p.content IS NOT DISTINCT FROM b.content
        AND p.status IS NOT DISTINCT FROM b.status
    )
  ) THEN
    RAISE EXCEPTION 'FAIL: historical prayer was rewritten during church transfer.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.regrouping_plan_assignments
    WHERE season_id = 'c9300000-0000-0000-0000-000000000002'
      AND plan_group_id = 'd9300000-0000-0000-0000-000000000002'
      AND person_id = 'f9100000-0000-0000-0000-000000000001'
      AND source_membership_id = v_new_id
      AND starts_week_date = v_week
      AND change_type = 'added'
  ) THEN
    RAISE EXCEPTION 'FAIL: destination current-season assignment was not synchronized.';
  END IF;

  SELECT count(*) INTO v_event_count
  FROM private.person_church_transfer_events
  WHERE person_id = 'f9100000-0000-0000-0000-000000000001';
  IF v_event_count <> (SELECT count FROM church_transfer_event_count_before) + 1 THEN
    RAISE EXCEPTION 'FAIL: church-transfer audit event was not recorded.';
  END IF;
END
$assert_first_transfer$;

-- NULL and stale people church caches must resolve from one active canonical
-- membership. These calls deliberately have no linked profile.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"a9200000-0000-0000-0000-000000000001"}',
  true
);
CREATE TEMP TABLE church_transfer_null_cache_result AS
SELECT * FROM public.transfer_person_to_church_canonical(
  'f9100000-0000-0000-0000-000000000004',
  'c9100000-0000-0000-0000-000000000002',
  'd9100000-0000-0000-0000-000000000002',
  'e9100000-0000-0000-0000-000000000002',
  'Synthetic null-cache transfer'
);
CREATE TEMP TABLE church_transfer_stale_cache_result AS
SELECT * FROM public.transfer_person_to_church_canonical(
  'f9100000-0000-0000-0000-000000000005',
  'c9100000-0000-0000-0000-000000000002',
  'd9100000-0000-0000-0000-000000000002',
  'e9100000-0000-0000-0000-000000000002',
  'Synthetic stale-cache transfer'
);
RESET ROLE;

DO $assert_cache_fallback$
BEGIN
  IF (SELECT count(*) FROM church_transfer_null_cache_result) <> 1
     OR (SELECT person_id FROM church_transfer_null_cache_result) <> 'f9100000-0000-0000-0000-000000000004'
     OR (SELECT church_id FROM church_transfer_null_cache_result) <> 'c9100000-0000-0000-0000-000000000002'
     OR (SELECT count(*) FROM church_transfer_stale_cache_result) <> 1
     OR (SELECT person_id FROM church_transfer_stale_cache_result) <> 'f9100000-0000-0000-0000-000000000005'
     OR (SELECT church_id FROM church_transfer_stale_cache_result) <> 'c9100000-0000-0000-0000-000000000002' THEN
    RAISE EXCEPTION 'FAIL: NULL or stale people church cache blocked an unambiguous canonical transfer.';
  END IF;
END
$assert_cache_fallback$;

-- A service caller is allowed to move a historical-only person whose canonical
-- people cache still identifies the current church.
SET LOCAL ROLE service_role;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"service_role","sub":"a9200000-0000-0000-0000-000000000001"}',
  true
);
CREATE TEMP TABLE church_transfer_service_result AS
SELECT * FROM public.transfer_person_to_church_canonical(
  'f9100000-0000-0000-0000-000000000006',
  'c9100000-0000-0000-0000-000000000002',
  'd9100000-0000-0000-0000-000000000002',
  NULL,
  'Synthetic service transfer'
);
RESET ROLE;

DO $assert_service_transfer$
BEGIN
  IF (SELECT count(*) FROM church_transfer_service_result) <> 1
     OR (SELECT group_id FROM church_transfer_service_result) IS NOT NULL
     OR (SELECT person_id FROM church_transfer_service_result) <> 'f9100000-0000-0000-0000-000000000006'
     OR (SELECT church_id FROM church_transfer_service_result) <> 'c9100000-0000-0000-0000-000000000002' THEN
    RAISE EXCEPTION 'FAIL: service caller did not receive a canonical ungrouped destination membership.';
  END IF;
END
$assert_service_transfer$;

-- Returning to a previous church always creates a new period. The ended
-- source period and first destination period stay immutable.
CREATE TEMP TABLE church_transfer_before_return AS
SELECT id, person_id, church_id, department_id, group_id, role, status, starts_at, ends_at
FROM public.memberships
WHERE person_id = 'f9100000-0000-0000-0000-000000000001'
  AND id IN (
    'b9200000-0000-0000-0000-000000000001',
    'b9200000-0000-0000-0000-000000000002',
    'b9200000-0000-0000-0000-000000000003'
  );
CREATE TEMP TABLE church_transfer_first_destination AS
SELECT membership_id FROM church_transfer_result;

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"a9200000-0000-0000-0000-000000000001"}',
  true
);
CREATE TEMP TABLE church_transfer_return_result AS
SELECT * FROM public.transfer_person_to_church_canonical(
  'f9100000-0000-0000-0000-000000000001',
  'c9100000-0000-0000-0000-000000000001',
  'd9100000-0000-0000-0000-000000000001',
  'e9100000-0000-0000-0000-000000000001',
  'Synthetic return to previous church'
);
RESET ROLE;

DO $assert_return$
DECLARE
  v_return_id uuid;
  v_first_id uuid;
  v_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date);
  v_event_count bigint;
BEGIN
  SELECT membership_id INTO v_return_id FROM church_transfer_return_result;
  SELECT membership_id INTO v_first_id FROM church_transfer_first_destination;
  IF v_return_id IS NULL OR v_return_id = v_first_id
     OR (SELECT church_id FROM church_transfer_return_result) <> 'c9100000-0000-0000-0000-000000000001'
     OR (SELECT department_id FROM church_transfer_return_result) <> 'd9100000-0000-0000-0000-000000000001'
     OR (SELECT group_id FROM church_transfer_return_result) <> 'e9100000-0000-0000-0000-000000000001'
     OR (SELECT starts_at FROM church_transfer_return_result) > clock_timestamp()
     OR (SELECT ends_at FROM church_transfer_return_result) IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: returning to a previous church did not create a distinct canonical period.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM church_transfer_before_return b
    JOIN public.memberships m ON m.id = b.id
    WHERE m.person_id IS DISTINCT FROM b.person_id
       OR m.church_id IS DISTINCT FROM b.church_id
       OR m.department_id IS DISTINCT FROM b.department_id
       OR m.group_id IS DISTINCT FROM b.group_id
       OR m.role IS DISTINCT FROM b.role
       OR (
         b.id <> 'b9200000-0000-0000-0000-000000000001'
         AND (m.status IS DISTINCT FROM b.status OR m.starts_at IS DISTINCT FROM b.starts_at OR m.ends_at IS DISTINCT FROM b.ends_at)
       )
  ) THEN
    RAISE EXCEPTION 'FAIL: returning to a previous church rewrote an old period.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_return_id AND person_id = 'f9100000-0000-0000-0000-000000000001'
      AND church_id = 'c9100000-0000-0000-0000-000000000001'
      AND ends_at IS NULL
  ) OR (SELECT count(*) FROM public.memberships WHERE person_id = 'f9100000-0000-0000-0000-000000000001' AND status = 'active') <> 1 THEN
    RAISE EXCEPTION 'FAIL: returned person does not have exactly one active destination period.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.regrouping_plan_assignments
    WHERE season_id = 'c9300000-0000-0000-0000-000000000001'
      AND plan_group_id = 'd9300000-0000-0000-0000-000000000001'
      AND person_id = 'f9100000-0000-0000-0000-000000000001'
      AND source_membership_id = v_return_id
      AND starts_week_date = v_week
      AND change_type = 'added'
  ) THEN
    RAISE EXCEPTION 'FAIL: return did not synchronize the destination current-season assignment.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM church_transfer_pdd_before b
    WHERE NOT EXISTS (
      SELECT 1 FROM public.person_department_details d
      WHERE d.person_id = b.person_id AND d.department_id = b.department_id
        AND d.family_name IS NOT DISTINCT FROM b.family_name
        AND d.spouse_name IS NOT DISTINCT FROM b.spouse_name
        AND d.children_info IS NOT DISTINCT FROM b.children_info
        AND d.notes IS NOT DISTINCT FROM b.notes
    )
  ) OR NOT EXISTS (
    SELECT 1 FROM public.person_department_details
    WHERE person_id = 'f9100000-0000-0000-0000-000000000001'
      AND department_id = 'd9100000-0000-0000-0000-000000000002'
      AND family_name IS NULL AND spouse_name IS NULL
      AND children_info IS NULL AND notes IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: return copied or overwrote department-local details.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM church_transfer_prayer_before b
    WHERE NOT EXISTS (
      SELECT 1 FROM public.prayer_entries p
      WHERE p.id = b.id AND p.person_id IS NOT DISTINCT FROM b.person_id
        AND p.membership_id IS NOT DISTINCT FROM b.membership_id
        AND p.group_id IS NOT DISTINCT FROM b.group_id
        AND p.recorded_group_id IS NOT DISTINCT FROM b.recorded_group_id
        AND p.recorded_department_id IS NOT DISTINCT FROM b.recorded_department_id
    )
  ) THEN
    RAISE EXCEPTION 'FAIL: returning to a previous church changed historical prayer.';
  END IF;

  SELECT count(*) INTO v_event_count
  FROM private.person_church_transfer_events
  WHERE person_id = 'f9100000-0000-0000-0000-000000000001';
  IF v_event_count <> (SELECT count FROM church_transfer_event_count_before) + 2 THEN
    RAISE EXCEPTION 'FAIL: return transfer audit event was not recorded.';
  END IF;
END
$assert_return$;

-- Guard checks must fail closed before any source or destination mutation.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"a9200000-0000-0000-0000-000000000001"}',
  true
);
DO $assert_guards$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.transfer_person_to_church_canonical(
      'f9100000-0000-0000-0000-000000000002',
      'c9100000-0000-0000-0000-000000000002',
      'd9100000-0000-0000-0000-000000000002',
      'e9100000-0000-0000-0000-000000000002',
      'future assignment must block'
    );
    RAISE EXCEPTION 'FAIL: future source-season assignment was ignored.';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message NOT ILIKE '%future source-church season%' THEN RAISE; END IF;
  END;
  IF (SELECT status FROM public.memberships WHERE id = 'b9200000-0000-0000-0000-000000000004') <> 'active'
     OR (SELECT church_id FROM public.people WHERE id = 'f9100000-0000-0000-0000-000000000002') IS DISTINCT FROM 'c9100000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: future-assignment rejection changed source state.';
  END IF;

  BEGIN
    PERFORM public.transfer_person_to_church_canonical(
      'f9100000-0000-0000-0000-000000000003',
      'c9100000-0000-0000-0000-000000000002',
      'd9100000-0000-0000-0000-000000000002',
      NULL,
      'approved administrator must block'
    );
    RAISE EXCEPTION 'FAIL: approved administrator transfer was accepted.';
  EXCEPTION WHEN insufficient_privilege THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message NOT ILIKE '%Revoke church administrator%' THEN RAISE; END IF;
  END;
  IF (SELECT status FROM public.memberships WHERE id = 'b9200000-0000-0000-0000-000000000005') <> 'active' THEN
    RAISE EXCEPTION 'FAIL: approved administrator rejection changed source membership.';
  END IF;

  BEGIN
    PERFORM public.transfer_person_to_church_canonical(
      'f9100000-0000-0000-0000-000000000008',
      'c9100000-0000-0000-0000-000000000002',
      'd9100000-0000-0000-0000-000000000002',
      NULL,
      'scoped administrator must block'
    );
    RAISE EXCEPTION 'FAIL: active department scope transfer was accepted.';
  EXCEPTION WHEN insufficient_privilege THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message NOT ILIKE '%Revoke church administrator%' THEN RAISE; END IF;
  END;
  IF (SELECT status FROM public.memberships WHERE id = 'b9200000-0000-0000-0000-000000000010') <> 'active' THEN
    RAISE EXCEPTION 'FAIL: scoped administrator rejection changed source membership.';
  END IF;
END
$assert_guards$;
RESET ROLE;

-- Construct a temporarily deferred conflicting period to ensure a stale cache
-- cannot select one of multiple current churches. The invalid row is removed
-- before the outer transaction closes.
SET CONSTRAINTS ALL DEFERRED;
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status, starts_at
)
VALUES (
  'b9200000-0000-0000-0000-000000000011',
  'f9100000-0000-0000-0000-000000000007',
  'c9100000-0000-0000-0000-000000000002',
  'd9100000-0000-0000-0000-000000000002',
  'e9100000-0000-0000-0000-000000000002',
  'member', 'active',
  (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul'
);
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"a9200000-0000-0000-0000-000000000001"}',
  true
);
DO $assert_conflict$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.transfer_person_to_church_canonical(
      'f9100000-0000-0000-0000-000000000007',
      'c9100000-0000-0000-0000-000000000002',
      'd9100000-0000-0000-0000-000000000002',
      'e9100000-0000-0000-0000-000000000002',
      'conflicting current church must block'
    );
    RAISE EXCEPTION 'FAIL: conflicting current churches were guessed.';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message NOT ILIKE '%current church%' THEN RAISE; END IF;
  END;
END
$assert_conflict$;
RESET ROLE;
DELETE FROM public.memberships
WHERE id = 'b9200000-0000-0000-0000-000000000011';

-- Non-master authenticated callers cannot use the SECURITY DEFINER writer.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"a9200000-0000-0000-0000-000000000005"}',
  true
);
DO $assert_authority$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.transfer_person_to_church_canonical(
      'f9100000-0000-0000-0000-000000000006',
      'c9100000-0000-0000-0000-000000000001',
      'd9100000-0000-0000-0000-000000000001',
      NULL,
      'ordinary caller must block'
    );
    RAISE EXCEPTION 'FAIL: ordinary authenticated caller transferred a person.';
  EXCEPTION WHEN insufficient_privilege THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message NOT ILIKE '%platform administrator%' THEN RAISE; END IF;
  END;
END
$assert_authority$;
RESET ROLE;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
