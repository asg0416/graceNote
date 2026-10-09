-- Synthetic, rollback-only regression for
-- supabase/candidates/canonical_people_read_scope.sql.
--
-- Run after department_transfers.sql and canonical_people_read_scope.sql on an
-- isolated local clone.  A transfer batch is intentionally retained as the
-- old church's audit context while people.church_id points at the destination.
-- The old administrator must not regain the moved person's current row from
-- that batch; an administrator who is the person's own linked account keeps
-- the explicit self exception.  No hosted/production database is used.
\set ON_ERROR_STOP on

BEGIN;
SET CONSTRAINTS ALL DEFERRED;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

DO $shape$
DECLARE
  v_policy text;
BEGIN
  SELECT pg_get_expr(pol.polqual, pol.polrelid)
  INTO v_policy
  FROM pg_policy AS pol
  JOIN pg_class AS rel ON rel.oid = pol.polrelid
  JOIN pg_namespace AS ns ON ns.oid = rel.relnamespace
  WHERE ns.nspname = 'public'
    AND rel.relname = 'people'
    AND pol.polname = 'people_department_transfer_read';

  IF v_policy IS NULL
     OR replace(lower(v_policy), '"', '') !~ 'people\.church_id'
     OR replace(lower(v_policy), '"', '') !~ 't\.church_id' THEN
    RAISE EXCEPTION 'FAIL: transfer people read policy does not bind current people church to transfer church';
  END IF;

  RAISE NOTICE 'PASS: transfer people read policy has destination church binding';
END
$shape$;

INSERT INTO public.churches (id, name) VALUES
  ('e1c10000-0000-0000-0000-000000000001', 'Synthetic people scope source church'),
  ('e1c10000-0000-0000-0000-000000000002', 'Synthetic people scope destination church');

INSERT INTO public.departments (id, church_id, name, is_active, ended_at) VALUES
  ('e1c20000-0000-0000-0000-000000000001', 'e1c10000-0000-0000-0000-000000000001', 'Synthetic people scope source department', true, NULL),
  ('e1c20000-0000-0000-0000-000000000002', 'e1c10000-0000-0000-0000-000000000002', 'Synthetic people scope destination department', true, NULL);

-- Both people currently belong to church B.  Their source graduation batch
-- remains in church A and is the only old-church connection in this fixture.
INSERT INTO public.people (
  id, church_id, display_name, normalized_phone
) VALUES
  ('e1c30000-0000-0000-0000-000000000001', 'e1c10000-0000-0000-0000-000000000002', 'Synthetic scope self admin', '010-9999-0001'),
  ('e1c30000-0000-0000-0000-000000000002', 'e1c10000-0000-0000-0000-000000000002', 'Synthetic scope moved person', '010-9999-0002');

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('e1c40000-0000-0000-0000-000000000001', 'people-scope-source-admin@example.invalid', '{"full_name":"Synthetic scope source admin"}'),
  ('e1c40000-0000-0000-0000-000000000002', 'people-scope-destination-admin@example.invalid', '{"full_name":"Synthetic scope destination admin"}');

UPDATE public.profiles
SET church_id = 'e1c10000-0000-0000-0000-000000000001',
    department_id = 'e1c20000-0000-0000-0000-000000000001',
    person_id = 'e1c30000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_onboarding_complete = true
WHERE id = 'e1c40000-0000-0000-0000-000000000001';

UPDATE public.profiles
SET church_id = 'e1c10000-0000-0000-0000-000000000002',
    department_id = 'e1c20000-0000-0000-0000-000000000002',
    role = 'admin',
    admin_status = 'approved',
    is_onboarding_complete = true
WHERE id = 'e1c40000-0000-0000-0000-000000000002';

UPDATE public.people
SET primary_profile_id = 'e1c40000-0000-0000-0000-000000000001'
WHERE id = 'e1c30000-0000-0000-0000-000000000001';

-- The legacy profile sync trigger may project the source administrator's
-- profile church onto people while the account is linked.  This fixture models
-- the post-transfer canonical state explicitly after all profile triggers:
-- both person rows remain in destination church B, while the source profile
-- and graduation batch retain church A as historical context.
UPDATE public.people
SET church_id = 'e1c10000-0000-0000-0000-000000000002'
WHERE id IN (
  'e1c30000-0000-0000-0000-000000000001',
  'e1c30000-0000-0000-0000-000000000002'
);

INSERT INTO public.memberships (
  id, person_id, church_id, department_id, role, status, starts_at, ends_at
) VALUES
  ('e1c50000-0000-0000-0000-000000000001', 'e1c30000-0000-0000-0000-000000000001', 'e1c10000-0000-0000-0000-000000000001', 'e1c20000-0000-0000-0000-000000000001', 'member', 'ended', now() - interval '365 days', now() - interval '30 days'),
  ('e1c50000-0000-0000-0000-000000000002', 'e1c30000-0000-0000-0000-000000000002', 'e1c10000-0000-0000-0000-000000000001', 'e1c20000-0000-0000-0000-000000000001', 'member', 'ended', now() - interval '365 days', now() - interval '30 days'),
  ('e1c50000-0000-0000-0000-000000000003', 'e1c30000-0000-0000-0000-000000000001', 'e1c10000-0000-0000-0000-000000000002', 'e1c20000-0000-0000-0000-000000000002', 'member', 'active', now() - interval '1 day', NULL),
  ('e1c50000-0000-0000-0000-000000000004', 'e1c30000-0000-0000-0000-000000000002', 'e1c10000-0000-0000-0000-000000000002', 'e1c20000-0000-0000-0000-000000000002', 'member', 'active', now() - interval '1 day', NULL);

