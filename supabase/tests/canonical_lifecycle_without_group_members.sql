-- Run only after canonical_lifecycle_without_group_members.sql on an isolated local clone.
-- All fixtures are synthetic and rolled back; no source data is printed.
\set ON_ERROR_STOP on

BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO authenticated;

-- The body must have no dependency on the retired group-member/profile mirrors.
DO $function$
DECLARE
  v_signature regprocedure;
  v_definition text;
BEGIN
  FOREACH v_signature IN ARRAY ARRAY[
    'public.handle_group_soft_end()'::regprocedure,
    'public.restore_person_department_affiliation(uuid,uuid,uuid,uuid[])'::regprocedure,
    'public.set_person_department_active_status(uuid,uuid,uuid,boolean)'::regprocedure
  ] LOOP
    v_definition := pg_get_functiondef(v_signature);
    IF v_definition ~* '\m(group_members|legacy_group_member_id|member_profiles)\M' THEN
      RAISE EXCEPTION 'FAIL: % still contains a retired mirror reference.', v_signature;
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS: lifecycle function bodies use canonical membership/person data only.';
END
$function$;

INSERT INTO public.churches(id, name)
VALUES ('a7300000-0000-0000-0000-000000000001', 'Synthetic lifecycle church');
INSERT INTO public.departments(id, church_id, name)
VALUES ('b7300000-0000-0000-0000-000000000001', 'a7300000-0000-0000-0000-000000000001', 'Synthetic lifecycle department');
INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES (
  'c7300000-0000-0000-0000-000000000001',
  'canonical-lifecycle-admin@example.invalid',
  '{"full_name":"Synthetic lifecycle admin"}'
);
UPDATE public.profiles
SET church_id = 'a7300000-0000-0000-0000-000000000001',
    department_id = 'b7300000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_onboarding_complete = true
WHERE id = 'c7300000-0000-0000-0000-000000000001';

-- The current authority helper consumes explicit administrator scopes.  Keep
-- the fixture's intended approved department administrator role explicit.
INSERT INTO public.account_admin_scopes(account_id, church_id, department_id, scope_role)
VALUES (
  'c7300000-0000-0000-0000-000000000001',
  'a7300000-0000-0000-0000-000000000001',
  'b7300000-0000-0000-0000-000000000001',
  'department_pastor'
);

INSERT INTO public.people(id, church_id, display_name)
VALUES
  ('d7300000-0000-0000-0000-000000000001', 'a7300000-0000-0000-0000-000000000001', 'Synthetic soft-end person'),
  ('d7300000-0000-0000-0000-000000000002', 'a7300000-0000-0000-0000-000000000001', 'Synthetic archive person'),
  ('d7300000-0000-0000-0000-000000000003', 'a7300000-0000-0000-0000-000000000001', 'Synthetic future soft-end person');
INSERT INTO public.groups(id, church_id, department_id, name, is_active)
VALUES
  ('e7300000-0000-0000-0000-000000000001', 'a7300000-0000-0000-0000-000000000001', 'b7300000-0000-0000-0000-000000000001', 'Synthetic soft-end group', true),
  ('e7300000-0000-0000-0000-000000000002', 'a7300000-0000-0000-0000-000000000001', 'b7300000-0000-0000-0000-000000000001', 'Synthetic archive group', true),
  ('e7300000-0000-0000-0000-000000000003', 'a7300000-0000-0000-0000-000000000001', 'b7300000-0000-0000-0000-000000000001', 'Synthetic historical group', true);

-- Start with direct person directory rows. The explicit memberships below are
-- the source of truth for the group assignment, regardless of any fixture sync trigger.
INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, group_name, role_in_group, is_active, left_at
)
VALUES
  (
    'f7300000-0000-0000-0000-000000000001',
    'a7300000-0000-0000-0000-000000000001',
    'b7300000-0000-0000-0000-000000000001',
    'd7300000-0000-0000-0000-000000000001',
    'Synthetic soft-end person', 'Synthetic soft-end group', 'member', true, NULL
  ),
  (
    'f7300000-0000-0000-0000-000000000002',
    'a7300000-0000-0000-0000-000000000001',
    'b7300000-0000-0000-0000-000000000001',
    'd7300000-0000-0000-0000-000000000002',
    'Synthetic archive person', 'Synthetic archive group', 'member', true, NULL
  );

