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

-- A full church administrator can manage all departments in that church and
-- can inspect its scope history, but cannot cross the church boundary.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $authorized$
DECLARE
  v_same_church_rows bigint;
  v_cross_church_rows bigint;
  v_existing_id uuid;
  v_idempotent_id uuid;
  v_scope public.account_admin_scopes;
BEGIN
  IF NOT public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    'fb900000-0000-0000-0000-000000000001'
  ) OR NOT public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    'fb900000-0000-0000-0000-000000000002'
  ) OR NOT public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: full church administrator lost its same-church management scope.';
  END IF;
  IF public.can_manage_department(
    'fa900000-0000-0000-0000-000000000002',
    'fb900000-0000-0000-0000-000000000003'
  ) OR public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    '00000000-0000-0000-0000-000000000099'
  ) THEN
    RAISE EXCEPTION 'FAIL: full church administrator crossed a church or unknown department boundary.';
  END IF;
  IF NOT public.is_admin_approved('fa900000-0000-0000-0000-000000000001')
     OR public.is_admin_approved('fa900000-0000-0000-0000-000000000002') THEN
    RAISE EXCEPTION 'FAIL: existing is_admin_approved church semantics changed.';
  END IF;

  SELECT count(*) INTO v_same_church_rows
  FROM public.account_admin_scopes
  WHERE church_id = 'fa900000-0000-0000-0000-000000000001';
  SELECT count(*) INTO v_cross_church_rows
  FROM public.account_admin_scopes
  WHERE church_id = 'fa900000-0000-0000-0000-000000000002';
  IF v_same_church_rows <> 4 OR v_cross_church_rows <> 0 THEN
    RAISE EXCEPTION 'FAIL: scope history RLS exposed the wrong church or hid the managed church.';
  END IF;

  SELECT id INTO v_existing_id
  FROM account_admin_scope_ids
  WHERE label = 'pastor_department_a1';
  SELECT * INTO v_scope
  FROM public.grant_account_admin_scope(
    'fc900000-0000-0000-0000-000000000003',
    'fa900000-0000-0000-0000-000000000001',
    'department_pastor',
    'fb900000-0000-0000-0000-000000000001'
  );
  v_idempotent_id := v_scope.id;
  IF v_idempotent_id IS DISTINCT FROM v_existing_id THEN
    RAISE EXCEPTION 'FAIL: repeated scope grant was not idempotent.';
  END IF;

  SELECT * INTO v_scope
  FROM public.grant_account_admin_scope(
    'fc900000-0000-0000-0000-000000000003',
    'fa900000-0000-0000-0000-000000000001',
    'department_pastor',
    'fb900000-0000-0000-0000-000000000002'
  );
  INSERT INTO account_admin_scope_ids VALUES ('pastor_department_a2', v_scope.id);

  RAISE NOTICE 'PASS: full administrator is church-scoped, department-aware, and grant idempotent.';
END
$authorized$;

