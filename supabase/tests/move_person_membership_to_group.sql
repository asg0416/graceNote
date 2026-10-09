-- Isolated/local regression test for candidates/move_person_membership_to_group.sql.
-- All rows use synthetic ids and the transaction is rolled back.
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
    'public.move_person_membership_to_group(uuid,uuid,date,uuid)'
  );
  IF v_signature IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical move RPC is not installed.';
  END IF;
  v_definition := pg_get_functiondef(v_signature);
  IF v_definition ~* '\m(member_directory|group_members|member_profiles)\M' THEN
    RAISE EXCEPTION 'FAIL: canonical move RPC reads a retired membership mirror.';
  END IF;
  IF v_definition !~* 'canonical_current_person_church'
     OR v_definition !~* 'can_manage_department'
     OR v_definition !~* 'check_is_master' THEN
    RAISE EXCEPTION 'FAIL: canonical move RPC is missing current-church or authority checks.';
  END IF;
  IF v_definition ~* 'v_person\.church_id\s+IS DISTINCT FROM'
     OR v_definition !~* 'v_target_department\.is_active'
     OR v_definition !~* 'target department is not active for the effective week' THEN
    RAISE EXCEPTION 'FAIL: move RPC still trusts the people church cache or omits target-department period validation.';
  END IF;
  IF to_regprocedure('public.move_person_membership_to_group(uuid,uuid,date)') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: stale three-argument move RPC overload remains installed.';
  END IF;
  IF has_function_privilege('anon', v_signature, 'EXECUTE')
     OR NOT has_function_privilege('authenticated', v_signature, 'EXECUTE')
     OR NOT has_function_privilege('service_role', v_signature, 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: canonical move RPC grants are not least privilege.';
  END IF;
END
$shape$;

INSERT INTO public.churches(id, name)
VALUES
  ('a7800000-0000-0000-0000-000000000001', '이동 테스트 교회 A'),
  ('a7800000-0000-0000-0000-000000000002', '이동 테스트 교회 B');

INSERT INTO public.departments(id, church_id, name, is_active)
VALUES
  ('b7800000-0000-0000-0000-000000000001', 'a7800000-0000-0000-0000-000000000001', '이동 테스트 부서 A', true),
  ('b7800000-0000-0000-0000-000000000002', 'a7800000-0000-0000-0000-000000000002', '이동 테스트 부서 B', true),
  ('b7800000-0000-0000-0000-000000000003', 'a7800000-0000-0000-0000-000000000001', '이동 테스트 부서 C', true),
  ('b7800000-0000-0000-0000-000000000004', 'a7800000-0000-0000-0000-000000000001', '종료 이동 테스트 부서', false);

INSERT INTO public.groups(id, church_id, department_id, name, active_from, is_active)
VALUES
  ('c7800000-0000-0000-0000-000000000001', 'a7800000-0000-0000-0000-000000000001', 'b7800000-0000-0000-0000-000000000001', '이동 전 조', public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date), true),
  ('c7800000-0000-0000-0000-000000000002', 'a7800000-0000-0000-0000-000000000001', 'b7800000-0000-0000-0000-000000000001', '이동 후 조', public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date), true),
  ('c7800000-0000-0000-0000-000000000003', 'a7800000-0000-0000-0000-000000000001', 'b7800000-0000-0000-0000-000000000001', '예약 조', public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date), true),
  ('c7800000-0000-0000-0000-000000000004', 'a7800000-0000-0000-0000-000000000002', 'b7800000-0000-0000-0000-000000000002', '다른 교회 조', public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date), true),
  ('c7800000-0000-0000-0000-000000000005', 'a7800000-0000-0000-0000-000000000001', 'b7800000-0000-0000-0000-000000000003', '다른 부서 조', public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date), true),
  ('c7800000-0000-0000-0000-000000000006', 'a7800000-0000-0000-0000-000000000001', 'b7800000-0000-0000-0000-000000000004', '종료 부서 조', public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date), true);

INSERT INTO public.weeks(id, church_id, week_date, is_active)
VALUES (
  'd7800000-0000-0000-0000-000000000001',
  'a7800000-0000-0000-0000-000000000001',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  true
);