INSERT INTO public.department_transfers (
  id, church_id, source_department_id, graduation_year, status,
  created_by, handoff_by, handoff_at, metadata
) VALUES (
  'e1c60000-0000-0000-0000-000000000001',
  'e1c10000-0000-0000-0000-000000000001',
  'e1c20000-0000-0000-0000-000000000001',
  2026,
  'completed',
  'e1c40000-0000-0000-0000-000000000001',
  'e1c40000-0000-0000-0000-000000000001',
  now(),
  '{"source":"synthetic people scope regression"}'::jsonb
);

INSERT INTO public.department_transfer_members (
  id, transfer_id, person_id, status, destination_department_id,
  accepted_by, accepted_at, metadata
) VALUES
  (
    'e1c70000-0000-0000-0000-000000000001',
    'e1c60000-0000-0000-0000-000000000001',
    'e1c30000-0000-0000-0000-000000000001',
    'accepted',
    'e1c20000-0000-0000-0000-000000000002',
    'e1c40000-0000-0000-0000-000000000001',
    now(),
    '{}'::jsonb
  ),
  (
    'e1c70000-0000-0000-0000-000000000002',
    'e1c60000-0000-0000-0000-000000000001',
    'e1c30000-0000-0000-0000-000000000002',
    'accepted',
    'e1c20000-0000-0000-0000-000000000002',
    'e1c40000-0000-0000-0000-000000000001',
    now(),
    '{}'::jsonb
  );

DO $fixture_state$
DECLARE
  v_destination_count integer;
BEGIN
  SELECT count(*)
  INTO v_destination_count
  FROM public.people
  WHERE id IN (
    'e1c30000-0000-0000-0000-000000000001',
    'e1c30000-0000-0000-0000-000000000002'
  )
    AND church_id = 'e1c10000-0000-0000-0000-000000000002';

  IF v_destination_count <> 2 THEN
    RAISE EXCEPTION 'FAIL: post-trigger fixture people are not both in destination church';
  END IF;

  RAISE NOTICE 'PASS: post-trigger fixture keeps both people in destination church';
END
$fixture_state$;

SET CONSTRAINTS ALL IMMEDIATE;
SET LOCAL ROLE authenticated;

-- The source administrator is authorized for the old transfer batch, but the
-- moved person's current people row belongs to church B.  Only the explicit
-- self-linked account remains visible.
SELECT set_config('request.jwt.claims', '{"sub":"e1c40000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $source_admin$
DECLARE
  v_visible integer;
BEGIN
  SELECT count(*) INTO v_visible
  FROM public.people
  WHERE id = 'e1c30000-0000-0000-0000-000000000002';
  IF v_visible <> 0 THEN
    RAISE EXCEPTION 'FAIL: source-church admin can read moved person current row';
  END IF;

  SELECT count(*) INTO v_visible
  FROM public.people
  WHERE normalized_phone = '010-9999-0002';
  IF v_visible <> 0 THEN
    RAISE EXCEPTION 'FAIL: source-church admin can find moved person by current phone';
  END IF;

  SELECT count(*) INTO v_visible
  FROM public.people
  WHERE id = 'e1c30000-0000-0000-0000-000000000001';
  IF v_visible <> 1 THEN
    RAISE EXCEPTION 'FAIL: approved admin lost explicit self person visibility';
  END IF;

  RAISE NOTICE 'PASS: source admin cannot read moved current person/phone, but self exception remains';
END
$source_admin$;

-- The destination administrator can read the current person in the
-- destination church.  The old transfer batch does not narrow valid current
-- visibility for the destination.
SELECT set_config('request.jwt.claims', '{"sub":"e1c40000-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $destination_admin$
DECLARE
  v_visible integer;
BEGIN
  SELECT count(*) INTO v_visible
  FROM public.people
  WHERE id = 'e1c30000-0000-0000-0000-000000000002'
    AND normalized_phone = '010-9999-0002';
  IF v_visible <> 1 THEN
    RAISE EXCEPTION 'FAIL: destination admin cannot read current moved person';
  END IF;

  SELECT count(*) INTO v_visible
  FROM public.people
  WHERE church_id = 'e1c10000-0000-0000-0000-000000000001';
  IF v_visible <> 0 THEN
    RAISE EXCEPTION 'FAIL: destination admin can read source-church people cache';
  END IF;

  RAISE NOTICE 'PASS: destination admin sees current person only in destination church';
END
$destination_admin$;

RESET ROLE;
ROLLBACK;
