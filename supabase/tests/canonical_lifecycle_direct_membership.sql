-- Synthetic rollback-only regression for canonical_lifecycle_restore_memberships.sql.
-- Run after the candidate on an isolated local database.  No source rows are
-- printed and the complete fixture is rolled back at the end.
\set ON_ERROR_STOP on

BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';

DO $preflight$
DECLARE
  v_restore text;
  v_status text;
BEGIN
  IF coalesce(to_regclass('public.memberships_active_group_period_no_overlap'),to_regclass('public.memberships_active_person_group_unique')) IS NULL
     OR coalesce(to_regclass('public.memberships_active_unassigned_period_no_overlap'),to_regclass('public.memberships_active_person_unassigned_unique')) IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical active membership uniqueness indexes are missing.';
  END IF;

  v_restore := pg_get_functiondef(
    'public.restore_person_department_affiliation(uuid,uuid,uuid,uuid[])'::regprocedure
  );
  v_status := pg_get_functiondef(
    'public.set_person_department_active_status(uuid,uuid,uuid,boolean)'::regprocedure
  );

  IF v_restore ~* 'where\s+md\.id\s*=\s*v_selected_membership\.legacy_member_directory_id' THEN
    RAISE EXCEPTION 'FAIL: restore still validates the legacy pointer through member_directory.';
  END IF;
  IF lower(v_restore) LIKE '%with ranked_active_memberships as (%' THEN
    RAISE EXCEPTION 'FAIL: restore still performs legacy-projection active cleanup.';
  END IF;
  IF v_restore !~* 'select\s+distinct\s+m\.legacy_member_directory_id\s+from\s+public\.memberships\s+m' THEN
    RAISE EXCEPTION 'FAIL: restore does not return explicit canonical legacy pointers.';
  END IF;
  IF v_status !~* 'select\s+distinct\s+m\.legacy_member_directory_id\s+from\s+public\.memberships\s+m' THEN
    RAISE EXCEPTION 'FAIL: status RPC does not return explicit canonical legacy pointers.';
  END IF;
  IF v_restore !~* 'can_manage_department\s*\(p_church_id\s*,\s*p_department_id\)' OR
     v_status !~* 'can_manage_department\s*\(p_church_id\s*,\s*p_department_id\)' THEN
    RAISE EXCEPTION 'FAIL: department-scoped authority guard was removed.';
  END IF;
  IF v_restore !~* 'canonical_current_person_church\s*\(p_person_id\)' OR
     v_status !~* 'canonical_current_person_church\s*\(p_person_id\)' THEN
    RAISE EXCEPTION 'FAIL: current person church scope guard was removed.';
  END IF;

  IF v_restore ILIKE '%public.member_directory%' OR v_status ILIKE '%public.member_directory%' THEN
    RAISE EXCEPTION 'FAIL: lifecycle still accesses the legacy directory';
  END IF;

  RAISE NOTICE 'PASS: lifecycle candidate uses canonical decision/return paths and keeps department authority.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES
  ('a7600000-0000-0000-0000-000000000001', 'Synthetic lifecycle restore church'),
  ('a7600000-0000-0000-0000-000000000002', 'Synthetic lifecycle destination church');

INSERT INTO public.departments(id, church_id, name)
VALUES
  (
    'b7600000-0000-0000-0000-000000000001',
    'a7600000-0000-0000-0000-000000000001',
    'Synthetic lifecycle restore department'
  ),
  (
    'b7600000-0000-0000-0000-000000000002',
    'a7600000-0000-0000-0000-000000000002',
    'Synthetic lifecycle destination department'
  );

INSERT INTO public.groups(id, church_id, department_id, name, is_active)
VALUES
  (
    'c7600000-0000-0000-0000-000000000001',
    'a7600000-0000-0000-0000-000000000001',
    'b7600000-0000-0000-0000-000000000001',
    'Synthetic current restore group',
    true
  ),
  (
    'c7600000-0000-0000-0000-000000000002',
    'a7600000-0000-0000-0000-000000000001',
    'b7600000-0000-0000-0000-000000000001',
    'Synthetic scheduled restore group',
    true
  ),
  (
    'c7600000-0000-0000-0000-000000000003',
    'a7600000-0000-0000-0000-000000000001',
    'b7600000-0000-0000-0000-000000000001',
    'Synthetic historical restore group',
    true
  );

