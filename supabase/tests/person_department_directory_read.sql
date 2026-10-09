-- Synthetic, rollback-only verification for
-- supabase/candidates/person_department_directory_read.sql.
--
-- Run only after the candidate and the canonical RLS policies have been
-- installed in an isolated local clone.  This test intentionally exercises
-- the view/RPC as authenticated users; it never changes a production or
-- hosted database and rolls back every fixture.
\set ON_ERROR_STOP on

BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
SET CONSTRAINTS ALL DEFERRED;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

DO $shape$
DECLARE
  v_is_security_invoker boolean;
  v_is_security_definer boolean;
  v_volatility "char";
BEGIN
  IF to_regclass('public.person_department_directory_read') IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical directory read view is missing';
  END IF;

  SELECT
    coalesce(array_to_string(c.reloptions, ','), '')
      LIKE '%security_invoker=true%'
  INTO v_is_security_invoker
  FROM pg_class AS c
  JOIN pg_namespace AS n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname = 'person_department_directory_read'
    AND c.relkind = 'v';
  IF coalesce(v_is_security_invoker, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL: directory read view does not use security_invoker';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM (VALUES
      ('membership_id'),
      ('legacy_member_directory_id'),
      ('person_id'),
      ('church_id'),
      ('department_id'),
      ('department_name'),
      ('group_id'),
      ('group_name'),
      ('profile_id'),
      ('display_name'),
      ('full_name'),
      ('phone'),
      ('normalized_phone'),
      ('role'),
      ('role_in_group'),
      ('status'),
      ('membership_state'),
      ('is_current'),
      ('is_dormant'),
      ('is_ended'),
      ('is_scheduled'),
      ('is_active'),
      ('starts_at'),
      ('ends_at'),
      ('joined_at'),
      ('left_at'),
      ('created_at'),
      ('updated_at'),
      ('detail_created_at'),
      ('family_name'),
      ('spouse_name'),
      ('children_info'),
      ('notes'),
      ('birth_date'),
      ('wedding_anniversary'),
      ('avatar_url'),
      ('is_linked')
    ) AS required(column_name)
    WHERE NOT EXISTS (
      SELECT 1
      FROM information_schema.columns AS c
      WHERE c.table_schema = 'public'
        AND c.table_name = 'person_department_directory_read'
        AND c.column_name = required.column_name
    )
  ) THEN
    RAISE EXCEPTION 'FAIL: directory read view contract is missing a required column';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'person_department_directory_read'
      AND column_name = 'id'
  ) THEN
    RAISE EXCEPTION 'FAIL: directory read contract exposes ambiguous bare id';
  END IF;

  IF to_regprocedure(
       'public.get_person_department_directory(uuid,uuid,uuid,uuid,text,boolean)'
     ) IS NULL THEN
    RAISE EXCEPTION 'FAIL: explicit canonical directory read RPC is missing';
  END IF;

  SELECT p.prosecdef, p.provolatile
  INTO v_is_security_definer, v_volatility
  FROM pg_proc AS p
  WHERE p.oid = to_regprocedure(
    'public.get_person_department_directory(uuid,uuid,uuid,uuid,text,boolean)'
  );
  IF v_is_security_definer IS TRUE OR v_volatility IS DISTINCT FROM 's' THEN
    RAISE EXCEPTION 'FAIL: directory read RPC must be stable and invoker security';
  END IF;

  IF has_table_privilege(
       'anon', 'public.person_department_directory_read', 'SELECT'
     )
     OR NOT has_table_privilege(
       'authenticated', 'public.person_department_directory_read', 'SELECT'
     ) THEN
    RAISE EXCEPTION 'FAIL: directory read view grants are not read-only client scoped';
  END IF;

  IF has_function_privilege(
       'anon',
       'public.get_person_department_directory(uuid,uuid,uuid,uuid,text,boolean)',
       'EXECUTE'
     )
     OR NOT has_function_privilege(
       'authenticated',
       'public.get_person_department_directory(uuid,uuid,uuid,uuid,text,boolean)',
       'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'FAIL: directory read RPC grants are not read-only client scoped';
  END IF;

  RAISE NOTICE 'PASS: directory read view/RPC shape, invoker security, IDs, and grants';
END
$shape$;

-- Fixture IDs are isolated from the other synthetic tests.  The view is
-- intentionally tested without any member_directory rows: canonical data is
-- sufficient, and a missing legacy pointer must not hide a membership.
INSERT INTO public.churches (id, name) VALUES
  ('fdb10000-0000-0000-0000-000000000001', 'Synthetic directory read church A'),
  ('fdb10000-0000-0000-0000-000000000002', 'Synthetic directory read church B');

INSERT INTO public.departments (id, church_id, name, is_active, ended_at) VALUES
  ('fdb20000-0000-0000-0000-000000000001', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read department A', true, NULL),
  ('fdb20000-0000-0000-0000-000000000002', 'fdb10000-0000-0000-0000-000000000002', 'Synthetic read department B', true, NULL);

INSERT INTO public.groups (
  id, church_id, department_id, name, is_active, active_from, ended_at
) VALUES
  ('fdb30000-0000-0000-0000-000000000001', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'Synthetic read group current', true, (now() AT TIME ZONE 'Asia/Seoul')::date - 30, NULL),
  ('fdb30000-0000-0000-0000-000000000002', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'Synthetic read group second', true, (now() AT TIME ZONE 'Asia/Seoul')::date - 30, NULL),
  ('fdb30000-0000-0000-0000-000000000003', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'Synthetic read group dormant', false, (now() AT TIME ZONE 'Asia/Seoul')::date - 30, NULL),
  ('fdb30000-0000-0000-0000-000000000004', 'fdb10000-0000-0000-0000-000000000002', 'fdb20000-0000-0000-0000-000000000002', 'Synthetic read group other church', true, (now() AT TIME ZONE 'Asia/Seoul')::date - 30, NULL);

INSERT INTO public.people (id, church_id, display_name) VALUES
  ('fdb40000-0000-0000-0000-000000000001', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read current'),
  ('fdb40000-0000-0000-0000-000000000002', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read scheduled'),
  ('fdb40000-0000-0000-0000-000000000003', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read dormant group'),
  ('fdb40000-0000-0000-0000-000000000004', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read ended'),
  ('fdb40000-0000-0000-0000-000000000005', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read multiple groups'),
  ('fdb40000-0000-0000-0000-000000000006', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read ordinary viewer'),
  ('fdb40000-0000-0000-0000-000000000007', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read peer detail'),
  ('fdb40000-0000-0000-0000-000000000008', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read graduated self'),
  ('fdb40000-0000-0000-0000-000000000009', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read cancelled future'),
  ('fdb40000-0000-0000-0000-00000000000a', 'fdb10000-0000-0000-0000-000000000001', 'Synthetic read ended future'),
  ('fdb40000-0000-0000-0000-00000000000b', 'fdb10000-0000-0000-0000-000000000002', 'Synthetic read other church');

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('fdb50000-0000-0000-0000-000000000001', 'directory-read-admin@example.invalid', '{"full_name":"Synthetic read admin"}'),
  ('fdb50000-0000-0000-0000-000000000002', 'directory-read-member@example.invalid', '{"full_name":"Synthetic read ordinary viewer"}'),
  ('fdb50000-0000-0000-0000-000000000003', 'directory-read-graduate@example.invalid', '{"full_name":"Synthetic read graduated self"}');

UPDATE public.profiles
SET church_id = 'fdb10000-0000-0000-0000-000000000001',
    department_id = 'fdb20000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_onboarding_complete = true
WHERE id = 'fdb50000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF to_regclass('public.account_admin_scopes') IS NOT NULL THEN
  INSERT INTO public.account_admin_scopes(account_id,church_id,department_id,scope_role)
  VALUES ('fdb50000-0000-0000-0000-000000000001','fdb10000-0000-0000-0000-000000000001','fdb20000-0000-0000-0000-000000000001','department_pastor');
 END IF;
END $$;


UPDATE public.profiles
SET church_id = 'fdb10000-0000-0000-0000-000000000001',
    department_id = 'fdb20000-0000-0000-0000-000000000001',
    person_id = 'fdb40000-0000-0000-0000-000000000006',
    role = 'member',
    is_onboarding_complete = true
WHERE id = 'fdb50000-0000-0000-0000-000000000002';

UPDATE public.profiles
SET church_id = 'fdb10000-0000-0000-0000-000000000001',
    department_id = NULL,
    person_id = 'fdb40000-0000-0000-0000-000000000008',
    role = 'member',
    is_onboarding_complete = true
WHERE id = 'fdb50000-0000-0000-0000-000000000003';

UPDATE public.people
SET primary_profile_id = 'fdb50000-0000-0000-0000-000000000002'
WHERE id = 'fdb40000-0000-0000-0000-000000000006';
UPDATE public.people
SET primary_profile_id = 'fdb50000-0000-0000-0000-000000000003'
WHERE id = 'fdb40000-0000-0000-0000-000000000008';

INSERT INTO public.memberships (
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
) VALUES
  ('fdb60000-0000-0000-0000-000000000001', 'fdb40000-0000-0000-0000-000000000001', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'active', now() - interval '1 day', NULL, NULL),
  ('fdb60000-0000-0000-0000-000000000002', 'fdb40000-0000-0000-0000-000000000002', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'active', now() + interval '30 days', now() + interval '60 days', NULL),
  ('fdb60000-0000-0000-0000-000000000003', 'fdb40000-0000-0000-0000-000000000003', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000003', 'member', 'active', now() - interval '1 day', NULL, NULL),
  ('fdb60000-0000-0000-0000-000000000004', 'fdb40000-0000-0000-0000-000000000004', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'ended', now() - interval '60 days', now() - interval '1 day', NULL),
  ('fdb60000-0000-0000-0000-000000000005', 'fdb40000-0000-0000-0000-000000000005', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'active', now() - interval '1 day', NULL, NULL),
  ('fdb60000-0000-0000-0000-000000000006', 'fdb40000-0000-0000-0000-000000000005', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000002', 'member', 'active', now() - interval '1 day', NULL, NULL),
  ('fdb60000-0000-0000-0000-000000000007', 'fdb40000-0000-0000-0000-000000000006', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'active', now() - interval '1 day', NULL, NULL),
  ('fdb60000-0000-0000-0000-000000000008', 'fdb40000-0000-0000-0000-000000000007', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'active', now() - interval '1 day', NULL, NULL),
  ('fdb60000-0000-0000-0000-000000000009', 'fdb40000-0000-0000-0000-000000000008', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'ended', now() - interval '180 days', now() - interval '120 days', NULL),
  ('fdb60000-0000-0000-0000-00000000000a', 'fdb40000-0000-0000-0000-000000000009', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'inactive', now() + interval '30 days', now() + interval '60 days', NULL),
  ('fdb60000-0000-0000-0000-00000000000b', 'fdb40000-0000-0000-0000-00000000000a', 'fdb10000-0000-0000-0000-000000000001', 'fdb20000-0000-0000-0000-000000000001', 'fdb30000-0000-0000-0000-000000000001', 'member', 'ended', now() + interval '30 days', now() + interval '60 days', NULL),
  ('fdb60000-0000-0000-0000-00000000000c', 'fdb40000-0000-0000-0000-00000000000b', 'fdb10000-0000-0000-0000-000000000002', 'fdb20000-0000-0000-0000-000000000002', 'fdb30000-0000-0000-0000-000000000004', 'member', 'active', now() - interval '1 day', NULL, NULL);

INSERT INTO public.person_department_details (
  person_id, department_id, family_name, notes
) VALUES
  ('fdb40000-0000-0000-0000-000000000006', 'fdb20000-0000-0000-0000-000000000001', 'Synthetic own family', 'Synthetic own detail'),
  ('fdb40000-0000-0000-0000-000000000007', 'fdb20000-0000-0000-0000-000000000001', 'Synthetic peer family', 'Synthetic peer private detail');

SET CONSTRAINTS ALL IMMEDIATE;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- Approved administrator A can see every canonical row in church A, including
-- ended/graduated rows and the private department detail permitted to admins.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"fdb50000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $admin$
DECLARE
  v_total integer;
  v_state text;
  v_count integer;
  v_notes text;
BEGIN
  SELECT count(*) INTO v_total
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL, NULL, NULL, true
  );
  IF v_total <> 11 THEN
    RAISE EXCEPTION 'FAIL: approved admin lost canonical rows or exposed another church (% rows)', v_total;
  END IF;

  SELECT count(*) INTO v_count
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL, NULL, 'current', true
  );
  IF v_count <> 5 THEN
    RAISE EXCEPTION 'FAIL: current state count is incorrect (%)', v_count;
  END IF;
  SELECT count(*) INTO v_count
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL, NULL, 'scheduled', true
  );
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: scheduled state count is incorrect (%)', v_count;
  END IF;
  SELECT count(*) INTO v_count
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL, NULL, 'dormant', true
  );
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'FAIL: dormant state count is incorrect (%)', v_count;
  END IF;
  SELECT count(*) INTO v_count
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL, NULL, 'ended', true
  );
  IF v_count <> 3 THEN
    RAISE EXCEPTION 'FAIL: ended state count is incorrect (%)', v_count;
  END IF;

  SELECT count(*) INTO v_count
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL, NULL, NULL, false
  );
  IF v_count <> 8 THEN
    RAISE EXCEPTION 'FAIL: include_ended=false did not remove only ended rows (%)', v_count;
  END IF;

  SELECT membership_state INTO v_state
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-000000000002', NULL, true
  );
  IF v_state IS DISTINCT FROM 'scheduled' THEN
    RAISE EXCEPTION 'FAIL: active future membership was not scheduled (%)', v_state;
  END IF;

  SELECT membership_state INTO v_state
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-000000000009', NULL, true
  );
  IF v_state IS DISTINCT FROM 'dormant' THEN
    RAISE EXCEPTION 'FAIL: inactive future membership was incorrectly scheduled (%)', v_state;
  END IF;

  SELECT membership_state INTO v_state
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-00000000000a', NULL, true
  );
  IF v_state IS DISTINCT FROM 'ended' THEN
    RAISE EXCEPTION 'FAIL: ended future membership was incorrectly scheduled (%)', v_state;
  END IF;

  SELECT count(*), count(DISTINCT membership_id)
  INTO v_total, v_count
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-000000000005', NULL, true
  );
  IF v_total <> 2 OR v_count <> 2 THEN
    RAISE EXCEPTION 'FAIL: multi-group person was deduplicated or IDs collided (%/% rows)', v_total, v_count;
  END IF;

  SELECT notes INTO v_notes
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-000000000007', NULL, true
  );
  IF v_notes IS DISTINCT FROM 'Synthetic peer private detail' THEN
    RAISE EXCEPTION 'FAIL: approved admin cannot read permitted department detail';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.get_person_department_directory(
      'fdb10000-0000-0000-0000-000000000001', NULL, NULL, NULL, NULL, true
    )
    WHERE church_id <> 'fdb10000-0000-0000-0000-000000000001'
       OR membership_id = legacy_member_directory_id
  ) THEN
    RAISE EXCEPTION 'FAIL: church scope or canonical/legacy ID separation is broken';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.people
    WHERE church_id = 'fdb10000-0000-0000-0000-000000000002'
  ) OR EXISTS (
    SELECT 1
    FROM public.memberships
    WHERE church_id = 'fdb10000-0000-0000-0000-000000000002'
  ) THEN
    RAISE EXCEPTION 'FAIL: approved administrator RLS exposed another church source rows';
  END IF;

  RAISE NOTICE 'PASS: admin sees current/scheduled/dormant/ended history and distinct multi-group memberships';
