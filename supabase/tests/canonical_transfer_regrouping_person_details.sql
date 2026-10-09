-- Synthetic verification for canonical department details in transfer and
-- regrouping writers. Run against an isolated local clone only.
-- No fixture contains real personal data.

\set ON_ERROR_STOP on
\ir ../candidates/canonical_transfer_regrouping_person_details.sql

BEGIN;
SET CONSTRAINTS ALL DEFERRED;

DO $preflight$
DECLARE
  v_accept regprocedure;
  v_save4 regprocedure;
  v_save5 regprocedure;
BEGIN
  v_accept := to_regprocedure(
    'public.accept_department_transfer_members(uuid,jsonb,timestamp with time zone)'
  );
  v_save4 := to_regprocedure(
    'public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb)'
  );
  v_save5 := to_regprocedure(
    'public.save_regrouping_memberships_unchecked(uuid,uuid,jsonb,jsonb,date)'
  );

  IF v_accept IS NULL OR v_save4 IS NULL OR v_save5 IS NULL THEN
    RAISE EXCEPTION 'FAIL: transfer/regrouping writer overload is missing';
  END IF;

  IF position('person_department_details' IN lower(pg_get_functiondef(v_accept))) = 0
     OR position('person_department_details' IN lower(pg_get_functiondef(v_save4))) = 0 THEN
    RAISE EXCEPTION 'FAIL: canonical detail writes are missing from runtime writers';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.person_department_details'::regclass
      AND conname = 'person_department_details_pkey'
      AND contype = 'p'
  ) THEN
    RAISE EXCEPTION 'FAIL: canonical detail key is missing';
  END IF;

  RAISE NOTICE 'PASS: canonical transfer/regrouping writer preflight';
END
$preflight$;

SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

INSERT INTO public.churches (id, name) VALUES
  ('eaa10000-0000-0000-0000-000000000001', 'Synthetic detail transfer church');