-- A directory write may already have created the live membership. Reuse that
-- row when present; create it only when the isolated clone has no sync trigger.
-- This avoids colliding with memberships_active_person_group_unique.
DELETE FROM public.memberships
WHERE person_id IN (
  'd7300000-0000-0000-0000-000000000001',
  'd7300000-0000-0000-0000-000000000002'
)
  AND group_id IS NULL;

INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
SELECT
  'a7310000-0000-0000-0000-000000000001',
  'd7300000-0000-0000-0000-000000000001',
  'a7300000-0000-0000-0000-000000000001',
  'b7300000-0000-0000-0000-000000000001',
  'e7300000-0000-0000-0000-000000000001',
  'member', 'active', now() - interval '21 days', NULL,
  'f7300000-0000-0000-0000-000000000001'
WHERE NOT EXISTS (
  SELECT 1
  FROM public.memberships m
  WHERE m.person_id = 'd7300000-0000-0000-0000-000000000001'
    AND m.church_id = 'a7300000-0000-0000-0000-000000000001'
    AND m.department_id = 'b7300000-0000-0000-0000-000000000001'
    AND m.group_id = 'e7300000-0000-0000-0000-000000000001'
    AND m.status = 'active'
);
UPDATE public.memberships
SET role = 'member',
    starts_at = now() - interval '21 days',
    ends_at = NULL,
    legacy_member_directory_id = 'f7300000-0000-0000-0000-000000000001'
WHERE person_id = 'd7300000-0000-0000-0000-000000000001'
  AND church_id = 'a7300000-0000-0000-0000-000000000001'
  AND department_id = 'b7300000-0000-0000-0000-000000000001'
  AND group_id = 'e7300000-0000-0000-0000-000000000001'
  AND status = 'active';

INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
SELECT
  'a7310000-0000-0000-0000-000000000002',
  'd7300000-0000-0000-0000-000000000002',
  'a7300000-0000-0000-0000-000000000001',
  'b7300000-0000-0000-0000-000000000001',
  'e7300000-0000-0000-0000-000000000002',
  'member', 'active', now() - interval '14 days', NULL,
  'f7300000-0000-0000-0000-000000000002'
WHERE NOT EXISTS (
  SELECT 1
  FROM public.memberships m
  WHERE m.person_id = 'd7300000-0000-0000-0000-000000000002'
    AND m.church_id = 'a7300000-0000-0000-0000-000000000001'
    AND m.department_id = 'b7300000-0000-0000-0000-000000000001'
    AND m.group_id = 'e7300000-0000-0000-0000-000000000002'
    AND m.status = 'active'
);
UPDATE public.memberships
SET role = 'member',
    starts_at = now() - interval '14 days',
    ends_at = NULL,
    legacy_member_directory_id = 'f7300000-0000-0000-0000-000000000002'
WHERE person_id = 'd7300000-0000-0000-0000-000000000002'
  AND church_id = 'a7300000-0000-0000-0000-000000000001'
  AND department_id = 'b7300000-0000-0000-0000-000000000001'
  AND group_id = 'e7300000-0000-0000-0000-000000000002'
  AND status = 'active';

-- A separate person exercises the future-start soft-end path without
-- violating the one-active-person/group constraint.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES (
  'a7310000-0000-0000-0000-000000000004',
  'd7300000-0000-0000-0000-000000000003',
  'a7300000-0000-0000-0000-000000000001',
  'b7300000-0000-0000-0000-000000000001',
  'e7300000-0000-0000-0000-000000000001',
  'member', 'active', now() + interval '14 days', NULL,
  NULL
);

INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES (
  'a7310000-0000-0000-0000-000000000003',
  'd7300000-0000-0000-0000-000000000002',
  'a7300000-0000-0000-0000-000000000001',
  'b7300000-0000-0000-0000-000000000001',
  'e7300000-0000-0000-0000-000000000003',
  'member', 'ended', now() - interval '90 days', now() - interval '30 days', NULL
);

CREATE TEMP TABLE lifecycle_people_before AS
SELECT id, to_jsonb(p) AS data
FROM public.people p
WHERE id IN (
  'd7300000-0000-0000-0000-000000000001',
  'd7300000-0000-0000-0000-000000000002',
  'd7300000-0000-0000-0000-000000000003'
);
CREATE TEMP TABLE lifecycle_soft_before AS
SELECT id, person_id, group_id, starts_at, ends_at, status
FROM public.memberships
WHERE group_id = 'e7300000-0000-0000-0000-000000000001'
  AND status = 'active'
  AND person_id IN (
    'd7300000-0000-0000-0000-000000000001',
    'd7300000-0000-0000-0000-000000000003'
  );
CREATE TEMP TABLE lifecycle_archive_before AS
SELECT id, person_id, group_id, starts_at, ends_at, status
FROM public.memberships
WHERE person_id = 'd7300000-0000-0000-0000-000000000002'
  AND group_id = 'e7300000-0000-0000-0000-000000000002'
  AND status = 'active';
CREATE TEMP TABLE lifecycle_history_before AS
SELECT id, person_id, group_id, starts_at, ends_at, status
FROM public.memberships
WHERE id = 'a7310000-0000-0000-0000-000000000003';

DO $function$
BEGIN
  IF (SELECT count(*) FROM lifecycle_soft_before) <> 2
     OR (SELECT count(*) FROM lifecycle_archive_before) <> 1
     OR (SELECT count(*) FROM lifecycle_history_before) <> 1
     OR NOT EXISTS (SELECT 1 FROM lifecycle_soft_before WHERE starts_at > now()) THEN
    RAISE EXCEPTION 'FAIL: synthetic lifecycle memberships were not prepared, including a future period.';
  END IF;
END
$function$;

-- Group soft end must end canonical memberships and the matching directory
-- projection while retaining the membership's person, group, and start time.
UPDATE public.groups
SET is_active = false
WHERE id = 'e7300000-0000-0000-0000-000000000001';
DO $function$
BEGIN
  IF (SELECT is_active FROM public.groups WHERE id = 'e7300000-0000-0000-0000-000000000001') IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'FAIL: group soft end did not persist.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM lifecycle_soft_before b
    LEFT JOIN public.memberships m ON m.id = b.id
    WHERE m.id IS NULL
       OR m.person_id IS DISTINCT FROM b.person_id
       OR m.group_id IS DISTINCT FROM b.group_id
       OR m.starts_at IS DISTINCT FROM b.starts_at
       OR m.status IS DISTINCT FROM (CASE WHEN b.starts_at > now() THEN 'inactive' ELSE 'ended' END)
       OR (b.ends_at IS NOT NULL AND m.ends_at IS DISTINCT FROM b.ends_at)
       OR (b.ends_at IS NULL AND m.ends_at IS NULL)
  ) THEN
    RAISE EXCEPTION 'FAIL: soft end rewrote canonical membership identity/period.';
  END IF;
  IF (SELECT group_name FROM public.member_directory WHERE id = 'f7300000-0000-0000-0000-000000000001') IS NOT NULL
     OR (SELECT left_at FROM public.member_directory WHERE id = 'f7300000-0000-0000-0000-000000000001') IS NULL THEN
    RAISE EXCEPTION 'FAIL: soft end did not clear the matching directory group.';
  END IF;
  RAISE NOTICE 'PASS: group soft end preserves person/group/start and ends canonical membership.';
END
$function$;

-- Archive the department through the public lifecycle RPC as an approved
-- administrator, then restore it. The historical period must remain history.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"c7300000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
DO $function$
BEGIN
  PERFORM public.set_person_department_active_status(
    'd7300000-0000-0000-0000-000000000002',
    'a7300000-0000-0000-0000-000000000001',
    'b7300000-0000-0000-0000-000000000001',
    false
  );