INSERT INTO public.people(id, church_id, display_name)
VALUES
  ('e7800000-0000-0000-0000-000000000001', 'a7800000-0000-0000-0000-000000000001', '기간 보존 성도'),
  ('e7800000-0000-0000-0000-000000000002', 'a7800000-0000-0000-0000-000000000001', '권한 경계 성도'),
  ('e7800000-0000-0000-0000-000000000003', 'a7800000-0000-0000-0000-000000000001', '미래 예정 성도'),
  ('e7800000-0000-0000-0000-000000000004', 'a7800000-0000-0000-0000-000000000001', '부서 이동 성도'),
  ('e7800000-0000-0000-0000-000000000005', 'a7800000-0000-0000-0000-000000000001', '미편성 이동 성도'),
  ('e7800000-0000-0000-0000-000000000006', 'a7800000-0000-0000-0000-000000000001', '미편성 출발 성도'),
  ('e7800000-0000-0000-0000-000000000007', 'a7800000-0000-0000-0000-000000000001', '예약 이동 현재 성도'),
  ('e7800000-0000-0000-0000-000000000008', 'a7800000-0000-0000-0000-000000000001', '부서 미편성 이동 성도');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('f7800000-0000-0000-0000-000000000001', 'canonical-move-admin@example.invalid', '{"full_name":"이동 관리자"}'),
  ('f7800000-0000-0000-0000-000000000002', 'canonical-move-member@example.invalid', '{"full_name":"일반 사용자"}');

UPDATE public.profiles
SET church_id = 'a7800000-0000-0000-0000-000000000001',
    department_id = 'b7800000-0000-0000-0000-000000000001',
    role = CASE WHEN id = 'f7800000-0000-0000-0000-000000000001' THEN 'admin' ELSE 'member' END,
    admin_status = CASE WHEN id = 'f7800000-0000-0000-0000-000000000001' THEN 'approved' ELSE NULL END,
    is_onboarding_complete = true
WHERE id IN (
  'f7800000-0000-0000-0000-000000000001',
  'f7800000-0000-0000-0000-000000000002'
);

INSERT INTO public.account_admin_scopes(account_id, church_id, department_id, scope_role)
VALUES (
  'f7800000-0000-0000-0000-000000000001',
  'a7800000-0000-0000-0000-000000000001',
  'b7800000-0000-0000-0000-000000000001',
  'department_pastor'
);

INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES
  (
    'a7810000-0000-0000-0000-000000000001',
    'e7800000-0000-0000-0000-000000000001',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    'leader', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 21)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL,
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000002',
    'e7800000-0000-0000-0000-000000000001',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000003',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 7)::timestamp AT TIME ZONE 'Asia/Seoul',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000003',
    'e7800000-0000-0000-0000-000000000002',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL,
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000004',
    'e7800000-0000-0000-0000-000000000003',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 7)::timestamp AT TIME ZONE 'Asia/Seoul',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 21)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000005',
    'e7800000-0000-0000-0000-000000000001',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    'member', 'ended',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 70)::timestamp AT TIME ZONE 'Asia/Seoul',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 42)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000006',
    'e7800000-0000-0000-0000-000000000004',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL,
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000007',
    'e7800000-0000-0000-0000-000000000005',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    'leader', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL,
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000008',
    'e7800000-0000-0000-0000-000000000006',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    NULL,
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL,
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000009',
    'e7800000-0000-0000-0000-000000000007',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL,
    NULL
  ),
  (
    'a7810000-0000-0000-0000-000000000010',
    'e7800000-0000-0000-0000-000000000008',
    'a7800000-0000-0000-0000-000000000001',
    'b7800000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    'member', 'active',
    (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14)::timestamp AT TIME ZONE 'Asia/Seoul',
    NULL,
    NULL
  );

-- The people church value is only a cache: NULL and stale values must not
-- block an otherwise unambiguous canonical current membership.
UPDATE public.people
SET church_id = NULL
WHERE id = 'e7800000-0000-0000-0000-000000000004';
UPDATE public.people
SET church_id = 'a7800000-0000-0000-0000-000000000002'
WHERE id = 'e7800000-0000-0000-0000-000000000005';

INSERT INTO public.prayer_entries(
  id, week_id, group_id, content, status, person_id, membership_id,
  recorded_group_id, recorded_department_id
)
VALUES (
  'a7820000-0000-0000-0000-000000000001',
  'd7800000-0000-0000-0000-000000000001',
  'c7800000-0000-0000-0000-000000000001',
  '이동 전 기록',
  'published',
  'e7800000-0000-0000-0000-000000000001',
  'a7810000-0000-0000-0000-000000000001',
  'c7800000-0000-0000-0000-000000000001',
  'b7800000-0000-0000-0000-000000000001'
);

