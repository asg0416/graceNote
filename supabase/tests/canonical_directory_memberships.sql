-- Run after supabase/candidates/canonical_directory_memberships.sql on an
-- isolated local clone.  Every fixture is synthetic and rolled back.
-- The group_members fixture at the end intentionally runs while the legacy
-- table is still present; the separate retirement candidate follows later.

\set ON_ERROR_STOP on

BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
SET CONSTRAINTS ALL DEFERRED;

DO $$
DECLARE
  v_definition text;
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_trigger AS t
    WHERE t.tgrelid = 'public.member_directory'::regclass
      AND NOT t.tgisinternal
      AND t.tgname IN (
        'on_directory_group_change',
        'on_member_directory_membership_sync'
      )
  ) THEN
    RAISE EXCEPTION 'FAIL: legacy member_directory -> group_members trigger remains';
  END IF;

  v_definition := regexp_replace(
    pg_get_functiondef('public.phase2_sync_member_directory()'::regprocedure),
    '--[^\r\n]*',
    '',
    'g'
  );
  IF v_definition ~* '\mgroup_members\M'
     OR v_definition ~* '\msync_directory_to_group_members\M' THEN
    RAISE EXCEPTION 'FAIL: canonical directory sync still depends on group_members';
  END IF;
  RAISE NOTICE 'PASS: legacy directory triggers are removed and canonical sync has no GM dependency';
END
$$;

INSERT INTO public.churches(id, name)
VALUES ('c8000000-0000-0000-0000-000000000001', 'Synthetic directory church');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('c8100000-0000-0000-0000-000000000001', 'c8000000-0000-0000-0000-000000000001', 'Synthetic directory department A'),
  ('c8100000-0000-0000-0000-000000000002', 'c8000000-0000-0000-0000-000000000001', 'Synthetic directory department B');

INSERT INTO public.groups(id, church_id, department_id, name)
VALUES
  ('c8200000-0000-0000-0000-000000000001', 'c8000000-0000-0000-0000-000000000001', 'c8100000-0000-0000-0000-000000000001', 'Synthetic directory group A'),
  ('c8200000-0000-0000-0000-000000000002', 'c8000000-0000-0000-0000-000000000001', 'c8100000-0000-0000-0000-000000000001', 'Synthetic directory group B'),
  ('c8200000-0000-0000-0000-000000000003', 'c8000000-0000-0000-0000-000000000001', 'c8100000-0000-0000-0000-000000000002', 'Synthetic directory group C');

INSERT INTO public.people(id, church_id, display_name)
VALUES
  ('c8300000-0000-0000-0000-000000000001', 'c8000000-0000-0000-0000-000000000001', 'Synthetic canonical member'),
  ('c8300000-0000-0000-0000-000000000002', 'c8000000-0000-0000-0000-000000000001', 'Synthetic inactive member'),
  ('c8300000-0000-0000-0000-000000000003', 'c8000000-0000-0000-0000-000000000001', 'Synthetic moved member'),
  ('c8300000-0000-0000-0000-000000000004', 'c8000000-0000-0000-0000-000000000001', 'Synthetic archived member'),
  ('c8300000-0000-0000-0000-000000000005', 'c8000000-0000-0000-0000-000000000001', 'Synthetic legacy linked member');

-- canonical_person_creation creates this affiliation before the directory
-- projection.  The deferred FK permits that ordering in one transaction.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES (
  'c8500000-0000-0000-0000-000000000001',
  'c8300000-0000-0000-0000-000000000001',
  'c8000000-0000-0000-0000-000000000001',
  'c8100000-0000-0000-0000-000000000001',
  'c8200000-0000-0000-0000-000000000001',
  'member',
  'active',
  '2026-01-01 00:00:00+09',
  NULL,
  'c8400000-0000-0000-0000-000000000001'
);

INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, phone, group_name,
  role_in_group, is_active, joined_at
)
VALUES (
  'c8400000-0000-0000-0000-000000000001',
  'c8000000-0000-0000-0000-000000000001',
  'c8100000-0000-0000-0000-000000000001',
  'c8300000-0000-0000-0000-000000000001',
  'Synthetic canonical member',
  '010-8100-0001',
  'Synthetic directory group A',
  'leader',
  true,
  '2026-01-01 00:00:00+09'
);

DO $$
BEGIN
  IF (SELECT count(*) FROM public.memberships
      WHERE person_id = 'c8300000-0000-0000-0000-000000000001'
        AND legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000001') <> 1
     OR NOT EXISTS (
       SELECT 1 FROM public.memberships
       WHERE id = 'c8500000-0000-0000-0000-000000000001'
         AND role = 'leader'
         AND status = 'active'
         AND starts_at = '2026-01-01 00:00:00+09'
     ) THEN
    RAISE EXCEPTION 'FAIL: precreated canonical membership was duplicated or rewritten';
  END IF;
  RAISE NOTICE 'PASS: active canonical creation reuses membership ID and starts_at';
END
$$;

-- An inactive directory is created once, then edited only as contact data.
-- The membership snapshot must survive byte-for-byte on affiliation fields.
INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, phone, group_name,
  role_in_group, is_active, joined_at, left_at
)
VALUES (
  'c8400000-0000-0000-0000-000000000002',
  'c8000000-0000-0000-0000-000000000001',
  'c8100000-0000-0000-0000-000000000001',
  'c8300000-0000-0000-0000-000000000002',
  'Synthetic inactive member',
  '010-8100-0002',
  'Synthetic directory group A',
  'member',
  false,
  '2026-02-01 00:00:00+09',
  '2026-03-01 00:00:00+09'
);

