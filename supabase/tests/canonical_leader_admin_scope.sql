-- Synthetic, rollback-only verification for
-- supabase/candidates/account_admin_scopes.sql.
--
-- Apply the candidate to an isolated local clone first. The candidate's
-- backfill is checked against the pre-fixture administrator set; all rows
-- created below are synthetic and are rolled back at the end.

\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

CREATE TEMP TABLE account_admin_scope_backfill_targets
ON COMMIT DROP AS
SELECT id, church_id
FROM public.profiles
WHERE role = 'admin'
  AND admin_status = 'approved'
  AND is_master IS NOT TRUE
  AND church_id IS NOT NULL;

DO $verify$
DECLARE
  v_missing bigint;
BEGIN
  SELECT count(*)
  INTO v_missing
  FROM account_admin_scope_backfill_targets target
  WHERE NOT EXISTS (
    SELECT 1
    FROM public.account_admin_scopes scope
    WHERE scope.account_id = target.id
      AND scope.church_id = target.church_id
      AND scope.scope_role = 'church_admin'
      AND scope.department_id IS NULL
      AND scope.status = 'active'
  );
  IF v_missing <> 0 THEN
    RAISE EXCEPTION 'FAIL: % pre-existing approved administrators lack the explicit church_admin backfill.', v_missing;
  END IF;
END
$verify$;

INSERT INTO public.churches(id, name)
VALUES
  ('fa900000-0000-0000-0000-000000000001', 'Synthetic scope church A'),
  ('fa900000-0000-0000-0000-000000000002', 'Synthetic scope church B');

INSERT INTO public.departments(id, church_id, name)
VALUES
  ('fb900000-0000-0000-0000-000000000001', 'fa900000-0000-0000-0000-000000000001', 'Synthetic scope department A1'),
  ('fb900000-0000-0000-0000-000000000002', 'fa900000-0000-0000-0000-000000000001', 'Synthetic scope department A2'),
  ('fb900000-0000-0000-0000-000000000003', 'fa900000-0000-0000-0000-000000000002', 'Synthetic scope department B1');

INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES
  ('fc900000-0000-0000-0000-000000000001', 'scope-actor@example.invalid', '{"full_name":"Synthetic scope actor"}'),
  ('fc900000-0000-0000-0000-000000000002', 'scope-support@example.invalid', '{"full_name":"Synthetic scope support"}'),
  ('fc900000-0000-0000-0000-000000000003', 'scope-pastor@example.invalid', '{"full_name":"Synthetic scope pastor"}'),
  ('fc900000-0000-0000-0000-000000000004', 'scope-officer@example.invalid', '{"full_name":"Synthetic scope officer"}'),
  ('fc900000-0000-0000-0000-000000000005', 'scope-pending@example.invalid', '{"full_name":"Synthetic scope pending"}'),
  ('fc900000-0000-0000-0000-000000000006', 'scope-cross-church@example.invalid', '{"full_name":"Synthetic scope cross church"}'),
  ('fc900000-0000-0000-0000-000000000007', 'scope-master@example.invalid', '{"full_name":"Synthetic scope master"}')
ON CONFLICT (id) DO NOTHING;

-- Supabase's auth trigger creates profiles for these accounts. Updating the
-- generated rows avoids a duplicate profiles INSERT in local clones.
UPDATE public.profiles
SET church_id = 'fa900000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_master = false
WHERE id IN (
  'fc900000-0000-0000-0000-000000000001',
  'fc900000-0000-0000-0000-000000000002',
  'fc900000-0000-0000-0000-000000000003',
  'fc900000-0000-0000-0000-000000000004'
);

UPDATE public.profiles
SET church_id = 'fa900000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'pending',
    is_master = false
WHERE id = 'fc900000-0000-0000-0000-000000000005';

UPDATE public.profiles
SET church_id = 'fa900000-0000-0000-0000-000000000002',
    role = 'admin',
    admin_status = 'approved',
    is_master = false
