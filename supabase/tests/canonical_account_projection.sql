-- Run after canonical_account_projection.sql on an isolated local clone.
-- All fixtures are synthetic and rolled back. No production or remote access.
\set ON_ERROR_STOP on

BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO authenticated, service_role;

-- The account/person guards remain the authority for identity validation. The
-- two projection functions must only touch active, same-church directories and
-- must leave group_members outside this account projection.
DO $function$
DECLARE
  v_profile_projection text;
  v_directory_projection text;
BEGIN
  IF to_regprocedure('public.guard_directory_account_person_link()') IS NULL THEN
    RAISE EXCEPTION 'FAIL: account/person guard was removed';
  END IF;

  v_profile_projection := pg_get_functiondef(
    'public.sync_profile_to_all_memberships()'::regprocedure
  );
  v_directory_projection := pg_get_functiondef(
    'public.sync_member_linkage_to_others()'::regprocedure
  );

  IF position('group_members' IN lower(v_profile_projection)) > 0
     OR position('group_members' IN lower(v_directory_projection)) > 0 THEN
    RAISE EXCEPTION 'FAIL: account projections still update group_members';
  END IF;
  IF position('is_active is not false' IN lower(v_profile_projection)) = 0
     OR position('is_active is not false' IN lower(v_directory_projection)) = 0 THEN
    RAISE EXCEPTION 'FAIL: account projections do not restrict to active directories';
  END IF;
  IF position('church_id = new.church_id' IN lower(v_profile_projection)) = 0
     OR position('church_id = new.church_id' IN lower(v_directory_projection)) = 0 THEN
    RAISE EXCEPTION 'FAIL: account projections do not restrict to the profile church';
  END IF;
  RAISE NOTICE 'PASS: account/person guard remains; projections are active and church scoped.';
END
$function$;

INSERT INTO public.churches(id, name)
VALUES
  ('b8100000-0000-0000-0000-000000000001', 'Synthetic projection church');

INSERT INTO public.departments(id, church_id, name, is_active)
VALUES
  ('b8200000-0000-0000-0000-000000000001',
   'b8100000-0000-0000-0000-000000000001',
   'Synthetic projection department', true);

INSERT INTO public.groups(id, church_id, department_id, name, is_active)
VALUES
  ('b8300000-0000-0000-0000-000000000001',
   'b8100000-0000-0000-0000-000000000001',
   'b8200000-0000-0000-0000-000000000001',
   'Projection active group A', true),
  ('b8300000-0000-0000-0000-000000000002',
   'b8100000-0000-0000-0000-000000000001',
   'b8200000-0000-0000-0000-000000000001',
   'Projection active group B', true),
  ('b8300000-0000-0000-0000-000000000003',
   'b8100000-0000-0000-0000-000000000001',
   'b8200000-0000-0000-0000-000000000001',
   'Projection ended group', false);

INSERT INTO public.people(id, church_id, display_name)
VALUES
  ('b8400000-0000-0000-0000-000000000001',
   'b8100000-0000-0000-0000-000000000001',
   'Synthetic projection person');

-- The local auth trigger creates the matching public.profiles row. Keep the
-- profile unassigned until the directory projections have been seeded.
INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('b8500000-0000-0000-0000-000000000001',
   'projection-account@example.invalid',
   '{"full_name":"Synthetic projection account"}');

-- Two current rows and one ended row for the same person. Different group names
-- satisfy the canonical assignment key while representing one person history.
INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, phone, group_name,
  role_in_group, profile_id, is_linked, is_active, joined_at, left_at
)
VALUES
  ('b8600000-0000-0000-0000-000000000001',
   'b8100000-0000-0000-0000-000000000001',
   'b8200000-0000-0000-0000-000000000001',
   'b8400000-0000-0000-0000-000000000001',
   'Synthetic active A', '01090000001', 'Projection active group A',
   'member', NULL, false, true,
   TIMESTAMPTZ '2026-01-04 00:00:00+09', NULL),
  ('b8600000-0000-0000-0000-000000000002',
   'b8100000-0000-0000-0000-000000000001',
   'b8200000-0000-0000-0000-000000000001',
   'b8400000-0000-0000-0000-000000000001',
   'Synthetic active B', '01090000002', 'Projection active group B',
   'member', NULL, false, true,
   TIMESTAMPTZ '2026-01-04 00:00:00+09', NULL),
  ('b8600000-0000-0000-0000-000000000003',
   'b8100000-0000-0000-0000-000000000001',
   'b8200000-0000-0000-0000-000000000001',
   'b8400000-0000-0000-0000-000000000001',
   'Synthetic ended', '01090000003', 'Projection ended group',
   'member', NULL, false, false,
   TIMESTAMPTZ '2025-01-05 00:00:00+09',
   TIMESTAMPTZ '2025-12-28 23:59:59+09');