CREATE TEMP TABLE directory_inactive_before ON COMMIT DROP AS
SELECT id, person_id, church_id, department_id, group_id, role, status,
       starts_at, ends_at, legacy_member_directory_id, legacy_group_member_id
FROM public.memberships
WHERE legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000002';

UPDATE public.member_directory
SET full_name = 'Synthetic inactive contact edited',
    phone = '010-8100-0099'
WHERE id = 'c8400000-0000-0000-0000-000000000002';

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM directory_inactive_before AS b
    LEFT JOIN public.memberships AS m ON m.id = b.id
    WHERE m.id IS NULL
       OR ROW(m.person_id, m.church_id, m.department_id, m.group_id, m.role,
              m.status, m.starts_at, m.ends_at, m.legacy_member_directory_id,
              m.legacy_group_member_id)
          IS DISTINCT FROM
          ROW(b.person_id, b.church_id, b.department_id, b.group_id, b.role,
              b.status, b.starts_at, b.ends_at, b.legacy_member_directory_id,
              b.legacy_group_member_id)
  ) THEN
    RAISE EXCEPTION 'FAIL: inactive contact edit rewrote membership history';
  END IF;
  RAISE NOTICE 'PASS: inactive contact edit leaves membership period and status unchanged';
END
$$;

-- A group move ends the old period, clears only its MD-only compatibility
-- pointer, and creates a distinct active period.  A following department move
-- proves that department is part of the canonical affiliation key as well.
INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, phone, group_name,
  role_in_group, is_active, joined_at
)
VALUES (
  'c8400000-0000-0000-0000-000000000003',
  'c8000000-0000-0000-0000-000000000001',
  'c8100000-0000-0000-0000-000000000001',
  'c8300000-0000-0000-0000-000000000003',
  'Synthetic moved member',
  '010-8100-0003',
  'Synthetic directory group A',
  'member',
  true,
  '2026-01-10 00:00:00+09'
);

CREATE TEMP TABLE directory_move_before ON COMMIT DROP AS
SELECT id, starts_at
FROM public.memberships
WHERE legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000003'
  AND group_id = 'c8200000-0000-0000-0000-000000000001'
  AND status = 'active';

UPDATE public.member_directory
SET group_name = 'Synthetic directory group B'
WHERE id = 'c8400000-0000-0000-0000-000000000003';

DO $$
DECLARE
  v_old_id uuid;
BEGIN
  SELECT id INTO v_old_id FROM directory_move_before;
  IF NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_old_id
      AND status = 'ended'
      AND starts_at = '2026-01-10 00:00:00+09'
      AND ends_at IS NOT NULL
      AND legacy_member_directory_id IS NULL
  ) OR NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE person_id = 'c8300000-0000-0000-0000-000000000003'
      AND group_id = 'c8200000-0000-0000-0000-000000000002'
      AND status = 'active'
      AND legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000003'
      AND id <> v_old_id
  ) THEN
    RAISE EXCEPTION 'FAIL: group move did not create a new period or preserve the old one';
  END IF;
END
$$;

UPDATE public.member_directory
SET department_id = 'c8100000-0000-0000-0000-000000000002',
    group_name = 'Synthetic directory group C'
WHERE id = 'c8400000-0000-0000-0000-000000000003';

DO $$
DECLARE
  v_current_count integer;
BEGIN
  SELECT count(*) INTO v_current_count
  FROM public.memberships
  WHERE person_id = 'c8300000-0000-0000-0000-000000000003'
    AND department_id = 'c8100000-0000-0000-0000-000000000002'
    AND group_id = 'c8200000-0000-0000-0000-000000000003'
    AND status = 'active'
    AND legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000003';
  IF v_current_count <> 1
     OR EXISTS (
       SELECT 1 FROM public.memberships
       WHERE person_id = 'c8300000-0000-0000-0000-000000000003'
         AND department_id = 'c8100000-0000-0000-0000-000000000001'
         AND group_id = 'c8200000-0000-0000-0000-000000000002'
         AND status = 'active'
     ) THEN
    RAISE EXCEPTION 'FAIL: department move did not close prior affiliation';
  END IF;
  RAISE NOTICE 'PASS: group and department moves create new periods without overwriting starts_at';
END
$$;

