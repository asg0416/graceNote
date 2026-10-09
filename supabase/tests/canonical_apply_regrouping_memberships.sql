-- Synthetic regression for canonical_apply_regrouping_memberships.sql.
-- Run only against the isolated local replay database; all data is rolled back.

\set ON_ERROR_STOP on
\ir ../candidates/canonical_regrouping_membership_direct.sql
\ir ../candidates/canonical_apply_regrouping_memberships.sql

BEGIN;
SET CONSTRAINTS ALL DEFERRED;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

DO $preflight$
DECLARE
  v_definition text;
  v_repair_definition text;
BEGIN
  v_definition := pg_get_functiondef(
    'public.apply_regrouping_season(uuid)'::regprocedure
  );
  v_repair_definition := pg_get_functiondef(
    'public.repair_applied_regrouping_live_state(uuid)'::regprocedure
  );
  IF v_definition ~* 'public\.member_directory'
     OR v_definition ~* 'source_member_directory_id'
     OR v_definition ~* 'save_regrouping_memberships\s*\(' THEN
    RAISE EXCEPTION 'FAIL: season apply still depends on a legacy directory or writer';
  END IF;
  IF v_repair_definition ~* 'public\.member_directory'
     OR v_repair_definition ~* 'public\.memberships'
     OR v_repair_definition ~* 'starts_at'
     OR v_repair_definition ~* 'ends_at' THEN
    RAISE EXCEPTION 'FAIL: applied-season repair still rewrites canonical membership periods';
  END IF;
  IF position('save_regrouping_memberships_canonical' IN v_definition) = 0
     OR position('membership_id' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'FAIL: season apply does not use the canonical result contract';
  END IF;
  IF position('resolve_person_write_church' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'FAIL: season apply still trusts people.church_id cache directly';
  END IF;
  RAISE NOTICE 'PASS: canonical season apply preflight';
END
$preflight$;

CREATE TEMP TABLE canonical_apply_fixture (
  church_id uuid NOT NULL,
  department_id uuid NOT NULL,
  season_id uuid NOT NULL,
  old_group_id uuid NOT NULL,
  person_id uuid NOT NULL,
  source_membership_id uuid NOT NULL,
  plan_group_id uuid NOT NULL,
  target_end_week date NOT NULL
) ON COMMIT DROP;

WITH fixture AS (
  SELECT
    'ead10000-0000-0000-0000-000000000001'::uuid AS church_id,
    'ead20000-0000-0000-0000-000000000001'::uuid AS department_id,
    'ead30000-0000-0000-0000-000000000001'::uuid AS old_group_id,
    'ead40000-0000-0000-0000-000000000001'::uuid AS person_id,
    'ead50000-0000-0000-0000-000000000001'::uuid AS source_membership_id,
    'ead60000-0000-0000-0000-000000000001'::uuid AS season_id,
    'ead70000-0000-0000-0000-000000000001'::uuid AS plan_group_id,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) AS effective_week
)
INSERT INTO public.churches (id, name)
SELECT church_id, 'Synthetic canonical apply church' FROM fixture;

INSERT INTO public.churches (id, name)
VALUES ('ead10000-0000-0000-0000-000000000002', 'Synthetic stale cache church');

WITH fixture AS (
  SELECT
    'ead10000-0000-0000-0000-000000000001'::uuid AS church_id,
    'ead20000-0000-0000-0000-000000000001'::uuid AS department_id,
    'ead30000-0000-0000-0000-000000000001'::uuid AS old_group_id,
    'ead40000-0000-0000-0000-000000000001'::uuid AS person_id,
    'ead40000-0000-0000-0000-000000000002'::uuid AS stale_cached_person_id,
    'ead40000-0000-0000-0000-000000000003'::uuid AS omitted_person_id,
    'ead50000-0000-0000-0000-000000000001'::uuid AS source_membership_id,
    'ead50000-0000-0000-0000-000000000002'::uuid AS omitted_membership_id,
    'ead50000-0000-0000-0000-000000000003'::uuid AS second_omitted_membership_id,
    'ead60000-0000-0000-0000-000000000001'::uuid AS season_id,
    'ead70000-0000-0000-0000-000000000001'::uuid AS plan_group_id,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) AS effective_week
)
INSERT INTO public.departments (id, church_id, name)
SELECT department_id, church_id, 'Synthetic canonical apply department' FROM fixture;