-- Applied season and its source assignment exercise the existing plan-period
-- update contract without depending on a directory identity.
INSERT INTO public.regrouping_seasons(
  id, church_id, department_id, title, status, effective_week_date,
  applied_at, created_at, updated_at, end_week_date
)
VALUES (
  'a7830000-0000-0000-0000-000000000001',
  'a7800000-0000-0000-0000-000000000001',
  'b7800000-0000-0000-0000-000000000001',
  '이동 테스트 시즌',
  'applied',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
  now(), now(), now(),
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28
), (
  'a7830000-0000-0000-0000-000000000002',
  'a7800000-0000-0000-0000-000000000001',
  'b7800000-0000-0000-0000-000000000003',
  '이동 테스트 도착 부서 시즌',
  'applied',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
  now(), now(), now(),
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28
);

INSERT INTO public.regrouping_plan_groups(
  id, season_id, source_group_id, name, sort_order, starts_week_date,
  ends_week_date, plan_status, is_new_member_group
)
VALUES
  (
    'a7840000-0000-0000-0000-000000000001',
    'a7830000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000001',
    '이동 전 조', 0,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
    'active', false
  ),
  (
    'a7840000-0000-0000-0000-000000000002',
    'a7830000-0000-0000-0000-000000000001',
    'c7800000-0000-0000-0000-000000000002',
    '이동 후 조', 1,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
    'active', false
  );

INSERT INTO public.regrouping_plan_assignments(
  id, season_id, plan_group_id, person_id, role_in_group, sort_order,
  source_membership_id, source_member_directory_id, starts_week_date,
  ends_week_date, change_type
)
VALUES (
  'a7850000-0000-0000-0000-000000000001',
  'a7830000-0000-0000-0000-000000000001',
  'a7840000-0000-0000-0000-000000000001',
  'e7800000-0000-0000-0000-000000000001',
  'leader', 0,
  'a7810000-0000-0000-0000-000000000001',
  NULL,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
  NULL
), (
  'a7850000-0000-0000-0000-000000000002',
  'a7830000-0000-0000-0000-000000000001',
  'a7840000-0000-0000-0000-000000000001',
  'e7800000-0000-0000-0000-000000000005',
  'leader', 1,
  'a7810000-0000-0000-0000-000000000007',
  NULL,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
  NULL
), (
  'a7850000-0000-0000-0000-000000000003',
  'a7830000-0000-0000-0000-000000000001',
  NULL,
  'e7800000-0000-0000-0000-000000000006',
  'member', 0,
  'a7810000-0000-0000-0000-000000000008',
  NULL,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 14,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28,
  NULL
);

CREATE TEMP TABLE move_prayer_before AS
SELECT id, person_id, membership_id, group_id, recorded_group_id, recorded_department_id
FROM public.prayer_entries
WHERE id = 'a7820000-0000-0000-0000-000000000001';

CREATE TEMP TABLE move_future_before AS
SELECT id, person_id, group_id, starts_at, ends_at, status
FROM public.memberships
WHERE id IN (
  'a7810000-0000-0000-0000-000000000002',
  'a7810000-0000-0000-0000-000000000004'
);

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"f7800000-0000-0000-0000-000000000001"}',
  true
);

CREATE TEMP TABLE move_result AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000001',
  'c7800000-0000-0000-0000-000000000002',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  NULL
);
RESET ROLE;

DO $assert_move$
DECLARE
  v_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date);
  v_start timestamptz := v_week::timestamp AT TIME ZONE 'Asia/Seoul';
  v_source_end timestamptz;
  v_target_id uuid;
  v_target_count integer;
  v_membership_count integer;