-- Archive then restore must create a new membership ID.  The inactive period's
-- status, end, start, and person/group identity remain historical evidence.
INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, phone, group_name,
  role_in_group, is_active, joined_at
)
VALUES (
  'c8400000-0000-0000-0000-000000000004',
  'c8000000-0000-0000-0000-000000000001',
  'c8100000-0000-0000-0000-000000000001',
  'c8300000-0000-0000-0000-000000000004',
  'Synthetic archived member',
  '010-8100-0004',
  'Synthetic directory group A',
  'member',
  true,
  '2026-01-20 00:00:00+09'
);

CREATE TEMP TABLE directory_archive_before ON COMMIT DROP AS
SELECT id, starts_at
FROM public.memberships
WHERE legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000004'
  AND status = 'active';

UPDATE public.member_directory
SET is_active = false,
    left_at = '2026-04-01 00:00:00+09'
WHERE id = 'c8400000-0000-0000-0000-000000000004';

UPDATE public.member_directory
SET is_active = true,
    group_name = 'Synthetic directory group A',
    left_at = NULL
WHERE id = 'c8400000-0000-0000-0000-000000000004';

DO $$
DECLARE
  v_old_id uuid;
  v_old_start timestamptz;
  v_new_id uuid;
BEGIN
  SELECT id, starts_at INTO v_old_id, v_old_start FROM directory_archive_before;
  SELECT id INTO v_new_id
  FROM public.memberships
  WHERE person_id = 'c8300000-0000-0000-0000-000000000004'
    AND group_id = 'c8200000-0000-0000-0000-000000000001'
    AND status = 'active'
    AND legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000004';
  IF v_new_id IS NULL OR v_new_id = v_old_id THEN
    RAISE EXCEPTION 'FAIL: archive -> restore reused the old membership ID';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_old_id
      AND person_id = 'c8300000-0000-0000-0000-000000000004'
      AND group_id = 'c8200000-0000-0000-0000-000000000001'
      AND status IN ('inactive', 'ended')
      AND starts_at = v_old_start
      AND ends_at = '2026-04-01 00:00:00+09'
      AND legacy_member_directory_id IS NULL
  ) OR NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_new_id
      AND starts_at > v_old_start
  ) THEN
    RAISE EXCEPTION 'FAIL: archive -> restore did not preserve old period';
  END IF;
  RAISE NOTICE 'PASS: archive -> restore creates a new period and retains the inactive history';
END
$$;

-- A legacy group_members link is historical data and must retain both legacy
-- references when its directory moves.  The new period is MD-only.
INSERT INTO public.member_directory(
  id, church_id, department_id, person_id, full_name, phone, group_name,
  role_in_group, is_active, joined_at
)
VALUES (
  'c8400000-0000-0000-0000-000000000005',
  'c8000000-0000-0000-0000-000000000001',
  'c8100000-0000-0000-0000-000000000001',
  'c8300000-0000-0000-0000-000000000005',
  'Synthetic legacy linked member',
  '010-8100-0005',
  'Synthetic directory group A',
  'member',
  true,
  '2026-01-25 00:00:00+09'
);

INSERT INTO public.group_members(
  id, group_id, role_in_group, is_active, joined_at, member_directory_id
)
VALUES (
  'c8600000-0000-0000-0000-000000000001',
  'c8200000-0000-0000-0000-000000000001',
  'member',
  true,
  '2026-01-25 00:00:00+09',
  'c8400000-0000-0000-0000-000000000005'
);

CREATE TEMP TABLE directory_group_member_before ON COMMIT DROP AS
SELECT id, starts_at
FROM public.memberships
WHERE legacy_group_member_id = 'c8600000-0000-0000-0000-000000000001';

DO $$
BEGIN
  IF (SELECT count(*) FROM directory_group_member_before) <> 1 THEN
    RAISE EXCEPTION 'FAIL: group_members fixture did not produce one canonical linked membership';
  END IF;
END
$$;

UPDATE public.member_directory
SET group_name = 'Synthetic directory group B'
WHERE id = 'c8400000-0000-0000-0000-000000000005';

DO $$
DECLARE
  v_old_id uuid;
  v_old_start timestamptz;
BEGIN
  SELECT id, starts_at INTO v_old_id, v_old_start FROM directory_group_member_before;
  IF NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_old_id
      AND status = 'ended'
      AND starts_at = v_old_start
      AND legacy_group_member_id = 'c8600000-0000-0000-0000-000000000001'
      AND legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000005'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE person_id = 'c8300000-0000-0000-0000-000000000005'
      AND group_id = 'c8200000-0000-0000-0000-000000000002'
      AND status = 'active'
      AND legacy_group_member_id IS NULL
      AND legacy_member_directory_id = 'c8400000-0000-0000-0000-000000000005'
  ) THEN
    RAISE EXCEPTION 'FAIL: group_members legacy references were not preserved across move';
  END IF;
  RAISE NOTICE 'PASS: GM-linked historical membership keeps both legacy references';
END
$$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
