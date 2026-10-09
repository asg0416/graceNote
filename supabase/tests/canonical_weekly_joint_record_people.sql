-- Synthetic regression for canonical_weekly_joint_record_people.sql.
-- Run only after the candidate on the isolated local clone. The complete
-- fixture is transactional and rolls back. No DEV or remote database access.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'Asia/Seoul';
GRANT USAGE ON SCHEMA public, auth TO authenticated, service_role;

DO $preflight$
DECLARE
  v_save text;
  v_validate text;
  v_acl text;
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.weekly_joint_groups') IS NULL
     OR to_regclass('public.attendance') IS NULL
     OR to_regclass('public.prayer_entries') IS NULL THEN
    RAISE EXCEPTION 'FAIL: canonical weekly joint tables are missing';
  END IF;

  SELECT pg_get_functiondef('public.save_weekly_joint_group_records(uuid,jsonb,jsonb)'::regprocedure)
    INTO v_save;
  SELECT pg_get_functiondef('public.validate_weekly_joint_record_context()'::regprocedure)
    INTO v_validate;

  IF position('public.member_directory' IN lower(v_save)) > 0
     OR position('public.member_directory' IN lower(v_validate)) > 0
     OR v_save ~* 'public[.]member_profiles|public[.]group_members'
     OR v_validate ~* 'public[.]member_profiles|public[.]group_members' THEN
    RAISE EXCEPTION 'FAIL: weekly joint writer still directly reads retired sources';
  END IF;
  IF position('public.people' IN lower(v_save)) = 0
     OR position('public.memberships' IN lower(v_save)) = 0
     OR position('public.memberships' IN lower(v_validate)) = 0
     OR position('legacy_member_directory_id' IN lower(v_save)) = 0
     OR position('legacy_member_directory_id' IN lower(v_validate)) = 0 THEN
    RAISE EXCEPTION 'FAIL: canonical people/membership pointer source missing';
  END IF;
  IF position('incoming.directory_member_id is null' IN lower(v_save)) = 0
     OR position('is distinct from new.directory_member_id' IN lower(v_validate)) = 0 THEN
    RAISE EXCEPTION 'FAIL: canonical-only pointer contract missing';
  END IF;
  IF position('existing.person_id = incoming.person_id' IN lower(v_save)) = 0
     OR position('existing.directory_member_id = incoming.directory_member_id' IN lower(v_save)) = 0 THEN
    RAISE EXCEPTION 'FAIL: person/pointer copy protection missing';
  END IF;
  IF position('on conflict (week_id, person_id, recorded_group_id)' IN lower(v_save)) = 0
     OR position('recorded_group_id = excluded.recorded_group_id' IN lower(v_save)) = 0
     OR position('recorded_department_id = excluded.recorded_department_id' IN lower(v_save)) = 0
     OR position('weekly_joint_group_id = excluded.weekly_joint_group_id' IN lower(v_save)) = 0
     OR position('can_manage_group_week_record_submission' IN lower(v_save)) = 0
     OR position('draft' IN lower(v_save)) = 0
     OR position('published' IN lower(v_save)) = 0 THEN
    RAISE EXCEPTION 'FAIL: key, ownership, authority, or draft contract missing';
  END IF;

  IF NOT has_function_privilege('authenticated', 'public.save_weekly_joint_group_records(uuid,jsonb,jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.save_weekly_joint_group_records(uuid,jsonb,jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.validate_weekly_joint_record_context()', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.validate_weekly_joint_record_context()', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: function grants changed';
  END IF;
  IF has_function_privilege('anon', 'public.save_weekly_joint_group_records(uuid,jsonb,jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.validate_weekly_joint_record_context()', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: anonymous execution unexpectedly allowed';
  END IF;

  RAISE NOTICE 'PASS: canonical writer preflight, signatures, keys, grants, and authority markers are intact.';
END
$preflight$;

INSERT INTO public.churches(id, name)
VALUES ('c9100000-0000-0000-0000-000000000001', '합성 합조 정본 교회');

INSERT INTO public.departments(id, church_id, name)
VALUES ('c9200000-0000-0000-0000-000000000001', 'c9100000-0000-0000-0000-000000000001', '합성 합조 정본 부서');

INSERT INTO public.groups(id, church_id, department_id, name, active_from, ended_at, is_active)
VALUES
  ('c9300000-0000-0000-0000-000000000001', 'c9100000-0000-0000-0000-000000000001', 'c9200000-0000-0000-0000-000000000001', '합성 A조', current_date - 14, NULL, true),
  ('c9300000-0000-0000-0000-000000000002', 'c9100000-0000-0000-0000-000000000001', 'c9200000-0000-0000-0000-000000000001', '합성 B조', current_date - 14, NULL, true);

INSERT INTO public.weeks(id, church_id, week_date, is_active)
VALUES (
  'c9400000-0000-0000-0000-000000000001',
  'c9100000-0000-0000-0000-000000000001',
  current_date - extract(dow from current_date)::integer,
  true
);

INSERT INTO public.people(id, church_id, display_name, normalized_phone)
VALUES
  ('c9500000-0000-0000-0000-000000000001', 'c9100000-0000-0000-0000-000000000001', '합성 legacy 조원', '01099000001'),
  ('c9500000-0000-0000-0000-000000000002', 'c9100000-0000-0000-0000-000000000001', '합성 canonical 조원', '01099000002'),
  ('c9500000-0000-0000-0000-000000000003', 'c9100000-0000-0000-0000-000000000001', '합성 copy 차단 조원', '01099000003'),
  ('c9500000-0000-0000-0000-000000000010', 'c9100000-0000-0000-0000-000000000001', '합성 관리자', '01099000010');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES (
  'c9600000-0000-0000-0000-000000000001',
  'canonical-weekly-joint-admin@example.invalid',
  '{"full_name":"합성 관리자"}'
)
ON CONFLICT (id) DO NOTHING;

-- The auth trigger creates the profile row. Update it rather than inserting a
-- duplicate profile, and make the fixture an explicit master for RPC access.
UPDATE public.profiles
SET church_id = 'c9100000-0000-0000-0000-000000000001',
    department_id = 'c9200000-0000-0000-0000-000000000001',
    person_id = 'c9500000-0000-0000-0000-000000000010',
    full_name = '합성 관리자',
    role = 'master',
    admin_status = 'approved',
    is_master = true,
    is_onboarding_complete = true
WHERE id = 'c9600000-0000-0000-0000-000000000001';

-- This legacy row exists only to supply one membership compatibility pointer.
-- The candidate never reads its label, account, or department fields.
INSERT INTO public.member_directory(
  id, church_id, department_id, full_name, group_name, role_in_group,
  person_id, is_active, joined_at
)
VALUES (
  'c9700000-0000-0000-0000-000000000001',
  'c9100000-0000-0000-0000-000000000001',
  'c9200000-0000-0000-0000-000000000001',
  'legacy label must not be read',
  '합성 B조',
  'member',
  'c9500000-0000-0000-0000-000000000001',
  true,
  now() - interval '14 days'
);

-- The directory trigger creates the pointed B membership. The other two B
-- memberships are canonical-only and therefore have a NULL legacy pointer.
INSERT INTO public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
)
VALUES
  ('c9800000-0000-0000-0000-000000000002', 'c9500000-0000-0000-0000-000000000002', 'c9100000-0000-0000-0000-000000000001', 'c9200000-0000-0000-0000-000000000001', 'c9300000-0000-0000-0000-000000000002', 'member', 'active', now() - interval '14 days', NULL, NULL),
  ('c9800000-0000-0000-0000-000000000003', 'c9500000-0000-0000-0000-000000000003', 'c9100000-0000-0000-0000-000000000001', 'c9200000-0000-0000-0000-000000000001', 'c9300000-0000-0000-0000-000000000002', 'member', 'active', now() - interval '14 days', NULL, NULL);

INSERT INTO public.weekly_joint_groups(
  id, church_id, department_id, week_id, acting_group_id, source_group_id,
  created_by
)
VALUES (
  'c9900000-0000-0000-0000-000000000001',
  'c9100000-0000-0000-0000-000000000001',
  'c9200000-0000-0000-0000-000000000001',
  'c9400000-0000-0000-0000-000000000001',
  'c9300000-0000-0000-0000-000000000001',
  'c9300000-0000-0000-0000-000000000002',
  'c9600000-0000-0000-0000-000000000001'
);

SELECT set_config(
  'request.jwt.claims',
  '{"sub":"c9600000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
SET LOCAL ROLE authenticated;

DO $fixture_check$
DECLARE
  v_legacy_membership uuid;
  v_count integer;
BEGIN
  SELECT m.id INTO v_legacy_membership
  FROM public.memberships m
  WHERE m.legacy_member_directory_id = 'c9700000-0000-0000-0000-000000000001'
    AND m.person_id = 'c9500000-0000-0000-0000-000000000001'
    AND m.group_id = 'c9300000-0000-0000-0000-000000000002';
  IF v_legacy_membership IS NULL THEN
    RAISE EXCEPTION 'FAIL: synthetic legacy membership pointer was not created';
  END IF;
  SELECT count(*) INTO v_count
  FROM public.memberships m
  WHERE m.group_id = 'c9300000-0000-0000-0000-000000000002'
    AND m.person_id IN (
      'c9500000-0000-0000-0000-000000000001',
      'c9500000-0000-0000-0000-000000000002',
      'c9500000-0000-0000-0000-000000000003'
    )
    AND m.status = 'active';
  IF v_count <> 3 THEN
    RAISE EXCEPTION 'FAIL: expected three active source memberships, got %', v_count;
  END IF;
END
$fixture_check$;

DO $save$
DECLARE
  v_legacy_membership uuid;
  v_count integer;
  v_null_directory integer;
  v_source_group uuid;
  v_recorded_group uuid;
  v_source_department uuid;
  v_rejected boolean := false;
BEGIN
  SELECT m.id INTO v_legacy_membership
  FROM public.memberships m
  WHERE m.legacy_member_directory_id = 'c9700000-0000-0000-0000-000000000001'
    AND m.person_id = 'c9500000-0000-0000-0000-000000000001'
    AND m.group_id = 'c9300000-0000-0000-0000-000000000002';

  PERFORM public.save_weekly_joint_group_records(
    'c9900000-0000-0000-0000-000000000001',
    jsonb_build_array(
      jsonb_build_object(
        'directory_member_id', 'c9700000-0000-0000-0000-000000000001',
        'person_id', 'c9500000-0000-0000-0000-000000000001',
        'membership_id', v_legacy_membership,
        'status', 'present'
      ),
      jsonb_build_object(
        'directory_member_id', NULL,
        'person_id', 'c9500000-0000-0000-0000-000000000002',
        'membership_id', 'c9800000-0000-0000-0000-000000000002',
        'status', 'absent'
      ),
      jsonb_build_object(
        'directory_member_id', NULL,
        'person_id', 'c9500000-0000-0000-0000-000000000003',
        'membership_id', 'c9800000-0000-0000-0000-000000000003',
        'status', 'late'
      )
    ),
    jsonb_build_array(
      jsonb_build_object(
        'directory_member_id', NULL,
        'person_id', 'c9500000-0000-0000-0000-000000000002',
        'membership_id', 'c9800000-0000-0000-0000-000000000002',
        'content', 'canonical-only 기도 제목',
        'status', 'draft'
      )
    )
  );

  SELECT count(*), count(*) FILTER (WHERE directory_member_id IS NULL)
    INTO v_count, v_null_directory
  FROM public.attendance
  WHERE weekly_joint_group_id = 'c9900000-0000-0000-0000-000000000001';
  IF v_count <> 3 OR v_null_directory <> 2 THEN
    RAISE EXCEPTION 'FAIL: legacy/canonical-only attendance rows were not written (count %, null directory %)', v_count, v_null_directory;
  END IF;

  SELECT group_id, recorded_group_id, recorded_department_id
    INTO v_source_group, v_recorded_group, v_source_department
  FROM public.attendance
  WHERE weekly_joint_group_id = 'c9900000-0000-0000-0000-000000000001'
    AND person_id = 'c9500000-0000-0000-0000-000000000002';
  IF v_source_group <> 'c9300000-0000-0000-0000-000000000002'
     OR v_recorded_group <> 'c9300000-0000-0000-0000-000000000002'
     OR v_source_department <> 'c9200000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: canonical-only attendance lost source B identity';
  END IF;

  SELECT count(*) INTO v_count
  FROM public.prayer_entries
  WHERE weekly_joint_group_id = 'c9900000-0000-0000-0000-000000000001'
    AND person_id = 'c9500000-0000-0000-0000-000000000002'
    AND directory_member_id IS NULL
    AND status = 'draft';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL: canonical-only prayer draft was not written';
  END IF;

  -- Ordinary B editing preserves the historical source context.
  UPDATE public.prayer_entries
  SET content = 'B가 수정한 canonical-only 기도 제목입니다.'
  WHERE weekly_joint_group_id = 'c9900000-0000-0000-0000-000000000001'
    AND person_id = 'c9500000-0000-0000-0000-000000000002';
  SELECT group_id, recorded_group_id, recorded_department_id
    INTO v_source_group, v_recorded_group, v_source_department
  FROM public.prayer_entries
  WHERE weekly_joint_group_id = 'c9900000-0000-0000-0000-000000000001'
    AND person_id = 'c9500000-0000-0000-0000-000000000002';
  IF v_source_group <> 'c9300000-0000-0000-0000-000000000002'
     OR v_recorded_group <> 'c9300000-0000-0000-0000-000000000002'
     OR v_source_department <> 'c9200000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: B edit changed historical source context';
  END IF;

  -- A/B or any other caller cannot rewrite a B row into A ownership.
  BEGIN
    UPDATE public.attendance
    SET group_id = 'c9300000-0000-0000-0000-000000000001',
        recorded_group_id = 'c9300000-0000-0000-0000-000000000001'
    WHERE weekly_joint_group_id = 'c9900000-0000-0000-0000-000000000001'
      AND person_id = 'c9500000-0000-0000-0000-000000000002';
  EXCEPTION WHEN OTHERS THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'FAIL: B ownership rewrite was accepted';
  END IF;
END
$save$;

-- Create a pre-existing same-week prayer row in A for the canonical-only
-- person. A later attempt to submit that person through B must be rejected by
-- person identity even though both directory pointers are NULL.
INSERT INTO public.prayer_entries(
  week_id, group_id, directory_member_id, content, status,
  person_id, membership_id, recorded_group_id, recorded_department_id
)
VALUES (
  'c9400000-0000-0000-0000-000000000001',
  'c9300000-0000-0000-0000-000000000001',
  NULL,
  'A조에 이미 기록된 canonical-only 기도',
  'published',
  'c9500000-0000-0000-0000-000000000003',
  'c9800000-0000-0000-0000-000000000003',
  'c9300000-0000-0000-0000-000000000001',
  'c9200000-0000-0000-0000-000000000001'
);

DO $copy_guard$
DECLARE
  v_legacy_membership uuid;
  v_rejected boolean := false;
  v_count integer;
BEGIN
  SELECT m.id INTO v_legacy_membership
  FROM public.memberships m
  WHERE m.legacy_member_directory_id = 'c9700000-0000-0000-0000-000000000001'
    AND m.person_id = 'c9500000-0000-0000-0000-000000000001'
    AND m.group_id = 'c9300000-0000-0000-0000-000000000002';
  BEGIN
    PERFORM public.save_weekly_joint_group_records(
      'c9900000-0000-0000-0000-000000000001',
      jsonb_build_array(
        jsonb_build_object('directory_member_id', 'c9700000-0000-0000-0000-000000000001', 'person_id', 'c9500000-0000-0000-0000-000000000001', 'membership_id', v_legacy_membership, 'status', 'present'),
        jsonb_build_object('directory_member_id', NULL, 'person_id', 'c9500000-0000-0000-0000-000000000002', 'membership_id', 'c9800000-0000-0000-0000-000000000002', 'status', 'absent'),
        jsonb_build_object('directory_member_id', NULL, 'person_id', 'c9500000-0000-0000-0000-000000000003', 'membership_id', 'c9800000-0000-0000-0000-000000000003', 'status', 'late')
      ),
      jsonb_build_array(
        jsonb_build_object('directory_member_id', NULL, 'person_id', 'c9500000-0000-0000-0000-000000000003', 'membership_id', 'c9800000-0000-0000-0000-000000000003', 'content', 'B로 복사되면 안 되는 기도', 'status', 'published')
      )
    );
  EXCEPTION WHEN OTHERS THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'FAIL: canonical person copy from A to B was accepted';
  END IF;
  SELECT count(*) INTO v_count
  FROM public.prayer_entries
  WHERE weekly_joint_group_id = 'c9900000-0000-0000-0000-000000000001'
    AND person_id = 'c9500000-0000-0000-0000-000000000003';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL: rejected copy attempt partially inserted a B prayer';
  END IF;
END
$copy_guard$;

RESET ROLE;
ROLLBACK;