INSERT INTO public.departments (id, church_id, name) VALUES
  ('eaa20000-0000-0000-0000-000000000001', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic source department'),
  ('eaa20000-0000-0000-0000-000000000002', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic transfer destination'),
  ('eaa20000-0000-0000-0000-000000000003', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic regroup department'),
  ('eaa20000-0000-0000-0000-000000000004', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic season department');

INSERT INTO public.groups (id, church_id, department_id, name) VALUES
  ('eaa30000-0000-0000-0000-000000000001', 'eaa10000-0000-0000-0000-000000000001', 'eaa20000-0000-0000-0000-000000000001', 'Synthetic source group'),
  ('eaa30000-0000-0000-0000-000000000002', 'eaa10000-0000-0000-0000-000000000001', 'eaa20000-0000-0000-0000-000000000002', 'Synthetic transfer group'),
  ('eaa30000-0000-0000-0000-000000000003', 'eaa10000-0000-0000-0000-000000000001', 'eaa20000-0000-0000-0000-000000000003', 'Synthetic regroup old group'),
  ('eaa30000-0000-0000-0000-000000000005', 'eaa10000-0000-0000-0000-000000000001', 'eaa20000-0000-0000-0000-000000000004', 'Synthetic season group');

INSERT INTO public.people (
  id,
  church_id,
  display_name,
  normalized_phone,
  birth_date,
  wedding_anniversary,
  avatar_url
) VALUES
  ('eaa40000-0000-0000-0000-000000000001', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic transfer person one', '01011112222', DATE '1980-01-02', DATE '2001-03-04', 'https://example.invalid/person-one.png'),
  ('eaa40000-0000-0000-0000-000000000002', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic transfer person two', '01033334444', DATE '1981-05-06', DATE '2002-07-08', 'https://example.invalid/person-two.png'),
  ('eaa40000-0000-0000-0000-000000000003', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic regroup person three', '01055556666', DATE '1982-09-10', DATE '2003-11-12', 'https://example.invalid/person-three.png'),
  ('eaa40000-0000-0000-0000-000000000004', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic regroup person four', '01077778888', DATE '1983-02-14', DATE '2004-03-15', 'https://example.invalid/person-four.png'),
  ('eaa40000-0000-0000-0000-000000000005', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic regroup person five', '01099990000', DATE '1984-04-16', DATE '2005-05-17', 'https://example.invalid/person-five.png'),
  ('eaa40000-0000-0000-0000-000000000006', 'eaa10000-0000-0000-0000-000000000001', 'Synthetic season person six', '01022223333', DATE '1985-06-18', DATE '2006-07-19', 'https://example.invalid/person-six.png');

-- The current member_directory trigger creates the canonical membership rows.
-- This fixture intentionally does not insert duplicate memberships by hand.
INSERT INTO public.member_directory (
  id,
  church_id,
  department_id,
  full_name,
  phone,
  group_name,
  role_in_group,
  family_name,
  spouse_name,
  children_info,
  birth_date,
  wedding_anniversary,
  notes,
  avatar_url,
  person_id,
  is_linked,
  is_active,
  joined_at,
  left_at
) VALUES
  (
    'eaa50000-0000-0000-0000-000000000001',
    'eaa10000-0000-0000-0000-000000000001',
    'eaa20000-0000-0000-0000-000000000001',
    'Synthetic transfer person one',
    '01011112222',
    'Synthetic source group',
    'member',
    'Synthetic source family one',
    'Synthetic source spouse one',
    'Synthetic source children one',
    DATE '1971-01-01',
    DATE '1991-01-01',
    'Synthetic source note one',
    'https://example.invalid/source-one.png',
    'eaa40000-0000-0000-0000-000000000001',
    false,
    false,
    TIMESTAMPTZ '2025-01-01 00:00:00+09',
    TIMESTAMPTZ '2026-12-31 23:59:59+09'
  ),
  (
    'eaa50000-0000-0000-0000-000000000002',
    'eaa10000-0000-0000-0000-000000000001',
    'eaa20000-0000-0000-0000-000000000001',
    'Synthetic transfer person two',
    '01033334444',
    'Synthetic source group',
    'member',
    'Synthetic source family two',
    'Synthetic source spouse two',
    'Synthetic source children two',
    DATE '1972-02-02',
    DATE '1992-02-02',
    'Synthetic source note two',
    'https://example.invalid/source-two.png',
    'eaa40000-0000-0000-0000-000000000002',
    false,
    false,
    TIMESTAMPTZ '2025-01-01 00:00:00+09',
    TIMESTAMPTZ '2026-12-31 23:59:59+09'
  ),
  (
    'eaa50000-0000-0000-0000-000000000003',
    'eaa10000-0000-0000-0000-000000000001',
    'eaa20000-0000-0000-0000-000000000003',
    'Synthetic regroup person four',
    '01077778888',
    'Synthetic regroup old group',
    'member',
    'Synthetic target family four',
    'Synthetic target spouse four',
    'Synthetic target children four',
    DATE '1983-02-14',
    DATE '2004-03-15',
    'Synthetic target note four',
    'https://example.invalid/person-four.png',
    'eaa40000-0000-0000-0000-000000000004',
    false,
    true,
    TIMESTAMPTZ '2025-01-01 00:00:00+09',
    NULL
  ),
  (
    'eaa50000-0000-0000-0000-000000000004',
    'eaa10000-0000-0000-0000-000000000001',
    'eaa20000-0000-0000-0000-000000000003',
    'Synthetic regroup person five',
    '01099990000',
    'Synthetic regroup old group',
    'member',
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    'eaa40000-0000-0000-0000-000000000005',
    false,
    true,
    TIMESTAMPTZ '2025-01-01 00:00:00+09',
    NULL
  ),
  (
    'eaa50000-0000-0000-0000-000000000005',
    'eaa10000-0000-0000-0000-000000000001',
    'eaa20000-0000-0000-0000-000000000004',
    'Synthetic season person six',
    '01022223333',
    'Synthetic season group',
    'member',
    NULL,
    NULL,
    NULL,
    DATE '1985-06-18',
    DATE '2006-07-19',
    NULL,
    'https://example.invalid/person-six.png',
    'eaa40000-0000-0000-0000-000000000006',
    false,
    true,
    TIMESTAMPTZ '2025-01-01 00:00:00+09',
    NULL
  ),
  (
    'eaa50000-0000-0000-0000-000000000006',
    'eaa10000-0000-0000-0000-000000000001',
    'eaa20000-0000-0000-0000-000000000001',
    'Synthetic regroup person three',
    '01055556666',
    'Synthetic source group',
    'member',
    'Synthetic source family three',
    'Synthetic source spouse three',
    'Synthetic source children three',
    DATE '1974-04-04',
    DATE '1994-04-04',
    'Synthetic source note three',
    'https://example.invalid/source-three.png',
    'eaa40000-0000-0000-0000-000000000003',
    false,
    false,
    TIMESTAMPTZ '2025-01-01 00:00:00+09',
    TIMESTAMPTZ '2026-12-31 23:59:59+09'
  );

DO $fixture_memberships$
BEGIN
  IF (
    SELECT count(*)
    FROM public.memberships
    WHERE legacy_member_directory_id IN (
      'eaa50000-0000-0000-0000-000000000001',
      'eaa50000-0000-0000-0000-000000000002',
      'eaa50000-0000-0000-0000-000000000003',
      'eaa50000-0000-0000-0000-000000000004',
      'eaa50000-0000-0000-0000-000000000005',
      'eaa50000-0000-0000-0000-000000000006'
    )
  ) <> 6 THEN
    RAISE EXCEPTION 'FAIL: member_directory trigger did not create expected memberships';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.memberships
    WHERE legacy_member_directory_id IN (
      'eaa50000-0000-0000-0000-000000000001',
      'eaa50000-0000-0000-0000-000000000002',
      'eaa50000-0000-0000-0000-000000000006'
    )
      AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'FAIL: synthetic source memberships should be inactive';
  END IF;
  RAISE NOTICE 'PASS: fixture uses trigger-created membership rows';
END
$fixture_memberships$;

-- Make the retired source projections disagree with people after the trigger
-- has resolved their canonical identity. Transfer must still use people.
UPDATE public.member_directory
SET full_name = 'Legacy source alias one',
    phone = '01090001111'
WHERE id = 'eaa50000-0000-0000-0000-000000000001';

UPDATE public.member_directory
SET full_name = 'Legacy source alias two',
    phone = '01090002222'
WHERE id = 'eaa50000-0000-0000-0000-000000000002';

DO $canonical_source_identity$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.people
    WHERE id = 'eaa40000-0000-0000-0000-000000000001'
      AND display_name = 'Synthetic transfer person one'
      AND normalized_phone = '01011112222'
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.people
    WHERE id = 'eaa40000-0000-0000-0000-000000000002'
      AND display_name = 'Synthetic transfer person two'
      AND normalized_phone = '01033334444'
  ) THEN
    RAISE EXCEPTION 'FAIL: source projection fixture changed canonical people identity';
  END IF;
  RAISE NOTICE 'PASS: source projection aliases remain separate from canonical people';
END
$canonical_source_identity$;

INSERT INTO public.person_department_details (
  person_id,
  department_id,
  family_name,
  spouse_name,
  children_info,
  notes
) VALUES
  (
    'eaa40000-0000-0000-0000-000000000001',
    'eaa20000-0000-0000-0000-000000000001',
    'Synthetic canonical source family one',
    'Synthetic canonical source spouse one',
    'Synthetic canonical source children one',
    'Synthetic canonical source note one'
  ),
  (
    'eaa40000-0000-0000-0000-000000000002',
    'eaa20000-0000-0000-0000-000000000001',
    'Synthetic canonical source family two',
    'Synthetic canonical source spouse two',
    'Synthetic canonical source children two',
    'Synthetic canonical source note two'
  ),
  (
    'eaa40000-0000-0000-0000-000000000003',
    'eaa20000-0000-0000-0000-000000000001',
    'Synthetic canonical source family three',
    'Synthetic canonical source spouse three',
    'Synthetic canonical source children three',
    'Synthetic canonical source note three'
  ),
  (
    'eaa40000-0000-0000-0000-000000000001',
    'eaa20000-0000-0000-0000-000000000002',
    'Synthetic existing destination family one',
    'Synthetic existing destination spouse one',
    'Synthetic existing destination children one',
    'Synthetic existing destination note one'
  ),
  (
    'eaa40000-0000-0000-0000-000000000004',
    'eaa20000-0000-0000-0000-000000000003',
    'Synthetic regroup canonical family four',
    'Synthetic regroup canonical spouse four',
    'Synthetic regroup canonical children four',
    'Synthetic regroup canonical note four'
  );

INSERT INTO public.department_transfers (
  id,
  church_id,
  source_department_id,
  graduation_year,
  status,
  metadata
) VALUES (
  'eaa60000-0000-0000-0000-000000000001',
  'eaa10000-0000-0000-0000-000000000001',
  'eaa20000-0000-0000-0000-000000000001',
  2026,
  'pending',
  '{}'::jsonb
);

INSERT INTO public.department_transfer_members (
  id,
  transfer_id,
  person_id,
  status,
  metadata
) VALUES
  (
    'eaa70000-0000-0000-0000-000000000001',
    'eaa60000-0000-0000-0000-000000000001',
    'eaa40000-0000-0000-0000-000000000001',
    'pending',
    '{}'::jsonb
  ),
  (
    'eaa70000-0000-0000-0000-000000000002',
    'eaa60000-0000-0000-0000-000000000001',
    'eaa40000-0000-0000-0000-000000000002',
    'pending',
    '{}'::jsonb
  );

CREATE TEMP TABLE transfer_source_people_before ON COMMIT DROP AS
SELECT id, display_name, normalized_phone, birth_date, wedding_anniversary, avatar_url
FROM public.people
WHERE id IN (
  'eaa40000-0000-0000-0000-000000000001',
  'eaa40000-0000-0000-0000-000000000002'
);

CREATE TEMP TABLE transfer_source_details_before ON COMMIT DROP AS
SELECT person_id, department_id, family_name, spouse_name, children_info, notes
FROM public.person_department_details
WHERE person_id IN (
  'eaa40000-0000-0000-0000-000000000001',
  'eaa40000-0000-0000-0000-000000000002'
)
  AND department_id = 'eaa20000-0000-0000-0000-000000000001';

SELECT *
FROM public.accept_department_transfer_members(
  'eaa60000-0000-0000-0000-000000000001',
  '[
    {"person_id":"eaa40000-0000-0000-0000-000000000001","destination_department_id":"eaa20000-0000-0000-0000-000000000002","destination_group_id":"eaa30000-0000-0000-0000-000000000002"},
    {"person_id":"eaa40000-0000-0000-0000-000000000002","destination_department_id":"eaa20000-0000-0000-0000-000000000002","destination_group_id":"eaa30000-0000-0000-0000-000000000002"}
  ]'::jsonb,
  TIMESTAMPTZ '2027-01-01 00:00:00+09'
);

DO $accept_assertions$
BEGIN
  IF (SELECT status FROM public.department_transfers WHERE id = 'eaa60000-0000-0000-0000-000000000001') <> 'completed'
     OR (SELECT count(*) FROM public.department_transfer_members WHERE transfer_id = 'eaa60000-0000-0000-0000-000000000001' AND status = 'accepted') <> 2 THEN
    RAISE EXCEPTION 'FAIL: transfer acceptance state is incomplete';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000001'
      AND department_id = 'eaa20000-0000-0000-0000-000000000002'
      AND family_name = 'Synthetic existing destination family one'
      AND spouse_name = 'Synthetic existing destination spouse one'
      AND children_info = 'Synthetic existing destination children one'
      AND notes = 'Synthetic existing destination note one'
  ) THEN
    RAISE EXCEPTION 'FAIL: existing destination details were overwritten';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000002'
      AND department_id = 'eaa20000-0000-0000-0000-000000000002'
      AND family_name IS NULL
      AND spouse_name IS NULL
      AND children_info IS NULL
      AND notes IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: missing destination detail did not start empty';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE department_id = 'eaa20000-0000-0000-0000-000000000002'
      AND (family_name LIKE 'Synthetic canonical source%' OR notes LIKE 'Synthetic canonical source%')
  ) THEN
    RAISE EXCEPTION 'FAIL: source department details were copied to transfer destination';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_directory_read
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000001'
      AND department_id = 'eaa20000-0000-0000-0000-000000000002'
      AND display_name = 'Synthetic transfer person one'
      AND normalized_phone = '01011112222'
      AND family_name = 'Synthetic existing destination family one'
      AND spouse_name = 'Synthetic existing destination spouse one'
      AND children_info = 'Synthetic existing destination children one'
      AND notes = 'Synthetic existing destination note one'
      AND birth_date = DATE '1980-01-02'
      AND wedding_anniversary = DATE '2001-03-04'
      AND avatar_url = 'https://example.invalid/person-one.png'
  ) THEN
    RAISE EXCEPTION 'FAIL: transfer projection did not use canonical destination/person values';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_directory_read
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000002'
      AND department_id = 'eaa20000-0000-0000-0000-000000000002'
      AND display_name = 'Synthetic transfer person two'
      AND normalized_phone = '01033334444'
      AND family_name IS NULL
      AND spouse_name IS NULL
      AND children_info IS NULL
      AND notes IS NULL
      AND birth_date = DATE '1981-05-06'
      AND wedding_anniversary = DATE '2002-07-08'
      AND avatar_url = 'https://example.invalid/person-two.png'
  ) THEN
    RAISE EXCEPTION 'FAIL: empty transfer projection copied source details or missed people basics';
  END IF;

  IF EXISTS (
    (SELECT * FROM transfer_source_people_before
     EXCEPT
     SELECT id, display_name, normalized_phone, birth_date, wedding_anniversary, avatar_url
     FROM public.people
     WHERE id IN ('eaa40000-0000-0000-0000-000000000001','eaa40000-0000-0000-0000-000000000002'))
    UNION ALL
    (SELECT id, display_name, normalized_phone, birth_date, wedding_anniversary, avatar_url
     FROM public.people
     WHERE id IN ('eaa40000-0000-0000-0000-000000000001','eaa40000-0000-0000-0000-000000000002')
     EXCEPT
     SELECT * FROM transfer_source_people_before)
  ) THEN
    RAISE EXCEPTION 'FAIL: transfer changed canonical people';
  END IF;

  IF EXISTS (
    (SELECT * FROM transfer_source_details_before
     EXCEPT
     SELECT person_id, department_id, family_name, spouse_name, children_info, notes
     FROM public.person_department_details
     WHERE person_id IN ('eaa40000-0000-0000-0000-000000000001','eaa40000-0000-0000-0000-000000000002')
       AND department_id = 'eaa20000-0000-0000-0000-000000000001')
    UNION ALL
    (SELECT person_id, department_id, family_name, spouse_name, children_info, notes
     FROM public.person_department_details
     WHERE person_id IN ('eaa40000-0000-0000-0000-000000000001','eaa40000-0000-0000-0000-000000000002')
       AND department_id = 'eaa20000-0000-0000-0000-000000000001'
     EXCEPT
     SELECT * FROM transfer_source_details_before)
  ) THEN
    RAISE EXCEPTION 'FAIL: source department details changed during transfer';
  END IF;

  RAISE NOTICE 'PASS: transfer preserves destination details, blanks new details, and keeps source data';
END
$accept_assertions$;

CREATE TEMP TABLE regroup_source_membership_before ON COMMIT DROP AS
SELECT m.id, m.person_id, m.church_id, m.department_id, m.group_id, m.starts_at, m.ends_at, m.status
FROM public.memberships AS m
WHERE m.legacy_member_directory_id = 'eaa50000-0000-0000-0000-000000000006';

SELECT *
FROM public.save_regrouping_memberships_unchecked(
  'eaa10000-0000-0000-0000-000000000001',
  'eaa20000-0000-0000-0000-000000000003',
  '[{"id":"eaa30000-0000-0000-0000-000000000003","name":"Synthetic regroup new group","color_hex":"#123456"}]'::jsonb,
  '[
    {"id":"client-new-person-three","phase2_person_id":"eaa40000-0000-0000-0000-000000000003","full_name":"Synthetic regroup person three","phone":"01055556666","group_id":"eaa30000-0000-0000-0000-000000000003","family_name":"SHOULD NOT COPY SOURCE FAMILY","spouse_name":"SHOULD NOT COPY SOURCE SPOUSE","children_info":"SHOULD NOT COPY SOURCE CHILDREN","notes":"SHOULD NOT COPY SOURCE NOTE","birth_date":"1900-01-01","wedding_anniversary":"1900-01-02","avatar_url":"https://example.invalid/wrong-three.png"},
    {"id":"eaa50000-0000-0000-0000-000000000003","phase2_person_id":"eaa40000-0000-0000-0000-000000000004","full_name":"Synthetic regroup person four","phone":"01077778888","group_id":"eaa30000-0000-0000-0000-000000000003","family_name":"SHOULD NOT REPLACE FOUR","spouse_name":"SHOULD NOT REPLACE FOUR","children_info":"SHOULD NOT REPLACE FOUR","notes":"SHOULD NOT REPLACE FOUR","birth_date":"1901-01-01","wedding_anniversary":"1901-01-02","avatar_url":"https://example.invalid/wrong-four.png"},
    {"id":"eaa50000-0000-0000-0000-000000000004","phase2_person_id":"eaa40000-0000-0000-0000-000000000005","full_name":"Synthetic regroup person five","phone":"01099990000","group_id":"eaa30000-0000-0000-0000-000000000003","family_name":"SHOULD NOT REPLACE FIVE","spouse_name":"SHOULD NOT REPLACE FIVE","children_info":"SHOULD NOT REPLACE FIVE","notes":"SHOULD NOT REPLACE FIVE","birth_date":"1902-01-01","wedding_anniversary":"1902-01-02","avatar_url":"https://example.invalid/wrong-five.png"}
  ]'::jsonb
);

DO $regroup_assertions$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000003'
      AND department_id = 'eaa20000-0000-0000-0000-000000000003'
      AND family_name IS NULL
      AND spouse_name IS NULL
      AND children_info IS NULL
      AND notes IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: regrouping new person did not start with blank destination detail';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.member_directory
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000003'
      AND department_id = 'eaa20000-0000-0000-0000-000000000003'
      AND family_name IS NULL
      AND spouse_name IS NULL
      AND children_info IS NULL
      AND notes IS NULL
      AND birth_date = DATE '1982-09-10'
      AND wedding_anniversary = DATE '2003-11-12'
      AND avatar_url = 'https://example.invalid/person-three.png'
  ) THEN
    RAISE EXCEPTION 'FAIL: regrouping projection did not use canonical person basics';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000004'
      AND department_id = 'eaa20000-0000-0000-0000-000000000003'
      AND family_name = 'Synthetic regroup canonical family four'
      AND spouse_name = 'Synthetic regroup canonical spouse four'
      AND children_info = 'Synthetic regroup canonical children four'
      AND notes = 'Synthetic regroup canonical note four'
  ) THEN
    RAISE EXCEPTION 'FAIL: same-department regroup detail was overwritten';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000005'
      AND department_id = 'eaa20000-0000-0000-0000-000000000003'
      AND family_name IS NULL
      AND spouse_name IS NULL
      AND children_info IS NULL
      AND notes IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: existing same-department person did not receive an empty canonical detail row';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.member_directory
    WHERE id = 'eaa50000-0000-0000-0000-000000000003'
      AND group_name = 'Synthetic regroup new group'
      AND family_name = 'Synthetic target family four'
      AND spouse_name = 'Synthetic target spouse four'
      AND children_info = 'Synthetic target children four'
      AND notes = 'Synthetic target note four'
  ) THEN
    RAISE EXCEPTION 'FAIL: same-department member_directory projection was not preserved';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000003'
      AND department_id = 'eaa20000-0000-0000-0000-000000000003'
      AND (family_name LIKE 'Synthetic canonical source%' OR notes LIKE 'Synthetic canonical source%')
  ) THEN
    RAISE EXCEPTION 'FAIL: regrouping copied source department detail';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000003'
      AND department_id = 'eaa20000-0000-0000-0000-000000000001'
      AND family_name = 'Synthetic canonical source family three'
      AND spouse_name = 'Synthetic canonical source spouse three'
      AND children_info = 'Synthetic canonical source children three'
      AND notes = 'Synthetic canonical source note three'
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.member_directory
    WHERE id = 'eaa50000-0000-0000-0000-000000000006'
      AND department_id = 'eaa20000-0000-0000-0000-000000000001'
      AND family_name = 'Synthetic source family three'
      AND spouse_name = 'Synthetic source spouse three'
      AND children_info = 'Synthetic source children three'
      AND notes = 'Synthetic source note three'
  ) THEN
    RAISE EXCEPTION 'FAIL: source department detail or projection changed during regrouping';
  END IF;

  IF EXISTS (
    (SELECT * FROM regroup_source_membership_before
     EXCEPT
     SELECT id, person_id, church_id, department_id, group_id, starts_at, ends_at, status
     FROM public.memberships
     WHERE legacy_member_directory_id = 'eaa50000-0000-0000-0000-000000000006')
    UNION ALL
    (SELECT id, person_id, church_id, department_id, group_id, starts_at, ends_at, status
     FROM public.memberships
     WHERE legacy_member_directory_id = 'eaa50000-0000-0000-0000-000000000006'
     EXCEPT
     SELECT * FROM regroup_source_membership_before)
  ) THEN
    RAISE EXCEPTION 'FAIL: regrouping changed source membership history';
  END IF;

  RAISE NOTICE 'PASS: regrouping preserves existing details and creates blank destination details';