INSERT INTO public.groups (id, church_id, department_id, name, active_from)
VALUES (
  'ead30000-0000-0000-0000-000000000001',
  'ead10000-0000-0000-0000-000000000001',
  'ead20000-0000-0000-0000-000000000001',
  'Synthetic apply old group',
  DATE '2025-01-05'
);

INSERT INTO public.people (id, church_id, display_name, normalized_phone, birth_date)
VALUES
  (
    'ead40000-0000-0000-0000-000000000001',
    NULL,
    'Synthetic apply person',
    '01012121212',
    DATE '1980-01-02'
  ),
  (
    'ead40000-0000-0000-0000-000000000002',
    'ead10000-0000-0000-0000-000000000002',
    'Synthetic stale cache person',
    '01056565656',
    DATE '1982-05-06'
  ),
  (
    'ead40000-0000-0000-0000-000000000003',
    'ead10000-0000-0000-0000-000000000001',
    'Synthetic omitted person',
    '01034343434',
    DATE '1981-03-04'
  );

INSERT INTO public.person_department_details (
  person_id, department_id, family_name, spouse_name, children_info, notes
)
VALUES (
  'ead40000-0000-0000-0000-000000000001',
  'ead20000-0000-0000-0000-000000000001',
  'Apply family',
  'Apply spouse',
  'Apply children',
  'Apply note'
);

INSERT INTO public.memberships (
  id, person_id, church_id, department_id, group_id, role, status, starts_at
)
VALUES
  (
    'ead50000-0000-0000-0000-000000000001',
    'ead40000-0000-0000-0000-000000000001',
    'ead10000-0000-0000-0000-000000000001',
    'ead20000-0000-0000-0000-000000000001',
    'ead30000-0000-0000-0000-000000000001',
    'member',
    'active',
    TIMESTAMPTZ '2025-01-05 00:00:00+09'
  ),
  (
    'ead50000-0000-0000-0000-000000000002',
    'ead40000-0000-0000-0000-000000000002',
    'ead10000-0000-0000-0000-000000000001',
    'ead20000-0000-0000-0000-000000000001',
    'ead30000-0000-0000-0000-000000000001',
    'member',
    'active',
    TIMESTAMPTZ '2025-01-05 00:00:00+09'
  ),
  (
    'ead50000-0000-0000-0000-000000000003',
    'ead40000-0000-0000-0000-000000000003',
    'ead10000-0000-0000-0000-000000000001',
    'ead20000-0000-0000-0000-000000000001',
    'ead30000-0000-0000-0000-000000000001',
    'member',
    'active',
    TIMESTAMPTZ '2025-01-05 00:00:00+09'
  );

WITH fixture AS (
  SELECT
    'ead10000-0000-0000-0000-000000000001'::uuid AS church_id,
    'ead20000-0000-0000-0000-000000000001'::uuid AS department_id,
    'ead60000-0000-0000-0000-000000000001'::uuid AS season_id,
    'ead70000-0000-0000-0000-000000000001'::uuid AS plan_group_id,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) AS effective_week,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28 AS target_end_week
)
INSERT INTO public.regrouping_seasons (
  id, church_id, department_id, title, status, effective_week_date, end_week_date
)
SELECT season_id, church_id, department_id, 'Synthetic canonical apply season', 'draft', effective_week, target_end_week
FROM fixture;

WITH fixture AS (
  SELECT
    'ead60000-0000-0000-0000-000000000001'::uuid AS season_id,
    'ead70000-0000-0000-0000-000000000001'::uuid AS plan_group_id,
    'ead30000-0000-0000-0000-000000000001'::uuid AS old_group_id,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) AS effective_week,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28 AS target_end_week
)
INSERT INTO public.regrouping_plan_groups (
  id, season_id, source_group_id, name, starts_week_date, ends_week_date, plan_status
)
SELECT plan_group_id, season_id, NULL, 'Synthetic apply target group', effective_week, target_end_week, 'active'
FROM fixture;