BEGIN
  v_source_end := greatest(
    (SELECT starts_at FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000001'),
    v_start - interval '1 second'
  );
  SELECT membership_id INTO v_target_id FROM move_result;
  IF v_target_id IS NULL OR v_target_id = 'a7810000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: move did not return a new target membership.';
  END IF;
  SELECT count(*) INTO v_target_count
  FROM public.memberships
  WHERE person_id = 'e7800000-0000-0000-0000-000000000001'
    AND group_id = 'c7800000-0000-0000-0000-000000000002'
    AND status = 'active';
  IF v_target_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: expected one active target membership, got %.', v_target_count;
  END IF;
  IF (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000001') <> 'ended'
     OR (SELECT ends_at FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000001') IS DISTINCT FROM v_source_end
     OR (SELECT starts_at FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000001') >= v_start THEN
    RAISE EXCEPTION 'FAIL: source period was not closed at the effective boundary.';
  END IF;
  IF (SELECT starts_at FROM public.memberships WHERE id = v_target_id) IS DISTINCT FROM v_start
     OR (SELECT ends_at FROM public.memberships WHERE id = v_target_id) IS NOT NULL
     OR (SELECT legacy_member_directory_id FROM public.memberships WHERE id = v_target_id) IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: target period/pointer is not the canonical copy expected.';
  END IF;
  SELECT count(*) INTO v_membership_count
  FROM public.memberships
  WHERE person_id = 'e7800000-0000-0000-0000-000000000001';
  IF v_membership_count <> 4 THEN
    RAISE EXCEPTION 'FAIL: historical or scheduled memberships were removed (count=%).', v_membership_count;
  END IF;
  IF (SELECT count(*) FROM move_prayer_before) <> 1
     OR EXISTS (
       SELECT 1
       FROM move_prayer_before b
       JOIN public.prayer_entries p ON p.id = b.id
       WHERE p.person_id IS DISTINCT FROM b.person_id
          OR p.membership_id IS DISTINCT FROM b.membership_id
          OR p.group_id IS DISTINCT FROM b.group_id
          OR p.recorded_group_id IS DISTINCT FROM b.recorded_group_id
          OR p.recorded_department_id IS DISTINCT FROM b.recorded_department_id
     ) THEN
    RAISE EXCEPTION 'FAIL: prayer record snapshot changed during the move.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM move_future_before b
    JOIN public.memberships m ON m.id = b.id
    WHERE m.person_id IS DISTINCT FROM b.person_id
       OR m.group_id IS DISTINCT FROM b.group_id
       OR m.starts_at IS DISTINCT FROM b.starts_at
       OR m.ends_at IS DISTINCT FROM b.ends_at
       OR m.status IS DISTINCT FROM b.status
  ) THEN
    RAISE EXCEPTION 'FAIL: unrelated scheduled membership changed.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.regrouping_plan_assignments rpa
    WHERE rpa.season_id = 'a7830000-0000-0000-0000-000000000001'
      AND rpa.plan_group_id = 'a7840000-0000-0000-0000-000000000002'
      AND rpa.person_id = 'e7800000-0000-0000-0000-000000000001'
      AND rpa.source_membership_id = v_target_id
      AND rpa.change_type = 'moved'
      AND rpa.starts_week_date = v_week
      AND rpa.previous_source_group_id = 'c7800000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: season target assignment was not updated.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.regrouping_plan_assignments rpa
    WHERE rpa.id = 'a7850000-0000-0000-0000-000000000001'
      AND rpa.ends_week_date = v_week - 7
  ) THEN
    RAISE EXCEPTION 'FAIL: season source assignment period was not preserved.';
  END IF;
END
$assert_move$;

-- Retrying the same source/target/week is a no-op and returns the original
-- target membership instead of creating a second active period.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"f7800000-0000-0000-0000-000000000001"}',
  true
);
CREATE TEMP TABLE move_retry AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000001',
  'c7800000-0000-0000-0000-000000000002',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  NULL
);

DO $assert_retry$
BEGIN
  IF (SELECT count(*) FROM move_retry) <> 1
     OR (SELECT membership_id FROM move_retry) IS DISTINCT FROM (SELECT membership_id FROM move_result)
     OR (SELECT count(*) FROM public.memberships WHERE person_id = 'e7800000-0000-0000-0000-000000000001') <> 4
     OR (SELECT count(*) FROM public.memberships WHERE person_id = 'e7800000-0000-0000-0000-000000000001' AND group_id = 'c7800000-0000-0000-0000-000000000002' AND status = 'active') <> 1 THEN
    RAISE EXCEPTION 'FAIL: repeated canonical move was not idempotent.';
  END IF;
END
$assert_retry$;

-- NULL target explicitly moves a grouped member to the source department's
-- unassigned roster and closes the current season source assignment.
CREATE TEMP TABLE unassigned_move_result AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000007',
  NULL,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  NULL
);