-- A legacy group membership on the ended row is the regression sentinel. The
-- old account projection would rewrite its profile_id; the canonical one must
-- leave it alone. It also gives the membership trigger a valid historical row.
INSERT INTO public.group_members(
  id, group_id, member_directory_id, profile_id, role_in_group, is_active,
  joined_at
)
VALUES (
  'b8700000-0000-0000-0000-000000000001',
  'b8300000-0000-0000-0000-000000000003',
  'b8600000-0000-0000-0000-000000000003',
  NULL, 'member', false, TIMESTAMPTZ '2025-01-05 00:00:00+09'
);

-- Keep one explicit historical membership in the fixture so the identity and
-- period assertions are meaningful even when a local clone has no legacy
-- membership projection trigger enabled.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at
)
VALUES (
  'b8800000-0000-0000-0000-000000000001',
  'b8400000-0000-0000-0000-000000000001',
  'b8100000-0000-0000-0000-000000000001',
  'b8200000-0000-0000-0000-000000000001',
  'b8300000-0000-0000-0000-000000000003',
  'member', 'ended',
  TIMESTAMPTZ '2025-01-05 00:00:00+09',
  TIMESTAMPTZ '2025-12-28 23:59:59+09'
);

CREATE TEMP TABLE projection_ended_directory_before ON COMMIT DROP AS
SELECT id, profile_id, is_linked, full_name, phone, is_active, left_at
FROM public.member_directory
WHERE id = 'b8600000-0000-0000-0000-000000000003';

CREATE TEMP TABLE projection_ended_group_member_before ON COMMIT DROP AS
SELECT id, profile_id, is_active, group_id, member_directory_id
FROM public.group_members
WHERE id = 'b8700000-0000-0000-0000-000000000001';

CREATE TEMP TABLE projection_memberships_before ON COMMIT DROP AS
SELECT id, person_id, starts_at, ends_at
FROM public.memberships
WHERE person_id = 'b8400000-0000-0000-0000-000000000001';

-- Linking the account through its canonical person projects only the two
-- current same-church directory rows.
UPDATE public.profiles
SET church_id = 'b8100000-0000-0000-0000-000000000001',
    person_id = 'b8400000-0000-0000-0000-000000000001',
    full_name = 'Synthetic projection account refreshed',
    phone = '01090000009'
WHERE id = 'b8500000-0000-0000-0000-000000000001';

DO $function$
BEGIN
  IF (SELECT count(*) FROM public.member_directory
      WHERE person_id = 'b8400000-0000-0000-0000-000000000001'
        AND church_id = 'b8100000-0000-0000-0000-000000000001'
        AND is_active IS NOT FALSE
        AND profile_id = 'b8500000-0000-0000-0000-000000000001'
        AND is_linked = true) <> 2 THEN
    RAISE EXCEPTION 'FAIL: active directory rows were not linked to the account';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM projection_ended_directory_before before_row
    FULL JOIN public.member_directory after_row USING (id)
    WHERE after_row.id = 'b8600000-0000-0000-0000-000000000003'
      AND (after_row.profile_id IS DISTINCT FROM before_row.profile_id
        OR after_row.is_linked IS DISTINCT FROM before_row.is_linked
        OR after_row.full_name IS DISTINCT FROM before_row.full_name
        OR after_row.phone IS DISTINCT FROM before_row.phone
        OR after_row.is_active IS DISTINCT FROM before_row.is_active
        OR after_row.left_at IS DISTINCT FROM before_row.left_at)
  ) THEN
    RAISE EXCEPTION 'FAIL: ended directory row changed during account projection';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM projection_ended_group_member_before before_row
    FULL JOIN public.group_members after_row USING (id)
    WHERE after_row.id = 'b8700000-0000-0000-0000-000000000001'
      AND (after_row.profile_id IS DISTINCT FROM before_row.profile_id
        OR after_row.is_active IS DISTINCT FROM before_row.is_active
        OR after_row.group_id IS DISTINCT FROM before_row.group_id
        OR after_row.member_directory_id IS DISTINCT FROM before_row.member_directory_id)
  ) THEN
    RAISE EXCEPTION 'FAIL: ended group membership changed during account projection';
  END IF;

  IF (SELECT count(*) FROM projection_memberships_before)
      <> (SELECT count(*) FROM public.memberships
          WHERE person_id = 'b8400000-0000-0000-0000-000000000001')
     OR EXISTS (
       SELECT 1
       FROM projection_memberships_before before_row
       LEFT JOIN public.memberships after_row USING (id)
       WHERE after_row.id IS NULL
          OR after_row.person_id IS DISTINCT FROM before_row.person_id
          OR after_row.starts_at IS DISTINCT FROM before_row.starts_at
          OR after_row.ends_at IS DISTINCT FROM before_row.ends_at
     ) THEN
    RAISE EXCEPTION 'FAIL: membership person or period changed during account projection';
  END IF;

  RAISE NOTICE 'PASS: profile link reaches active directories; ended directory/group rows and membership periods stay unchanged.';