INSERT INTO public.people(id, church_id, display_name)
VALUES
  (
    'd7600000-0000-0000-0000-000000000001',
    'a7600000-0000-0000-0000-000000000001',
    'Synthetic canonical-only restore person'
  ),
  (
    'd7600000-0000-0000-0000-000000000002',
    'a7600000-0000-0000-0000-000000000001',
    'Synthetic canonical-only status person'
  ),
  (
    'd7600000-0000-0000-0000-000000000003',
    'a7600000-0000-0000-0000-000000000002',
    'Synthetic moved current-church person'
  );

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES (
  'f7600000-0000-0000-0000-000000000001',
  'synthetic-lifecycle-scoped-admin@example.invalid',
  '{"full_name":"Synthetic lifecycle scoped admin"}'
);

SET LOCAL ROLE service_role;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"f7600000-0000-0000-0000-000000000001","role":"service_role"}',
  true
);
UPDATE public.profiles
SET church_id = 'a7600000-0000-0000-0000-000000000001',
    department_id = NULL,
    role = 'admin',
    admin_status = 'approved',
    is_master = false,
    is_onboarding_complete = true
WHERE id = 'f7600000-0000-0000-0000-000000000001';
INSERT INTO public.account_admin_scopes(account_id, church_id, department_id, scope_role)
VALUES (
  'f7600000-0000-0000-0000-000000000001',
  'a7600000-0000-0000-0000-000000000001',
  'b7600000-0000-0000-0000-000000000001',
  'department_pastor'
);
RESET ROLE;

-- Person 1 has one ended canonical period, one older historical period, and a
-- later scheduled period.  There is deliberately no member_directory row.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES
  (
    'e7600000-0000-0000-0000-000000000001',
    'd7600000-0000-0000-0000-000000000001',
    'a7600000-0000-0000-0000-000000000001',
    'b7600000-0000-0000-0000-000000000001',
    'c7600000-0000-0000-0000-000000000001',
    'member', 'ended', now() - interval '60 days', now() - interval '30 days', NULL
  ),
  (
    'e7600000-0000-0000-0000-000000000002',
    'd7600000-0000-0000-0000-000000000001',
    'a7600000-0000-0000-0000-000000000001',
    'b7600000-0000-0000-0000-000000000001',
    'c7600000-0000-0000-0000-000000000003',
    'member', 'ended', now() - interval '120 days', now() - interval '90 days', NULL
  ),
  (
    'e7600000-0000-0000-0000-000000000003',
    'd7600000-0000-0000-0000-000000000001',
    'a7600000-0000-0000-0000-000000000001',
    'b7600000-0000-0000-0000-000000000001',
    'c7600000-0000-0000-0000-000000000002',
    'member', 'active', now() + interval '21 days', NULL, NULL
  );

CREATE TEMP TABLE restore_before AS
SELECT id, to_jsonb(m) AS row_data
FROM public.memberships m
WHERE m.id IN (
  'e7600000-0000-0000-0000-000000000001',
  'e7600000-0000-0000-0000-000000000002',
  'e7600000-0000-0000-0000-000000000003'
);

DO $prepare$
BEGIN
  IF (SELECT count(*) FROM restore_before) <> 3 THEN
    RAISE EXCEPTION 'FAIL: canonical restore fixture missing';
  END IF;
  IF to_regclass('public.member_directory') IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM public.member_directory WHERE person_id='d7600000-0000-0000-0000-000000000001') THEN
      RAISE EXCEPTION 'FAIL: canonical restore fixture has a directory row';
    END IF;
  END IF;
END
$prepare$;

SET LOCAL ROLE service_role;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-000000000760","role":"service_role"}',
  true
);
CREATE TEMP TABLE restore_return AS
SELECT *
FROM public.restore_person_department_affiliation(
  'd7600000-0000-0000-0000-000000000001',
  'a7600000-0000-0000-0000-000000000001',
  'b7600000-0000-0000-0000-000000000001',
  NULL
);
RESET ROLE;

DO $restore_assertions$
DECLARE
  v_old_end timestamptz;
  v_new_id uuid;
  v_new_start timestamptz;