DO $assert_unassigned$
DECLARE
  v_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date);
  v_start timestamptz := v_week::timestamp AT TIME ZONE 'Asia/Seoul';
  v_target_id uuid;
BEGIN
  SELECT membership_id INTO v_target_id FROM unassigned_move_result;
  IF v_target_id IS NULL
     OR (SELECT group_id FROM unassigned_move_result) IS NOT NULL
     OR (SELECT department_id FROM unassigned_move_result) <> 'b7800000-0000-0000-0000-000000000001'
     OR (SELECT role FROM public.memberships WHERE id = v_target_id) <> 'leader'
     OR (SELECT starts_at FROM public.memberships WHERE id = v_target_id) IS DISTINCT FROM v_start
     OR (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000007') <> 'ended'
     OR (SELECT count(*) FROM public.memberships WHERE person_id = 'e7800000-0000-0000-0000-000000000005' AND status = 'active' AND group_id IS NULL) <> 1 THEN
    RAISE EXCEPTION 'FAIL: grouped-to-unassigned transition did not preserve canonical period/role.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.regrouping_plan_assignments rpa
    WHERE rpa.id = 'a7850000-0000-0000-0000-000000000002'
      AND rpa.ends_week_date = v_week - 7
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.regrouping_plan_assignments rpa
    WHERE rpa.season_id = 'a7830000-0000-0000-0000-000000000001'
      AND rpa.plan_group_id IS NULL
      AND rpa.person_id = 'e7800000-0000-0000-0000-000000000005'
      AND rpa.source_membership_id = v_target_id
      AND rpa.change_type = 'moved'
      AND rpa.starts_week_date = v_week
  ) THEN
    RAISE EXCEPTION 'FAIL: unassigned season assignment was not split from its source period.';
  END IF;
END
$assert_unassigned$;

-- The NULL target is idempotent just like a grouped target.
CREATE TEMP TABLE unassigned_retry AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000007',
  NULL,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  NULL
);

DO $assert_unassigned_retry$
BEGIN
  IF (SELECT count(*) FROM unassigned_retry) <> 1
     OR (SELECT membership_id FROM unassigned_retry) IS DISTINCT FROM (SELECT membership_id FROM unassigned_move_result)
     OR (SELECT count(*) FROM public.memberships WHERE person_id = 'e7800000-0000-0000-0000-000000000005' AND status = 'active' AND group_id IS NULL) <> 1 THEN
    RAISE EXCEPTION 'FAIL: repeated unassigned move was not idempotent.';
  END IF;
END
$assert_unassigned_retry$;

-- A canonical unassigned membership can be assigned to a group through the
-- same period-splitting contract.
CREATE TEMP TABLE assigned_from_unassigned_result AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000008',
  'c7800000-0000-0000-0000-000000000002',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  NULL
);

DO $assert_assigned_from_unassigned$
DECLARE
  v_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date);
  v_target_id uuid;
BEGIN
  SELECT membership_id INTO v_target_id FROM assigned_from_unassigned_result;
  IF v_target_id IS NULL
     OR (SELECT group_id FROM assigned_from_unassigned_result) <> 'c7800000-0000-0000-0000-000000000002'
     OR (SELECT department_id FROM assigned_from_unassigned_result) <> 'b7800000-0000-0000-0000-000000000001'
     OR (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000008') <> 'ended'
     OR (SELECT group_id FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000008') IS NOT NULL
     OR (SELECT count(*) FROM public.memberships WHERE person_id = 'e7800000-0000-0000-0000-000000000006' AND status = 'active' AND group_id = 'c7800000-0000-0000-0000-000000000002') <> 1 THEN
    RAISE EXCEPTION 'FAIL: unassigned-to-group transition did not create the target department period.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.regrouping_plan_assignments rpa
    WHERE rpa.id = 'a7850000-0000-0000-0000-000000000003'
      AND rpa.ends_week_date = v_week - 7
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.regrouping_plan_assignments rpa
    WHERE rpa.season_id = 'a7830000-0000-0000-0000-000000000001'
      AND rpa.plan_group_id = 'a7840000-0000-0000-0000-000000000002'
      AND rpa.person_id = 'e7800000-0000-0000-0000-000000000006'
      AND rpa.source_membership_id = v_target_id
      AND rpa.change_type = 'moved'
      AND rpa.starts_week_date = v_week
  ) THEN
    RAISE EXCEPTION 'FAIL: unassigned-to-group season assignment was not synchronized.';
  END IF;
END
$assert_assigned_from_unassigned$;

-- A scheduled source period can be moved at its own future week, and its
-- source end remains the target end.  This also proves the future period is
-- not clamped to the current week.
CREATE TEMP TABLE future_move_result AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000004',
  'c7800000-0000-0000-0000-000000000002',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 7,
  NULL
);
RESET ROLE;