WITH fixture AS (
  SELECT
    'ead60000-0000-0000-0000-000000000001'::uuid AS season_id,
    'ead70000-0000-0000-0000-000000000001'::uuid AS plan_group_id,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) AS effective_week,
    public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28 AS target_end_week
)
INSERT INTO public.regrouping_plan_assignments (
  season_id, plan_group_id, person_id, source_membership_id, role_in_group,
  sort_order, starts_week_date, ends_week_date, change_type
)
SELECT
  season_id,
  plan_group_id,
  'ead40000-0000-0000-0000-000000000001'::uuid,
  'ead50000-0000-0000-0000-000000000001'::uuid,
  'leader',
  0,
  effective_week,
  target_end_week,
  'moved'
FROM fixture
UNION ALL
SELECT
  season_id,
  plan_group_id,
  'ead40000-0000-0000-0000-000000000002'::uuid,
  'ead50000-0000-0000-0000-000000000002'::uuid,
  'member',
  1,
  effective_week,
  target_end_week,
  'moved'
FROM fixture;

-- The intentionally canonical assignment/person IDs above are the only
-- identity inputs. The direct writer should materialize one new membership and
-- keep the source/PDD history intact.
CREATE TEMP TABLE canonical_apply_result AS
SELECT *
FROM public.apply_regrouping_season('ead60000-0000-0000-0000-000000000001');

DO $assert_apply$
DECLARE
  v_result record;
  v_source record;
  v_target record;
  v_stale_target record;
  v_omitted record;
  v_detail record;
  v_target_group record;
  v_effective_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date);
  v_target_end_week date := public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) + 28;
  v_effective_start timestamptz := v_effective_week::timestamp AT TIME ZONE 'Asia/Seoul';
  v_effective_end timestamptz := v_effective_start - interval '1 microsecond';
  v_target_end timestamptz := (v_target_end_week::timestamp AT TIME ZONE 'Asia/Seoul') + interval '7 days' - interval '1 microsecond';
BEGIN
  SELECT * INTO v_result FROM canonical_apply_result;
  SELECT status INTO v_target_group
  FROM public.regrouping_seasons
  WHERE id = 'ead60000-0000-0000-0000-000000000001';
  IF v_target_group.status <> 'applied' THEN
    RAISE EXCEPTION 'FAIL: canonical season was not applied';
  END IF;

  SELECT m.status, m.role, m.starts_at, m.ends_at, m.group_id
  INTO v_source
  FROM public.memberships AS m
  WHERE m.id = 'ead50000-0000-0000-0000-000000000001';
  SELECT m.status, m.role, m.starts_at, m.ends_at, m.group_id
  INTO v_target
  FROM public.memberships AS m
  WHERE m.person_id = 'ead40000-0000-0000-0000-000000000001'
    AND m.id <> 'ead50000-0000-0000-0000-000000000001'
    AND m.starts_at = v_effective_start;
  SELECT m.status, m.role, m.starts_at, m.ends_at, m.group_id
  INTO v_stale_target
  FROM public.memberships AS m
  WHERE m.person_id = 'ead40000-0000-0000-0000-000000000002'
    AND m.id <> 'ead50000-0000-0000-0000-000000000002'
    AND m.starts_at = v_effective_start;
  SELECT m.status, m.ends_at
  INTO v_omitted
  FROM public.memberships AS m
  WHERE m.id = 'ead50000-0000-0000-0000-000000000003';
  SELECT d.family_name, d.spouse_name, d.children_info, d.notes
  INTO v_detail
  FROM public.person_department_details AS d
  WHERE d.person_id = 'ead40000-0000-0000-0000-000000000001'
    AND d.department_id = 'ead20000-0000-0000-0000-000000000001';
  SELECT g.is_active, g.ended_at
  INTO v_target_group
  FROM public.groups AS g
  WHERE g.id = 'ead30000-0000-0000-0000-000000000001';

  IF v_result.created_membership_count <> 2
     OR v_result.affected_person_count <> 2
     OR v_source.status <> 'ended'
     OR v_source.role <> 'member'
     OR v_source.ends_at <> v_effective_end
     OR v_target.status <> 'active'
     OR v_target.role <> 'leader'
     OR v_target.starts_at <> v_effective_start
     OR v_target.ends_at <> v_target_end
     OR v_target.group_id IS NULL
     OR v_stale_target.status <> 'active'
     OR v_stale_target.role <> 'member'
     OR v_stale_target.starts_at <> v_effective_start
     OR v_stale_target.ends_at <> v_target_end
     OR v_stale_target.group_id IS NULL
     OR v_omitted.status <> 'ended'
     OR v_omitted.ends_at <> v_effective_end
     OR v_detail.family_name <> 'Apply family'
     OR v_detail.spouse_name <> 'Apply spouse'
     OR v_detail.children_info <> 'Apply children'
     OR v_detail.notes <> 'Apply note'
     OR v_target_group.is_active IS NOT FALSE THEN
    RAISE EXCEPTION 'FAIL: canonical season periods, source history, or details are wrong';
  END IF;
  RAISE NOTICE 'PASS: season apply writes canonical membership periods';