END
$function$;

-- Flush the deferred account/person checks from fixture setup before changing
-- trigger state. PostgreSQL rejects ALTER TABLE while trigger events remain
-- pending for the relation.
SET CONSTRAINTS ALL IMMEDIATE;

-- Exercise the member_directory -> other directories trigger itself. Broad
-- legacy projection triggers are paused only inside this rollback-only test so
-- they cannot mask the candidate's active-row scope. Record only triggers that
-- were enabled so a pre-existing disabled trigger is left unchanged.
CREATE TEMP TABLE projection_disabled_triggers(name text PRIMARY KEY)
ON COMMIT DROP;

DO $function$
DECLARE
  v_trigger text;
BEGIN
  FOR v_trigger IN
    SELECT tgname
    FROM pg_trigger
    WHERE tgrelid = 'public.member_directory'::regclass
      AND NOT tgisinternal
      AND tgname IN ('on_member_data_update', 'phase2_member_directory_sync')
      AND tgenabled <> 'D'
  LOOP
    EXECUTE format('ALTER TABLE public.member_directory DISABLE TRIGGER %I', v_trigger);
    INSERT INTO projection_disabled_triggers(name) VALUES (v_trigger);
  END LOOP;
END
$function$;

UPDATE public.member_directory
SET profile_id = NULL, is_linked = false
WHERE id = 'b8600000-0000-0000-0000-000000000002';

UPDATE public.member_directory
SET profile_id = 'b8500000-0000-0000-0000-000000000001', is_linked = true
WHERE id = 'b8600000-0000-0000-0000-000000000002';

DO $function$
DECLARE
  v_trigger text;
BEGIN
  FOR v_trigger IN SELECT name FROM projection_disabled_triggers LOOP
    EXECUTE format('ALTER TABLE public.member_directory ENABLE TRIGGER %I', v_trigger);
  END LOOP;
END
$function$;

DO $function$
BEGIN
  IF (SELECT count(*) FROM public.member_directory
      WHERE person_id = 'b8400000-0000-0000-0000-000000000001'
        AND church_id = 'b8100000-0000-0000-0000-000000000001'
        AND is_active IS NOT FALSE
        AND profile_id = 'b8500000-0000-0000-0000-000000000001') <> 2 THEN
    RAISE EXCEPTION 'FAIL: direct active directory link did not reach the active same-church rows';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM projection_ended_directory_before before_row
    JOIN public.member_directory after_row USING (id)
    WHERE after_row.profile_id IS DISTINCT FROM before_row.profile_id
       OR after_row.is_linked IS DISTINCT FROM before_row.is_linked
       OR after_row.full_name IS DISTINCT FROM before_row.full_name
       OR after_row.phone IS DISTINCT FROM before_row.phone
       OR after_row.is_active IS DISTINCT FROM before_row.is_active
       OR after_row.left_at IS DISTINCT FROM before_row.left_at
  ) THEN
    RAISE EXCEPTION 'FAIL: ended directory row changed during direct account projection';
  END IF;

  IF (SELECT count(*) FROM projection_memberships_before)
      <> (SELECT count(*) FROM public.memberships
          WHERE person_id = 'b8400000-0000-0000-0000-000000000001')
     OR EXISTS (
       SELECT 1
       FROM projection_memberships_before before_row
       LEFT JOIN public.memberships after_row USING (id)
       WHERE after_row.id IS NULL
          OR after_row.person_id IS DISTINCT FROM before_row.person_id
          OR after_row.starts_at IS DISTINCT FROM before_row.starts_at
          OR after_row.ends_at IS DISTINCT FROM before_row.ends_at
     ) THEN
    RAISE EXCEPTION 'FAIL: direct account projection changed membership person or period';
  END IF;

  RAISE NOTICE 'PASS: direct directory link propagates only to active same-church rows.';
END
$function$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