END
$function$;
RESET ROLE;

-- Save the closed period so restore can prove it remains unchanged.
CREATE TEMP TABLE lifecycle_archive_after_archive AS
SELECT id, person_id, group_id, starts_at, ends_at, status
FROM public.memberships
WHERE id IN (SELECT id FROM lifecycle_archive_before);

DO $function$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM lifecycle_archive_before b
    LEFT JOIN public.memberships m ON m.id = b.id
    WHERE m.id IS NULL
       OR m.person_id IS DISTINCT FROM b.person_id
       OR m.group_id IS DISTINCT FROM b.group_id
       OR m.starts_at IS DISTINCT FROM b.starts_at
       OR m.status IS DISTINCT FROM 'inactive'
       OR m.ends_at IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: department archive rewrote canonical membership identity/period.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM lifecycle_history_before b
    LEFT JOIN public.memberships m ON m.id = b.id
    WHERE m.id IS NULL
       OR m.person_id IS DISTINCT FROM b.person_id
       OR m.group_id IS DISTINCT FROM b.group_id
       OR m.starts_at IS DISTINCT FROM b.starts_at
       OR m.ends_at IS DISTINCT FROM b.ends_at
       OR m.status IS DISTINCT FROM b.status
  ) THEN
    RAISE EXCEPTION 'FAIL: department archive changed historical membership.';
  END IF;
  IF (SELECT is_active FROM public.member_directory WHERE id = 'f7300000-0000-0000-0000-000000000002') IS DISTINCT FROM false
     OR (SELECT left_at FROM public.member_directory WHERE id = 'f7300000-0000-0000-0000-000000000002') IS NULL THEN
    RAISE EXCEPTION 'FAIL: department archive did not deactivate the canonical directory.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_lifecycle_events
    WHERE person_id = 'd7300000-0000-0000-0000-000000000002'
      AND church_id = 'a7300000-0000-0000-0000-000000000001'
      AND department_id = 'b7300000-0000-0000-0000-000000000001'
      AND action = 'archive'
  ) THEN
    RAISE EXCEPTION 'FAIL: department archive lifecycle event missing.';
  END IF;
END
$function$;

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"c7300000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
DO $function$
BEGIN
  PERFORM public.set_person_department_active_status(
    'd7300000-0000-0000-0000-000000000002',
    'a7300000-0000-0000-0000-000000000001',
    'b7300000-0000-0000-0000-000000000001',
    true
  );
END
$function$;
RESET ROLE;