END
$admin$;

-- The ordinary member owns one detail row.  A peer's row may be visible via
-- the existing people/memberships read policies, but the detail RLS must still
-- prevent the peer's notes from crossing the view join.
SELECT set_config('request.jwt.claims', '{"sub":"fdb50000-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $member$
DECLARE
  v_notes text;
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'fdb40000-0000-0000-0000-000000000007'
  ) THEN
    RAISE EXCEPTION 'FAIL: ordinary member can read peer person_department_details directly';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.get_person_department_directory(
      'fdb10000-0000-0000-0000-000000000001', NULL, NULL, NULL, NULL, true
    )
    WHERE person_id = 'fdb40000-0000-0000-0000-000000000007'
      AND notes IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: ordinary member received peer private notes through directory view';
  END IF;

  SELECT notes INTO v_notes
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-000000000006', NULL, true
  );
  IF v_notes IS DISTINCT FROM 'Synthetic own detail' THEN
    RAISE EXCEPTION 'FAIL: ordinary member lost own department detail';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.get_person_department_directory(
      'fdb10000-0000-0000-0000-000000000002', NULL, NULL, NULL, NULL, true
    )
  ) THEN
    RAISE EXCEPTION 'FAIL: ordinary member crossed into another church';
  END IF;

  RAISE NOTICE 'PASS: detail RLS blocks peer notes while preserving own detail and church isolation';