BEGIN
  IF (SELECT count(*) FROM restore_return) <> 0 THEN
    RAISE EXCEPTION 'FAIL: canonical-only restore returned an inferred legacy ID.';
  END IF;

  IF (SELECT count(*)
      FROM public.memberships m
      WHERE m.person_id = 'd7600000-0000-0000-0000-000000000001'
        AND m.group_id = 'c7600000-0000-0000-0000-000000000001'
        AND m.status = 'active') <> 1 THEN
    RAISE EXCEPTION 'FAIL: canonical-only restore did not create one active current period.';
  END IF;

  SELECT ends_at
  INTO v_old_end
  FROM public.memberships
  WHERE id = 'e7600000-0000-0000-0000-000000000001';

  SELECT id, starts_at
  INTO v_new_id, v_new_start
  FROM public.memberships
  WHERE person_id = 'd7600000-0000-0000-0000-000000000001'
    AND group_id = 'c7600000-0000-0000-0000-000000000001'
    AND status = 'active';

  IF v_new_id = 'e7600000-0000-0000-0000-000000000001'
     OR v_new_start < v_old_end
     OR EXISTS (
       SELECT 1
       FROM public.memberships m
       WHERE m.id = v_new_id
         AND (m.legacy_member_directory_id IS NOT NULL OR m.restored_by_event_id IS NULL)
     ) THEN
    RAISE EXCEPTION 'FAIL: canonical-only restore did not create a fresh unlinked membership period.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM restore_before b
    JOIN public.memberships m ON m.id = b.id
    WHERE b.id IN (
        'e7600000-0000-0000-0000-000000000001',
        'e7600000-0000-0000-0000-000000000002',
        'e7600000-0000-0000-0000-000000000003'
      )
      AND to_jsonb(m) IS DISTINCT FROM b.row_data
  ) THEN
    RAISE EXCEPTION 'FAIL: restore rewrote a closed history row or scheduled future row.';
  END IF;

  IF (SELECT count(*)
      FROM public.memberships m
      WHERE m.person_id = 'd7600000-0000-0000-0000-000000000001'
        AND m.status = 'active') <> 2 THEN
    RAISE EXCEPTION 'FAIL: restore changed the scheduled canonical membership count.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_lifecycle_events e
    WHERE e.person_id = 'd7600000-0000-0000-0000-000000000001'
      AND e.action = 'restore'
      AND e.metadata ->> 'source' = 'restore_person_department_affiliation'
  ) THEN
    RAISE EXCEPTION 'FAIL: restore lifecycle event is missing.';
  END IF;

  RAISE NOTICE 'PASS: canonical-only restore creates a new period, preserves history/future, and returns no inferred ID.';
END
$restore_assertions$;

-- Person 2 exercises both status directions through the public wrapper.  The
-- old active period is closed once and restore must append a fresh period.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES (
  'e7600000-0000-0000-0000-000000000004',
  'd7600000-0000-0000-0000-000000000002',
  'a7600000-0000-0000-0000-000000000001',
  'b7600000-0000-0000-0000-000000000001',
  'c7600000-0000-0000-0000-000000000001',
  'member', 'active', now() - interval '10 days', NULL, NULL
);

-- A scoped administrator of church A must not restore a historical A row for
-- a person whose canonical current church cache is B.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES (
  'e7600000-0000-0000-0000-000000000005',
  'd7600000-0000-0000-0000-000000000003',
  'a7600000-0000-0000-0000-000000000001',
  'b7600000-0000-0000-0000-000000000001',
  'c7600000-0000-0000-0000-000000000001',
  'member', 'ended', now() - interval '90 days', now() - interval '30 days', NULL
);

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"f7600000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
DO $cross_church_assertions$
DECLARE
  v_restore_error text;
  v_status_error text;
BEGIN
  IF NOT public.can_manage_department(
      'a7600000-0000-0000-0000-000000000001',
      'b7600000-0000-0000-0000-000000000001'
    ) THEN
    RAISE EXCEPTION 'FAIL: scoped administrator fixture cannot manage its department.';
  END IF;

  BEGIN
    PERFORM public.restore_person_department_affiliation(
      'd7600000-0000-0000-0000-000000000003',
      'a7600000-0000-0000-0000-000000000001',
      'b7600000-0000-0000-0000-000000000001',
      ARRAY['c7600000-0000-0000-0000-000000000001'::uuid]
    );
  EXCEPTION WHEN OTHERS THEN
    v_restore_error := SQLERRM;
  END;

  BEGIN
    PERFORM public.set_person_department_active_status(
      'd7600000-0000-0000-0000-000000000003',
      'a7600000-0000-0000-0000-000000000001',
      'b7600000-0000-0000-0000-000000000001',
      false
    );
  EXCEPTION WHEN OTHERS THEN
    v_status_error := SQLERRM;
  END;

  IF v_restore_error IS NULL OR v_restore_error NOT LIKE 'Person belongs to another church.%'
     OR v_status_error IS NULL OR v_status_error NOT LIKE 'Person belongs to another church.%' THEN
    RAISE EXCEPTION 'FAIL: cross-church lifecycle call was not rejected by current person scope.';
  END IF;