END
$regroup_assertions$;

SELECT *
FROM public.save_regrouping_memberships_unchecked(
  'eaa10000-0000-0000-0000-000000000001',
  'eaa20000-0000-0000-0000-000000000004',
  '[{"id":"eaa30000-0000-0000-0000-000000000005","name":"Synthetic season group","color_hex":"#654321","plan_status":"active","starts_week_date":"2027-02-01"}]'::jsonb,
  '[{"id":"eaa50000-0000-0000-0000-000000000005","phase2_person_id":"eaa40000-0000-0000-0000-000000000006","full_name":"Synthetic season person six","phone":"01022223333","group_id":"eaa30000-0000-0000-0000-000000000005","family_name":"SHOULD NOT COPY SEASON SOURCE","spouse_name":"SHOULD NOT COPY SEASON SOURCE","children_info":"SHOULD NOT COPY SEASON SOURCE","notes":"SHOULD NOT COPY SEASON SOURCE","birth_date":"1903-01-01","wedding_anniversary":"1903-01-02","avatar_url":"https://example.invalid/wrong-six.png","starts_week_date":"2027-02-01"}]'::jsonb,
  DATE '2027-02-01'
);

DO $effective_assertions$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.person_department_details
    WHERE person_id = 'eaa40000-0000-0000-0000-000000000006'
      AND department_id = 'eaa20000-0000-0000-0000-000000000004'
      AND family_name IS NULL
      AND spouse_name IS NULL
      AND children_info IS NULL
      AND notes IS NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: effective-week regrouping did not create blank canonical detail';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.member_directory
    WHERE id = 'eaa50000-0000-0000-0000-000000000005'
      AND family_name IS NULL
      AND spouse_name IS NULL
      AND children_info IS NULL
      AND notes IS NULL
      AND birth_date = DATE '1985-06-18'
      AND wedding_anniversary = DATE '2006-07-19'
      AND avatar_url = 'https://example.invalid/person-six.png'
  ) THEN
    RAISE EXCEPTION 'FAIL: effective-week projection copied details or missed canonical person basics';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.memberships
    WHERE legacy_member_directory_id = 'eaa50000-0000-0000-0000-000000000005'
      AND status = 'active'
      AND (starts_at AT TIME ZONE 'Asia/Seoul')::date = DATE '2027-02-01'
  ) THEN
    RAISE EXCEPTION 'FAIL: effective-week membership period was not retained';
  END IF;

  RAISE NOTICE 'PASS: effective-week overload delegates canonical detail behavior without source copy';
END
$effective_assertions$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