END
$member$;

-- A verified person with no current membership must retain the ended
-- graduation period through the own-history membership/people policies.
SELECT set_config('request.jwt.claims', '{"sub":"fdb50000-0000-0000-0000-000000000003","role":"authenticated"}', true);
DO $graduate$
DECLARE
  v_ended_count integer;
  v_current_count integer;
  v_state text;
BEGIN
  SELECT count(*) INTO v_current_count
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-000000000008', 'current', true
  );
  SELECT count(*) INTO v_ended_count
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-000000000008', 'ended', true
  );
  IF v_current_count <> 0 OR v_ended_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: graduated self lost ended history or gained a current membership (%/%)', v_current_count, v_ended_count;
  END IF;

  SELECT membership_state INTO v_state
  FROM public.get_person_department_directory(
    'fdb10000-0000-0000-0000-000000000001', NULL, NULL,
    'fdb40000-0000-0000-0000-000000000008', NULL, true
  );
  IF v_state IS DISTINCT FROM 'ended' THEN
    RAISE EXCEPTION 'FAIL: graduated self history state is not ended (%)', v_state;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.get_person_department_directory(
      'fdb10000-0000-0000-0000-000000000002', NULL, NULL, NULL, NULL, true
    )
  ) THEN
    RAISE EXCEPTION 'FAIL: graduated self crossed into another church';
  END IF;

  RAISE NOTICE 'PASS: person with no current membership retains own graduation history only';
END
$graduate$;

RESET ROLE;
ROLLBACK;