END
$cross_church_assertions$;
RESET ROLE;

CREATE TEMP TABLE status_before AS
SELECT id, person_id, group_id, role, starts_at, ends_at, legacy_member_directory_id
FROM public.memberships
WHERE id = 'e7600000-0000-0000-0000-000000000004';

SET LOCAL ROLE service_role;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-000000000760","role":"service_role"}',
  true
);
CREATE TEMP TABLE deactivate_return AS
SELECT *
FROM public.set_person_department_active_status(
  'd7600000-0000-0000-0000-000000000002',
  'a7600000-0000-0000-0000-000000000001',
  'b7600000-0000-0000-0000-000000000001',
  false
);
RESET ROLE;

DO $deactivate_assertions$
BEGIN
  IF (SELECT count(*) FROM deactivate_return) <> 0 THEN
    RAISE EXCEPTION 'FAIL: deactivation returned a non-existent active legacy ID.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM status_before b
    JOIN public.memberships m ON m.id = b.id
    WHERE m.person_id IS DISTINCT FROM b.person_id
       OR m.group_id IS DISTINCT FROM b.group_id
       OR m.role IS DISTINCT FROM b.role
       OR m.starts_at IS DISTINCT FROM b.starts_at
       OR m.legacy_member_directory_id IS DISTINCT FROM b.legacy_member_directory_id
       OR m.status IS DISTINCT FROM 'inactive'
       OR m.ends_at IS NULL
       OR m.archived_by_event_id IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: status deactivation did not close the canonical period safely.';
  END IF;
  IF to_regclass('public.member_directory') IS NOT NULL THEN
  IF EXISTS (
    SELECT 1
    FROM public.member_directory md
    WHERE md.person_id = 'd7600000-0000-0000-0000-000000000002'
  ) THEN
    RAISE EXCEPTION 'FAIL: canonical-only status path created a directory row.';
  END IF;
  END IF;
END
$deactivate_assertions$;

SET LOCAL ROLE service_role;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-000000000760","role":"service_role"}',
  true
);
CREATE TEMP TABLE activate_return AS
SELECT *
FROM public.set_person_department_active_status(
  'd7600000-0000-0000-0000-000000000002',
  'a7600000-0000-0000-0000-000000000001',
  'b7600000-0000-0000-0000-000000000001',
  true
);
RESET ROLE;

DO $activate_assertions$
DECLARE
  v_new_id uuid;
BEGIN
  IF (SELECT count(*) FROM activate_return) <> 0 THEN
    RAISE EXCEPTION 'FAIL: canonical-only activation returned an inferred legacy ID.';
  END IF;
  SELECT id
  INTO v_new_id
  FROM public.memberships
  WHERE person_id = 'd7600000-0000-0000-0000-000000000002'
    AND group_id = 'c7600000-0000-0000-0000-000000000001'
    AND status = 'active';
  IF v_new_id IS NULL OR v_new_id = 'e7600000-0000-0000-0000-000000000004' THEN
    RAISE EXCEPTION 'FAIL: activation reused the closed canonical membership ID.';
  END IF;
  IF (SELECT count(*)
      FROM public.memberships
      WHERE person_id = 'd7600000-0000-0000-0000-000000000002'
        AND group_id = 'c7600000-0000-0000-0000-000000000001'
        AND status = 'active') <> 1 THEN
    RAISE EXCEPTION 'FAIL: activation did not leave one active canonical period.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.memberships m
    JOIN status_before b ON b.id = m.id
    WHERE m.person_id IS DISTINCT FROM b.person_id
       OR m.group_id IS DISTINCT FROM b.group_id
       OR m.role IS DISTINCT FROM b.role
       OR m.starts_at IS DISTINCT FROM b.starts_at
       OR m.ends_at IS NULL
       OR m.status IS DISTINCT FROM 'inactive'
  ) THEN
    RAISE EXCEPTION 'FAIL: activation rewrote the closed canonical period.';
  END IF;
  RAISE NOTICE 'PASS: status wrapper closes and restores canonical-only memberships with a new period.';
END
$activate_assertions$;

ROLLBACK;