DO $assert_future$
DECLARE
  v_future_start timestamptz := (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 7)::timestamp AT TIME ZONE 'Asia/Seoul';
  v_future_end timestamptz := (public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 21)::timestamp AT TIME ZONE 'Asia/Seoul';
  v_target_id uuid;
BEGIN
  SELECT membership_id INTO v_target_id FROM future_move_result;
  IF v_target_id IS NULL
     OR (SELECT starts_at FROM public.memberships WHERE id = v_target_id) IS DISTINCT FROM v_future_start
     OR (SELECT ends_at FROM public.memberships WHERE id = v_target_id) IS DISTINCT FROM v_future_end
     OR (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000004') <> 'ended'
     OR (SELECT ends_at FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000004') IS DISTINCT FROM v_future_start THEN
    RAISE EXCEPTION 'FAIL: future scheduled move did not preserve its requested period.';
  END IF;
END
$assert_future$;

-- Scheduling a move one week ahead keeps a presently active source period
-- current until its boundary while the new target reads as scheduled.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"f7800000-0000-0000-0000-000000000001"}',
  true
);
CREATE TEMP TABLE scheduled_current_move_result AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000009',
  'c7800000-0000-0000-0000-000000000002',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 7,
  NULL
);

DO $assert_scheduled_current$
DECLARE
  v_target_id uuid;
  v_source_state text;
  v_target_state text;
BEGIN
  SELECT membership_id INTO v_target_id FROM scheduled_current_move_result;
  SELECT membership_state INTO v_source_state
  FROM public.person_department_directory_read
  WHERE membership_id = 'a7810000-0000-0000-0000-000000000009';
  SELECT membership_state INTO v_target_state
  FROM public.person_department_directory_read
  WHERE membership_id = v_target_id;
  IF (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000009') <> 'active'
     OR (SELECT ends_at FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000009') <= now()
     OR v_source_state IS DISTINCT FROM 'current'
     OR v_target_state IS DISTINCT FROM 'scheduled' THEN
    RAISE EXCEPTION 'FAIL: future move hid the current source or failed to classify the target as scheduled.';
  END IF;
END
$assert_scheduled_current$;
RESET ROLE;

-- Cross-church targets are rejected before touching the source.  A
-- cross-department target in the same church additionally requires a scope
-- for the destination department.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"f7800000-0000-0000-0000-000000000001"}',
  true
);
DO $assert_target$
BEGIN
  BEGIN
    PERFORM public.move_person_membership_to_group(
      'a7810000-0000-0000-0000-000000000003',
      'c7800000-0000-0000-0000-000000000004',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
      NULL
    );
    RAISE EXCEPTION 'FAIL: cross-church target was accepted.';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    PERFORM public.move_person_membership_to_group(
      'a7810000-0000-0000-0000-000000000003',
      'c7800000-0000-0000-0000-000000000005',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
      NULL
    );
    RAISE EXCEPTION 'FAIL: cross-department target was accepted.';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM public.move_person_membership_to_group(
      'a7810000-0000-0000-0000-000000000003',
      'c7800000-0000-0000-0000-000000000005',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
      'b7800000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: mismatched explicit target department was accepted.';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    PERFORM public.move_person_membership_to_group(
      'a7810000-0000-0000-0000-000000000003',
      'c7800000-0000-0000-0000-000000000006',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
      NULL
    );
    RAISE EXCEPTION 'FAIL: inactive target department was accepted.';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  IF (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000003') <> 'active' THEN
    RAISE EXCEPTION 'FAIL: rejected move changed the source.';
  END IF;
  IF (SELECT group_id FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000003') <> 'c7800000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: rejected target-department move changed the source group.';
  END IF;
END
$assert_target$;

SET LOCAL ROLE service_role;
INSERT INTO public.account_admin_scopes(account_id, church_id, department_id, scope_role)
VALUES (
  'f7800000-0000-0000-0000-000000000001',
  'a7800000-0000-0000-0000-000000000001',
  'b7800000-0000-0000-0000-000000000003',
  'department_pastor'
);
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"f7800000-0000-0000-0000-000000000001"}',
  true
);

CREATE TEMP TABLE cross_department_move_result AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000006',
  'c7800000-0000-0000-0000-000000000005',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  NULL
);

