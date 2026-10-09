-- Additive administrator scope candidate.
--
-- Existing is_admin_approved() behavior is deliberately untouched. Existing
-- approved church admins receive an explicit church_admin scope as a
-- backfill, while can_manage_department() is the new, department-aware
-- authority check for callers that have migrated to this model.
--
-- Apply only to an isolated local database. This candidate does not alter
-- existing global RLS callers; those callers are migrated separately by the
-- root integration work.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.account_admin_scopes') IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42710',
      MESSAGE = 'account_admin_scopes already exists; review the existing installation before applying this candidate.';
  END IF;
END
$guard$;

CREATE TABLE public.account_admin_scopes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL
    REFERENCES public.profiles(id) ON DELETE CASCADE,
  church_id uuid NOT NULL
    REFERENCES public.churches(id) ON DELETE CASCADE,
  department_id uuid,
  scope_role text NOT NULL
    CHECK (scope_role IN ('church_admin', 'department_pastor', 'department_officer')),
  status text NOT NULL DEFAULT 'active'
    CHECK (status IN ('active', 'revoked')),
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  granted_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  granted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  revoked_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  revoked_at timestamptz,
  grant_source text NOT NULL DEFAULT 'manual'
    CHECK (grant_source IN ('legacy_admin_backfill', 'manual')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT account_admin_scopes_role_department_check CHECK (
    (scope_role = 'church_admin' AND department_id IS NULL)
    OR
    (scope_role IN ('department_pastor', 'department_officer') AND department_id IS NOT NULL)
  ),
  CONSTRAINT account_admin_scopes_status_audit_check CHECK (
    (status = 'active' AND revoked_at IS NULL AND revoked_by IS NULL)
    OR
    (status = 'revoked' AND revoked_at IS NOT NULL AND ends_at IS NOT NULL)
  ),
  CONSTRAINT account_admin_scopes_period_check CHECK (
    ends_at IS NULL OR ends_at >= starts_at
  ),
  CONSTRAINT account_admin_scopes_revoked_after_grant_check CHECK (
    revoked_at IS NULL OR revoked_at >= granted_at
  ),
  CONSTRAINT account_admin_scopes_department_church_fkey
    FOREIGN KEY (department_id, church_id)
    REFERENCES public.departments(id, church_id)
    ON DELETE CASCADE
    DEFERRABLE INITIALLY DEFERRED
);

-- The expression makes the church-wide NULL department a single unique key.
-- Scope changes are additionally serialized by the RPC's church advisory lock.
CREATE UNIQUE INDEX account_admin_scopes_active_unique
  ON public.account_admin_scopes (
    account_id,
    church_id,
    scope_role,
    (coalesce(department_id, '00000000-0000-0000-0000-000000000000'::uuid))
  )
  WHERE status = 'active';

CREATE INDEX account_admin_scopes_account_history_idx
  ON public.account_admin_scopes (account_id, church_id, updated_at DESC, id);

CREATE INDEX account_admin_scopes_department_active_idx
  ON public.account_admin_scopes (church_id, department_id, scope_role, status, account_id)
  WHERE status = 'active';

COMMENT ON TABLE public.account_admin_scopes IS
  'Explicit account administrator scope history. A church_admin row has no department; department roles are limited to the same church department.';
COMMENT ON COLUMN public.account_admin_scopes.account_id IS
  'Login account represented by public.profiles.id. No person or membership data is copied here.';
COMMENT ON COLUMN public.account_admin_scopes.grant_source IS
  'legacy_admin_backfill marks the one-time mapping of the previous approved church-admin behavior; manual records come from the scope RPC.';

ALTER TABLE public.account_admin_scopes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.account_admin_scopes FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.account_admin_scopes TO authenticated;
GRANT ALL ON TABLE public.account_admin_scopes TO service_role;