END
$assert_apply$;

DO $assert_atomic$
BEGIN
  BEGIN
    PERFORM public.apply_regrouping_season('ead60000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'already applied season unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF position('already applied' IN SQLERRM) = 0 THEN
      RAISE;
    END IF;
  END;
  IF (SELECT status FROM public.regrouping_seasons WHERE id = 'ead60000-0000-0000-0000-000000000001') <> 'applied' THEN
    RAISE EXCEPTION 'FAIL: repeated apply changed the applied season';
  END IF;
  RAISE NOTICE 'PASS: applied season remains atomic and idempotency-guarded';
END
$assert_atomic$;

-- A stale cache must not let an assignment disappear silently. Once the
-- person has no current target membership and the cache points at another
-- church, apply must reject the plan before creating its group.
UPDATE public.people
SET church_id = 'ead10000-0000-0000-0000-000000000002'::uuid
WHERE id = 'ead40000-0000-0000-0000-000000000003'::uuid;

INSERT INTO public.regrouping_seasons (
  id, church_id, department_id, title, status, effective_week_date, end_week_date
)
VALUES (
  'ead60000-0000-0000-0000-000000000002'::uuid,
  'ead10000-0000-0000-0000-000000000001'::uuid,
  'ead20000-0000-0000-0000-000000000001'::uuid,
  'Synthetic cross-church apply rejection',
  'draft',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 28,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 7
);

INSERT INTO public.regrouping_plan_groups (
  id, season_id, name, starts_week_date, plan_status
)
VALUES (
  'ead70000-0000-0000-0000-000000000002'::uuid,
  'ead60000-0000-0000-0000-000000000002'::uuid,
  'Synthetic rejected target group',
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 28,
  'active'
);

INSERT INTO public.regrouping_plan_assignments (
  season_id, plan_group_id, person_id, role_in_group, sort_order,
  starts_week_date, change_type
)
VALUES (
  'ead60000-0000-0000-0000-000000000002'::uuid,
  'ead70000-0000-0000-0000-000000000002'::uuid,
  'ead40000-0000-0000-0000-000000000003'::uuid,
  'member',
  0,
  public.phase3_week_start((now() AT TIME ZONE 'Asia/Seoul')::date) - 28,
  'added'
);

DO $assert_reject$
BEGIN
  BEGIN
    PERFORM public.apply_regrouping_season('ead60000-0000-0000-0000-000000000002'::uuid);
    RAISE EXCEPTION 'cross-church canonical person unexpectedly applied';
  EXCEPTION WHEN OTHERS THEN
    IF position('missing or cross-church canonical person' IN SQLERRM) = 0 THEN
      RAISE;
    END IF;
  END;
  IF (SELECT status FROM public.regrouping_seasons WHERE id = 'ead60000-0000-0000-0000-000000000002'::uuid) <> 'draft' THEN
    RAISE EXCEPTION 'FAIL: invalid canonical person changed season status';
  END IF;
  RAISE NOTICE 'PASS: missing or cross-church canonical person is rejected before writes';
END
$assert_reject$;

ROLLBACK;