WHERE id = 'fc900000-0000-0000-0000-000000000006';

UPDATE public.profiles
SET church_id = 'fa900000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_master = true
WHERE id = 'fc900000-0000-0000-0000-000000000007';

DO $verify$
BEGIN
  IF (SELECT count(*) FROM public.profiles WHERE id IN (
    'fc900000-0000-0000-0000-000000000001',
    'fc900000-0000-0000-0000-000000000002',
    'fc900000-0000-0000-0000-000000000003',
    'fc900000-0000-0000-0000-000000000004',
    'fc900000-0000-0000-0000-000000000005',
    'fc900000-0000-0000-0000-000000000006',
    'fc900000-0000-0000-0000-000000000007'
  )) <> 7 THEN
    RAISE EXCEPTION 'FAIL: synthetic auth profile fixture was not created by the local auth setup.';
  END IF;
END
$verify$;

CREATE TEMP TABLE account_admin_scope_ids (
  label text PRIMARY KEY,
  id uuid NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON account_admin_scope_ids TO authenticated, service_role;

-- The service role represents the trusted server path. Client roles use the
-- same RPCs below, so no direct table write is needed for fixture setup.
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000001","role":"service_role"}',true);
DO $fixture$
DECLARE
  v_scope public.account_admin_scopes;
BEGIN
  SELECT * INTO v_scope
  FROM public.grant_account_admin_scope(
    'fc900000-0000-0000-0000-000000000001',
    'fa900000-0000-0000-0000-000000000001',
    'church_admin',
    NULL
  );
  INSERT INTO account_admin_scope_ids VALUES ('actor_church_admin', v_scope.id);

  SELECT * INTO v_scope
  FROM public.grant_account_admin_scope(
    'fc900000-0000-0000-0000-000000000002',
    'fa900000-0000-0000-0000-000000000001',
    'church_admin',
    NULL
  );
  INSERT INTO account_admin_scope_ids VALUES ('support_church_admin', v_scope.id);

  SELECT * INTO v_scope
  FROM public.grant_account_admin_scope(
    'fc900000-0000-0000-0000-000000000003',
    'fa900000-0000-0000-0000-000000000001',
    'department_pastor',
    'fb900000-0000-0000-0000-000000000001'
  );
  INSERT INTO account_admin_scope_ids VALUES ('pastor_department_a1', v_scope.id);

  SELECT * INTO v_scope
  FROM public.grant_account_admin_scope(
    'fc900000-0000-0000-0000-000000000004',
    'fa900000-0000-0000-0000-000000000001',
    'department_officer',
    'fb900000-0000-0000-0000-000000000002'
  );
  INSERT INTO account_admin_scope_ids VALUES ('officer_department_a2', v_scope.id);
END
$fixture$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ BEGIN
 IF NOT public.check_group_leader_permission('fa900000-0000-0000-0000-000000000001','fb900000-0000-0000-0000-000000000001','Synthetic group') THEN
 RAISE EXCEPTION 'Assigned pastor cannot manage own department'; END IF;
 IF public.check_group_leader_permission('fa900000-0000-0000-0000-000000000001','fb900000-0000-0000-0000-000000000002','Synthetic group') THEN
 RAISE EXCEPTION 'Pastor can manage unassigned department'; END IF;
 IF public.check_group_leader_permission('fa900000-0000-0000-0000-000000000002','fb900000-0000-0000-0000-000000000003','Synthetic group') THEN
 RAISE EXCEPTION 'Pastor can cross churches'; END IF;
 RAISE NOTICE 'PASS: member write permission respects explicit department scopes';
END $$;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ BEGIN
 IF NOT public.check_group_leader_permission('fa900000-0000-0000-0000-000000000001','fb900000-0000-0000-0000-000000000002','Synthetic group') THEN
 RAISE EXCEPTION 'Full church administrator cannot manage own church'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