DO $assert_cross_department$
DECLARE
  v_target_id uuid;
BEGIN
  SELECT membership_id INTO v_target_id FROM cross_department_move_result;
  IF v_target_id IS NULL
     OR (SELECT church_id FROM cross_department_move_result) <> 'a7800000-0000-0000-0000-000000000001'
     OR (SELECT department_id FROM cross_department_move_result) <> 'b7800000-0000-0000-0000-000000000003'
     OR (SELECT group_id FROM cross_department_move_result) <> 'c7800000-0000-0000-0000-000000000005'
     OR (SELECT legacy_member_directory_id FROM cross_department_move_result) IS NOT NULL
     OR (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000006') <> 'ended'
     OR (SELECT count(*) FROM public.memberships WHERE person_id = 'e7800000-0000-0000-0000-000000000004' AND department_id = 'b7800000-0000-0000-0000-000000000003' AND group_id = 'c7800000-0000-0000-0000-000000000005' AND status = 'active') <> 1 THEN
    RAISE EXCEPTION 'FAIL: authorized same-church cross-department move was not isolated to a new canonical period.';
  END IF;
END
$assert_cross_department$;

-- A NULL group with an explicit destination department moves to that
-- department's unassigned roster and requires the destination scope too.
CREATE TEMP TABLE cross_department_unassigned_result AS
SELECT *
FROM public.move_person_membership_to_group(
  'a7810000-0000-0000-0000-000000000010',
  NULL,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
  'b7800000-0000-0000-0000-000000000003'
);

DO $assert_cross_department_unassigned$
DECLARE
  v_target_id uuid;
  v_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date);
BEGIN
  SELECT membership_id INTO v_target_id FROM cross_department_unassigned_result;
  IF v_target_id IS NULL
     OR (SELECT department_id FROM cross_department_unassigned_result) <> 'b7800000-0000-0000-0000-000000000003'
     OR (SELECT group_id FROM cross_department_unassigned_result) IS NOT NULL
     OR (SELECT legacy_member_directory_id FROM cross_department_unassigned_result) IS NOT NULL
     OR (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000010') <> 'ended'
     OR (SELECT count(*) FROM public.memberships WHERE person_id = 'e7800000-0000-0000-0000-000000000008' AND department_id = 'b7800000-0000-0000-0000-000000000003' AND group_id IS NULL AND status = 'active') <> 1
     OR NOT EXISTS (
       SELECT 1
       FROM public.regrouping_plan_assignments rpa
       WHERE rpa.season_id = 'a7830000-0000-0000-0000-000000000002'
         AND rpa.plan_group_id IS NULL
         AND rpa.person_id = 'e7800000-0000-0000-0000-000000000008'
         AND rpa.source_membership_id = v_target_id
         AND rpa.starts_week_date = v_week
         AND rpa.change_type = 'moved'
     ) THEN
    RAISE EXCEPTION 'FAIL: explicit cross-department unassigned move was not isolated to a destination period.';
  END IF;
END
$assert_cross_department_unassigned$;

-- An ordinary member has no department management scope and cannot move the
-- second synthetic person's membership.
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"f7800000-0000-0000-0000-000000000002"}',
  true
);
DO $assert_authority$
BEGIN
  BEGIN
    PERFORM public.move_person_membership_to_group(
      'a7810000-0000-0000-0000-000000000003',
      'c7800000-0000-0000-0000-000000000002',
      public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date),
      NULL
    );
    RAISE EXCEPTION 'FAIL: ordinary member moved a canonical membership.';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$assert_authority$;
RESET ROLE;

DO $final$
BEGIN
  IF (SELECT status FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000003') <> 'active'
     OR (SELECT group_id FROM public.memberships WHERE id = 'a7810000-0000-0000-0000-000000000003') <> 'c7800000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: unauthorized source membership changed.';
  END IF;
  RAISE NOTICE 'PASS: canonical move periods, unassigned transitions, cross-department scope, future visibility, season update, snapshots, idempotency, and authority boundaries.';
END
$final$;

ROLLBACK;