-- This trigger understands account_id, which the existing generic erasure
-- trigger cannot infer from its legacy row-shape matching rules.
CREATE OR REPLACE FUNCTION private.guard_account_admin_scope_erasure()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  row_data jsonb;
BEGIN
  IF coalesce(auth.role(), '') = 'authenticated' THEN
    IF NOT public.account_access_allowed() THEN
      RAISE EXCEPTION USING ERRCODE = '42501',
        MESSAGE = 'Account deletion is processing; writes are disabled.';
    END IF;

    row_data := CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
    IF EXISTS (
      SELECT 1
      FROM private.account_erasure_jobs job
      WHERE job.user_id::text = row_data ->> 'account_id'
    ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501',
        MESSAGE = 'This administrator account is being erased; scope changes are disabled.';
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.guard_account_admin_scope_erasure()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS account_admin_scopes_erasure_guard
  ON public.account_admin_scopes;
CREATE TRIGGER account_admin_scopes_erasure_guard
BEFORE INSERT OR UPDATE OR DELETE ON public.account_admin_scopes
FOR EACH ROW
EXECUTE FUNCTION private.guard_account_admin_scope_erasure();

-- Explicit department-aware authority. The legacy approved-admin helper is
-- intentionally not called here: its broad meaning remains available to
-- unmigrated runtime paths, while this helper reads the new scope rows.
CREATE OR REPLACE FUNCTION public.can_manage_department(
  p_church_id uuid,
  p_department_id uuid DEFAULT NULL::uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF p_church_id IS NULL THEN
    RETURN false;
  END IF;

  IF p_department_id IS NOT NULL
     AND NOT EXISTS (
       SELECT 1
       FROM public.departments d
       WHERE d.id = p_department_id
         AND d.church_id = p_church_id
     ) THEN
    RETURN false;
  END IF;

  IF coalesce(auth.role(), '') = 'service_role' THEN
    RETURN true;
  END IF;
  IF coalesce(auth.role(), '') <> 'authenticated' OR auth.uid() IS NULL THEN
    RETURN false;
  END IF;
  IF NOT public.account_access_allowed() THEN
    RETURN false;
  END IF;
  IF public.check_is_master() THEN
    RETURN true;
  END IF;

  -- A scope is usable only while the account remains an approved admin of
  -- the same current church. A stale scope cannot survive a church transfer
  -- or an approval downgrade merely because its row was not yet revoked.
  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = auth.uid()
      AND p.church_id = p_church_id
      AND p.role = 'admin'
      AND p.admin_status = 'approved'
  ) THEN
    RETURN false;
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM public.account_admin_scopes s
    WHERE s.account_id = auth.uid()
      AND s.church_id = p_church_id
      AND s.status = 'active'
      AND s.starts_at <= now()
      AND (s.ends_at IS NULL OR s.ends_at > now())
      AND (
        (p_department_id IS NULL
          AND s.scope_role = 'church_admin'
          AND s.department_id IS NULL)
        OR
        (p_department_id IS NOT NULL
          AND (
            (s.scope_role = 'church_admin' AND s.department_id IS NULL)
            OR (
              s.scope_role IN ('department_pastor', 'department_officer')
              AND s.department_id = p_department_id
            )
          ))
      )
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.can_manage_department(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_manage_department(uuid, uuid)
  TO authenticated, service_role;

-- Existing full church administrators can inspect scope history for their
-- church. Every account can inspect its own rows, including revoked history.
DROP POLICY IF EXISTS account_admin_scopes_select
  ON public.account_admin_scopes;
CREATE POLICY account_admin_scopes_select
ON public.account_admin_scopes
FOR SELECT
TO authenticated
USING (
  account_id = (SELECT auth.uid())
  OR public.check_is_master()
  OR public.can_manage_department(church_id, NULL::uuid)
);

-- Keep the new table inside the existing account-erasure access boundary.
DROP POLICY IF EXISTS account_admin_scopes_erasure_access
  ON public.account_admin_scopes;
CREATE POLICY account_admin_scopes_erasure_access
ON public.account_admin_scopes
AS RESTRICTIVE
FOR ALL
TO authenticated
USING ((SELECT public.account_access_allowed()))
WITH CHECK ((SELECT public.account_access_allowed()));

-- Existing approved admins keep their old effective breadth through an
-- explicit row. Masters remain global through can_manage_department() and do
-- not need a redundant church row.
INSERT INTO public.account_admin_scopes (
  account_id,
  church_id,
  department_id,
  scope_role,
  status,
  starts_at,
  granted_by,
  granted_at,
  grant_source
)
SELECT
  p.id,
  p.church_id,
  NULL,
  'church_admin',
  'active',
  clock_timestamp(),
  NULL,
  clock_timestamp(),
  'legacy_admin_backfill'
FROM public.profiles p
WHERE p.role = 'admin'
  AND p.admin_status = 'approved'
  AND p.is_master IS NOT TRUE
  AND p.church_id IS NOT NULL
  AND NOT EXISTS (
    SELECT 1
    FROM public.account_admin_scopes existing
    WHERE existing.account_id = p.id
      AND existing.church_id = p.church_id
      AND existing.scope_role = 'church_admin'
      AND existing.department_id IS NULL
      AND existing.status = 'active'
  );

CREATE OR REPLACE FUNCTION public.grant_account_admin_scope(
  p_account_id uuid,
  p_church_id uuid,
  p_scope_role text,
  p_department_id uuid DEFAULT NULL::uuid
)
RETURNS public.account_admin_scopes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_scope_role text := lower(btrim(coalesce(p_scope_role, '')));
  v_now timestamptz := clock_timestamp();
  v_target public.profiles%rowtype;
  v_existing public.account_admin_scopes%rowtype;
  v_saved public.account_admin_scopes%rowtype;
BEGIN
  IF coalesce(auth.role(), '') = 'service_role' THEN
    NULL;
  ELSIF coalesce(auth.role(), '') <> 'authenticated' OR v_actor_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'Authenticated administrator required.';
  ELSIF NOT public.can_manage_department(p_church_id, NULL::uuid) THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'A master or full church administrator is required.';
  END IF;

  IF p_account_id IS NULL OR p_church_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Account and church are required.';
  END IF;
  IF v_scope_role NOT IN ('church_admin', 'department_pastor', 'department_officer') THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Unknown administrator scope role.';
  END IF;
  IF v_scope_role = 'church_admin' AND p_department_id IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'A church administrator scope cannot name a department.';
  END IF;
  IF v_scope_role IN ('department_pastor', 'department_officer')
     AND p_department_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'A department scope requires a department.';
  END IF;
  IF p_department_id IS NOT NULL
     AND NOT EXISTS (
       SELECT 1
       FROM public.departments d
       WHERE d.id = p_department_id
         AND d.church_id = p_church_id
     ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Department does not belong to the requested church.';
  END IF;

  -- Serialize all scope changes for one church. This protects both the
  -- unique active key and the last-full-admin guard in revoke RPCs.
  PERFORM pg_advisory_xact_lock(
    hashtextextended(format('account-admin-scope-church:%s', p_church_id), 0)
  );

  IF coalesce(auth.role(), '') = 'authenticated' AND NOT public.can_manage_department(p_church_id, NULL::uuid) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Administrator authority changed while waiting for the scope lock.';
  END IF;

  SELECT *
  INTO v_target
  FROM public.profiles p
  WHERE p.id = p_account_id
    AND p.church_id = p_church_id
    AND p.role = 'admin'
    AND p.admin_status = 'approved'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'Scope target must be an approved administrator of this church.';
  END IF;
  IF coalesce(v_target.is_master, false) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'A master account already has global administrator access.';
  END IF;

  SELECT *
  INTO v_existing
  FROM public.account_admin_scopes s
  WHERE s.account_id = p_account_id
    AND s.church_id = p_church_id
    AND s.scope_role = v_scope_role
    AND s.department_id IS NOT DISTINCT FROM p_department_id
    AND s.status = 'active'
  FOR UPDATE;

  IF FOUND THEN
    IF v_existing.starts_at <= v_now
       AND (v_existing.ends_at IS NULL OR v_existing.ends_at > v_now) THEN
      RETURN v_existing;
    END IF;

    -- A manually inserted expired active row must not block a new grant, but
    -- its historical period remains visible as revoked evidence.
    UPDATE public.account_admin_scopes
    SET status = 'revoked',
        ends_at = GREATEST(v_existing.starts_at, coalesce(v_existing.ends_at, v_now)),
        revoked_by = v_actor_id,
        revoked_at = GREATEST(v_existing.starts_at, coalesce(v_existing.ends_at, v_now)),
        updated_at = v_now
    WHERE id = v_existing.id;
  END IF;

  INSERT INTO public.account_admin_scopes (
    account_id,
    church_id,
    department_id,
    scope_role,
    status,
    starts_at,
    ends_at,
    granted_by,
    granted_at,
    grant_source,
    created_at,
    updated_at
  )
  VALUES (
    p_account_id,
    p_church_id,
    p_department_id,
    v_scope_role,
    'active',
    now(),
    NULL,
    v_actor_id,
    v_now,
    'manual',
    v_now,
    v_now
  )
  RETURNING * INTO v_saved;

  RETURN v_saved;
END;
$function$;

REVOKE ALL ON FUNCTION public.grant_account_admin_scope(uuid, uuid, text, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.grant_account_admin_scope(uuid, uuid, text, uuid)
  TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.revoke_account_admin_scope(
  p_scope_id uuid
)
RETURNS public.account_admin_scopes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_now timestamptz := clock_timestamp();
  v_scope public.account_admin_scopes%rowtype;
  v_other_full_admin boolean;
  v_other_scope boolean;
BEGIN
  IF p_scope_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Scope ID is required.';
  END IF;

  SELECT *
  INTO v_scope
  FROM public.account_admin_scopes s
  WHERE s.id = p_scope_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'P0002',
      MESSAGE = 'Administrator scope was not found.';
  END IF;

  -- Match grant's church lock order before locking the row, preventing a
  -- concurrent grant from racing the last-full-admin check.
  PERFORM pg_advisory_xact_lock(
    hashtextextended(format('account-admin-scope-church:%s', v_scope.church_id), 0)
  );

  SELECT *
  INTO v_scope
  FROM public.account_admin_scopes s
  WHERE s.id = p_scope_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'P0002',
      MESSAGE = 'Administrator scope was not found.';
  END IF;

  IF coalesce(auth.role(), '') = 'service_role' THEN
    NULL;
  ELSIF coalesce(auth.role(), '') <> 'authenticated' OR v_actor_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'Authenticated administrator required.';
  ELSIF NOT public.can_manage_department(v_scope.church_id, NULL::uuid) THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'A master or full church administrator is required.';
  END IF;

  -- Authorization is checked before the idempotent return so a guessed ID
  -- cannot be used to read another church's revoked scope history.
  IF v_scope.status = 'revoked' THEN
    RETURN v_scope;
  END IF;

  IF coalesce(auth.role(), '') = 'authenticated'
     AND v_actor_id = v_scope.account_id
     AND NOT public.check_is_master() THEN
    SELECT EXISTS (
      SELECT 1
      FROM public.account_admin_scopes other_scope
      JOIN public.profiles other_profile
        ON other_profile.id = other_scope.account_id
      WHERE other_scope.account_id <> v_actor_id
        AND other_scope.church_id = v_scope.church_id
        AND other_scope.scope_role = 'church_admin'
        AND other_scope.department_id IS NULL
        AND other_scope.status = 'active'
        AND other_scope.starts_at <= v_now
        AND (other_scope.ends_at IS NULL OR other_scope.ends_at > v_now)
        AND other_profile.church_id = v_scope.church_id
        AND other_profile.role = 'admin'
        AND other_profile.admin_status = 'approved'
    )
    INTO v_other_full_admin;

    IF v_scope.scope_role = 'church_admin'
       AND NOT v_other_full_admin THEN
      RAISE EXCEPTION USING ERRCODE = '42501',
        MESSAGE = 'Appoint another full church administrator or ask a master to remove your last full scope.';
    END IF;

    SELECT EXISTS (
      SELECT 1
      FROM public.account_admin_scopes other_scope
      WHERE other_scope.account_id = v_actor_id
        AND other_scope.church_id = v_scope.church_id
        AND other_scope.id <> v_scope.id
        AND other_scope.status = 'active'
        AND other_scope.starts_at <= v_now
        AND (other_scope.ends_at IS NULL OR other_scope.ends_at > v_now)
    ) INTO v_other_scope;

    IF NOT v_other_scope AND NOT v_other_full_admin THEN
      RAISE EXCEPTION USING ERRCODE = '42501',
        MESSAGE = 'Appoint another full church administrator or ask a master to remove your last church scope.';
    END IF;
  END IF;

  UPDATE public.account_admin_scopes
  SET status = 'revoked',
      ends_at = GREATEST(starts_at, v_now),
      revoked_by = v_actor_id,
      revoked_at = v_now,
      updated_at = v_now
  WHERE id = v_scope.id
  RETURNING * INTO v_scope;

  RETURN v_scope;
END;
$function$;

REVOKE ALL ON FUNCTION public.revoke_account_admin_scope(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.revoke_account_admin_scope(uuid)
  TO authenticated, service_role;

DO $verify$
DECLARE
  v_missing_backfill bigint;
  v_scope_count bigint;
BEGIN
  SELECT count(*)
  INTO v_missing_backfill
  FROM public.profiles p
  WHERE p.role = 'admin'
    AND p.admin_status = 'approved'
    AND p.is_master IS NOT TRUE
    AND p.church_id IS NOT NULL
    AND NOT EXISTS (
      SELECT 1
      FROM public.account_admin_scopes s
      WHERE s.account_id = p.id
        AND s.church_id = p.church_id
        AND s.scope_role = 'church_admin'
        AND s.department_id IS NULL
        AND s.status = 'active'
    );
  IF v_missing_backfill <> 0 THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Approved non-master administrators were not backfilled as church_admin scopes.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.account_admin_scopes s
    LEFT JOIN public.profiles p ON p.id = s.account_id
    WHERE p.id IS NULL
       OR p.role <> 'admin'
       OR p.admin_status <> 'approved'
       OR p.church_id IS DISTINCT FROM s.church_id
       OR (s.scope_role = 'church_admin' AND s.department_id IS NOT NULL)
       OR (s.scope_role IN ('department_pastor', 'department_officer') AND s.department_id IS NULL)
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Administrator scope has an invalid account, church, or department boundary.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_class
    WHERE oid = 'public.account_admin_scopes'::regclass
      AND relrowsecurity
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Administrator scope RLS is not enabled.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_index
    WHERE indexrelid = 'public.account_admin_scopes_active_unique'::regclass
      AND indisunique
      AND pg_get_expr(indpred, indrelid) ~* 'status'
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Active administrator scope uniqueness is missing.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_trigger
    WHERE tgrelid = 'public.account_admin_scopes'::regclass
      AND tgname = 'account_admin_scopes_erasure_guard'
      AND NOT tgisinternal
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Administrator scope account-erasure trigger is missing.';
  END IF;
  IF has_table_privilege('anon', 'public.account_admin_scopes', 'SELECT')
     OR has_table_privilege('authenticated', 'public.account_admin_scopes', 'INSERT')
     OR has_table_privilege('authenticated', 'public.account_admin_scopes', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.account_admin_scopes', 'DELETE') THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'Administrator scope table grants are broader than the RPC boundary.';
  END IF;
  IF to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL
     OR to_regprocedure('public.grant_account_admin_scope(uuid,uuid,text,uuid)') IS NULL
     OR to_regprocedure('public.revoke_account_admin_scope(uuid)') IS NULL
     OR to_regprocedure('private.guard_account_admin_scope_erasure()') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Administrator scope helper or RPC is missing.';
  END IF;

  SELECT count(*) INTO v_scope_count FROM public.account_admin_scopes;
  RAISE NOTICE 'PASS: account administrator scopes installed with % retained/backfilled scope rows.', v_scope_count;
END
$verify$;

COMMIT;