DO $rejection$
BEGIN
  BEGIN
    PERFORM public.grant_account_admin_scope(
      'fc900000-0000-0000-0000-000000000005',
      'fa900000-0000-0000-0000-000000000001',
      'department_officer',
      'fb900000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: pending target received an administrator scope.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: pending administrator target was rejected.';
  END;

  BEGIN
    PERFORM public.grant_account_admin_scope(
      'fc900000-0000-0000-0000-000000000006',
      'fa900000-0000-0000-0000-000000000001',
      'church_admin',
      NULL
    );
    RAISE EXCEPTION 'FAIL: cross-church account received a scope.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: cross-church account target was rejected.';
  END;

  BEGIN
    PERFORM public.grant_account_admin_scope(
      'fc900000-0000-0000-0000-000000000003',
      'fa900000-0000-0000-0000-000000000001',
      'department_pastor',
      'fb900000-0000-0000-0000-000000000003'
    );
    RAISE EXCEPTION 'FAIL: department from another church was accepted.';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: cross-church department combination was rejected.';
  END;

  BEGIN
    PERFORM public.grant_account_admin_scope(
      'fc900000-0000-0000-0000-000000000003',
      'fa900000-0000-0000-0000-000000000001',
      'church_admin',
      'fb900000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: church_admin accepted an attached department.';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: church-wide and department scope shapes are enforced.';
  END;

  BEGIN
    PERFORM public.grant_account_admin_scope(
      'fc900000-0000-0000-0000-000000000007',
      'fa900000-0000-0000-0000-000000000001',
      'church_admin',
      NULL
    );
    RAISE EXCEPTION 'FAIL: master received a redundant local scope.';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: master remains global without a redundant local scope.';
  END;
END
$rejection$;

-- A department role is limited to its own department, cannot grant/revoke,
-- and can see its own history only through the table's RLS policy.
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $department$
DECLARE
  v_own_rows bigint;
  v_other_rows bigint;
BEGIN
  IF NOT public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    'fb900000-0000-0000-0000-000000000001'
  ) OR NOT public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    'fb900000-0000-0000-0000-000000000002'
  ) OR public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    NULL
  ) THEN
    RAISE EXCEPTION 'FAIL: department pastor scope escaped its department or became church-wide.';
  END IF;
  SELECT count(*) INTO v_own_rows
  FROM public.account_admin_scopes
  WHERE account_id = 'fc900000-0000-0000-0000-000000000003';
  SELECT count(*) INTO v_other_rows
  FROM public.account_admin_scopes
  WHERE account_id <> 'fc900000-0000-0000-0000-000000000003';
  IF v_own_rows <> 2 OR v_other_rows <> 0 THEN
    RAISE EXCEPTION 'FAIL: department role scope-history RLS exposed another account.';
  END IF;

  BEGIN
    PERFORM public.grant_account_admin_scope(
      'fc900000-0000-0000-0000-000000000004',
      'fa900000-0000-0000-0000-000000000001',
      'department_officer',
      'fb900000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'FAIL: department pastor changed an administrator scope.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: department role cannot grant administrator scopes.';
  END;

  BEGIN
    PERFORM public.revoke_account_admin_scope(
      (SELECT id FROM account_admin_scope_ids WHERE label = 'officer_department_a2')
    );
    RAISE EXCEPTION 'FAIL: department pastor revoked another scope.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: department role cannot revoke administrator scopes.';
  END;
END
$department$;

SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000004","role":"authenticated"}',true);
DO $officer$
BEGIN
  IF NOT public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    'fb900000-0000-0000-0000-000000000002'
  ) OR public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    'fb900000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: department officer scope escaped or lost its department.';
  END IF;
  RAISE NOTICE 'PASS: department officer scope is limited to its assigned department.';
END
$officer$;

-- Direct client writes are unavailable; all changes go through the guarded
-- RPCs. The account-erasure trigger is checked separately by metadata below.
DO $direct_write$
BEGIN
  BEGIN
    INSERT INTO public.account_admin_scopes(
      account_id, church_id, scope_role, status
    ) VALUES (
      'fc900000-0000-0000-0000-000000000003',
      'fa900000-0000-0000-0000-000000000001',
      'church_admin',
      'active'
    );
    RAISE EXCEPTION 'FAIL: authenticated client wrote administrator scope directly.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated direct scope INSERT is denied.';
  END;
END
$direct_write$;
RESET ROLE;

-- A full church administrator can revoke a department scope; its access ends
-- immediately while the revoked history remains visible to the owner.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $revoke$
DECLARE
  v_scope public.account_admin_scopes;
BEGIN
  SELECT * INTO v_scope
  FROM public.revoke_account_admin_scope(
    (SELECT id FROM account_admin_scope_ids WHERE label = 'pastor_department_a1')
  );
  IF v_scope.status <> 'revoked' OR v_scope.revoked_at IS NULL OR v_scope.ends_at IS NULL THEN
    RAISE EXCEPTION 'FAIL: scope revocation did not retain an end audit.';
  END IF;
END
$revoke$;
RESET ROLE;

SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $revoked_access$
BEGIN
  IF public.can_manage_department(
    'fa900000-0000-0000-0000-000000000001',
    'fb900000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: revoked department scope still grants access.';
  END IF;
  IF (SELECT count(*) FROM public.account_admin_scopes WHERE account_id = 'fc900000-0000-0000-0000-000000000003') <> 2 THEN
    RAISE EXCEPTION 'FAIL: owner cannot inspect its retained revoked scope history.';
  END IF;
  RAISE NOTICE 'PASS: department scope revocation is immediate and history remains owner-visible.';
END
$revoked_access$;
RESET ROLE;

-- Remove the second full administrator through the actor, then prove that a
-- user cannot remove its last full scope without another full admin or master.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $last_admin$
BEGIN
  PERFORM public.revoke_account_admin_scope(
    (SELECT id FROM account_admin_scope_ids WHERE label = 'support_church_admin')
  );
END
$last_admin$;
RESET ROLE;

-- Temporarily disable the synthetic master to exercise the fail-closed branch.
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000007","role":"service_role"}',true);
UPDATE public.profiles SET is_master = false WHERE id = 'fc900000-0000-0000-0000-000000000007';
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $last_admin_guard$
BEGIN
  BEGIN
    PERFORM public.revoke_account_admin_scope(
      (SELECT id FROM account_admin_scope_ids WHERE label = 'actor_church_admin')
    );
    RAISE EXCEPTION 'FAIL: user removed its last church management scope.';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: last church management scope cannot be removed without support.';
  END;
END
$last_admin_guard$;
RESET ROLE;

-- Restore the synthetic master and verify global authority as an
-- authenticated account before using its trusted server path.
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000007","role":"service_role"}',true);
UPDATE public.profiles SET is_master = true WHERE id = 'fc900000-0000-0000-0000-000000000007';
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000007","role":"authenticated"}',true);
DO $master$
BEGIN
  IF NOT public.can_manage_department(
    'fa900000-0000-0000-0000-000000000002',
    'fb900000-0000-0000-0000-000000000003'
  ) THEN
    RAISE EXCEPTION 'FAIL: master lost global department authority.';
  END IF;
END
$master$;
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims','{"sub":"fc900000-0000-0000-0000-000000000007","role":"service_role"}',true);
DO $master_restore$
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
  IF v_scope.status <> 'active' THEN
    RAISE EXCEPTION 'FAIL: master could not restore a full administrator scope through the RPC.';
  END IF;
END
$master_restore$;
RESET ROLE;

DO $metadata$
DECLARE
  v_rls boolean;
  v_manual_rows bigint;
BEGIN
  SELECT relrowsecurity INTO v_rls
  FROM pg_class
  WHERE oid = 'public.account_admin_scopes'::regclass;
  IF NOT coalesce(v_rls, false) THEN
    RAISE EXCEPTION 'FAIL: administrator scope table RLS is disabled.';
  END IF;
  IF NOT has_table_privilege('authenticated', 'public.account_admin_scopes', 'SELECT')
     OR has_table_privilege('anon', 'public.account_admin_scopes', 'SELECT')
     OR has_table_privilege('authenticated', 'public.account_admin_scopes', 'INSERT')
     OR has_table_privilege('authenticated', 'public.account_admin_scopes', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.account_admin_scopes', 'DELETE') THEN
    RAISE EXCEPTION 'FAIL: administrator scope table privileges exceed the intended RLS/RPC boundary.';
  END IF;
  IF to_regprocedure('public.is_admin_approved(uuid)') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL
     OR to_regprocedure('public.grant_account_admin_scope(uuid,uuid,text,uuid)') IS NULL
     OR to_regprocedure('public.revoke_account_admin_scope(uuid)') IS NULL
     OR to_regprocedure('private.guard_account_admin_scope_erasure()') IS NULL THEN
    RAISE EXCEPTION 'FAIL: legacy authority or new scope helper is missing.';
  END IF;
  SELECT count(*) INTO v_manual_rows
  FROM public.account_admin_scopes
  WHERE grant_source = 'manual';
  RAISE NOTICE 'PASS: administrator scope RLS, client grants, legacy helper retention, and % synthetic manual scope rows verified.', v_manual_rows;
END
$metadata$;

ROLLBACK;