DO $function$
BEGIN
  -- The archived row remains an immutable period; the restored row receives
  -- a fresh ID/start boundary and is the sole active row for the group.
  IF EXISTS (
    SELECT 1
    FROM lifecycle_archive_after_archive closed
    LEFT JOIN public.memberships m ON m.id = closed.id
    WHERE m.id IS NULL
       OR m.person_id IS DISTINCT FROM closed.person_id
       OR m.group_id IS DISTINCT FROM closed.group_id
       OR m.starts_at IS DISTINCT FROM closed.starts_at
       OR m.ends_at IS DISTINCT FROM closed.ends_at
       OR m.status IS DISTINCT FROM closed.status
  ) THEN
    RAISE EXCEPTION 'FAIL: department restore rewrote the closed canonical period.';
  END IF;
  IF (
    SELECT count(*)
    FROM public.memberships m
    WHERE m.person_id = 'd7300000-0000-0000-0000-000000000002'
      AND m.church_id = 'a7300000-0000-0000-0000-000000000001'
      AND m.department_id = 'b7300000-0000-0000-0000-000000000001'
      AND m.group_id = 'e7300000-0000-0000-0000-000000000002'
      AND m.status = 'active'
  ) <> 1 THEN
    RAISE EXCEPTION 'FAIL: department restore did not create exactly one active period.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.memberships current_membership
    JOIN lifecycle_archive_after_archive closed
      ON closed.person_id = current_membership.person_id
     AND closed.group_id = current_membership.group_id
    WHERE current_membership.person_id = 'd7300000-0000-0000-0000-000000000002'
      AND current_membership.group_id = 'e7300000-0000-0000-0000-000000000002'
      AND current_membership.status = 'active'
      AND current_membership.id <> closed.id
      AND current_membership.starts_at >= closed.ends_at
      AND current_membership.restored_by_event_id IS NOT NULL
      AND current_membership.legacy_member_directory_id = 'f7300000-0000-0000-0000-000000000002'
  ) THEN
    RAISE EXCEPTION 'FAIL: department restore did not create a fresh canonical membership linked to the directory.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM lifecycle_history_before b
    LEFT JOIN public.memberships m ON m.id = b.id
    WHERE m.id IS NULL
       OR m.person_id IS DISTINCT FROM b.person_id
       OR m.group_id IS DISTINCT FROM b.group_id
       OR m.starts_at IS DISTINCT FROM b.starts_at
       OR m.ends_at IS DISTINCT FROM b.ends_at
       OR m.status IS DISTINCT FROM b.status
  ) THEN
    RAISE EXCEPTION 'FAIL: department restore changed historical membership.';
  END IF;
  IF (SELECT is_active FROM public.member_directory WHERE id = 'f7300000-0000-0000-0000-000000000002') IS DISTINCT FROM true
     OR (SELECT left_at FROM public.member_directory WHERE id = 'f7300000-0000-0000-0000-000000000002') IS NOT NULL
     OR (SELECT group_name FROM public.member_directory WHERE id = 'f7300000-0000-0000-0000-000000000002') IS DISTINCT FROM 'Synthetic archive group' THEN
    RAISE EXCEPTION 'FAIL: department restore did not rebuild the canonical directory projection.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_lifecycle_events
    WHERE person_id = 'd7300000-0000-0000-0000-000000000002'
      AND church_id = 'a7300000-0000-0000-0000-000000000001'
      AND department_id = 'b7300000-0000-0000-0000-000000000001'
      AND action = 'restore'
  ) THEN
    RAISE EXCEPTION 'FAIL: department restore lifecycle event missing.';
  END IF;
END
$function$;

-- A second restore reuses the existing active group period instead of
-- violating memberships_active_person_group_unique.
CREATE TEMP TABLE lifecycle_active_after_restore AS
SELECT id, starts_at
FROM public.memberships
WHERE person_id = 'd7300000-0000-0000-0000-000000000002'
  AND group_id = 'e7300000-0000-0000-0000-000000000002'
  AND status = 'active';
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"c7300000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
DO $function$
BEGIN
  PERFORM public.restore_person_department_affiliation(
    'd7300000-0000-0000-0000-000000000002',
    'a7300000-0000-0000-0000-000000000001',
    'b7300000-0000-0000-0000-000000000001',
    NULL
  );
END
$function$;
RESET ROLE;
DO $function$
BEGIN
  IF (
    SELECT count(*)
    FROM public.memberships m
    WHERE m.person_id = 'd7300000-0000-0000-0000-000000000002'
      AND m.group_id = 'e7300000-0000-0000-0000-000000000002'
      AND m.status = 'active'
  ) <> 1
     OR (
       SELECT count(*)
       FROM lifecycle_active_after_restore b
       JOIN public.memberships m ON m.id = b.id
       WHERE m.status = 'active'
     ) <> 1 THEN
    RAISE EXCEPTION 'FAIL: restore duplicated an already-active person/group period.';
  END IF;
END
$function$;

DO $function$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM lifecycle_people_before b
    LEFT JOIN public.people p ON p.id = b.id
    WHERE p.id IS NULL OR to_jsonb(p) IS DISTINCT FROM b.data
  ) THEN
    RAISE EXCEPTION 'FAIL: lifecycle operation changed canonical person identity.';
  END IF;
  RAISE NOTICE 'PASS: archive/restore preserves lifecycle periods, historical membership, and canonical people.';
END
$function$;

ROLLBACK;
