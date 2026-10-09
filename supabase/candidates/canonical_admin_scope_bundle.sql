BEGIN;
-- Component: account_admin_scopes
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


-- Component: replace_account_admin_scopes
-- Atomic administrator-scope replacement candidate.
--
-- account_admin_scopes.sql remains the owner of the single-scope grant and
-- revoke contracts. This additive RPC validates one complete desired scope
-- set, then delegates every missing grant and extra revoke to those guarded
-- contracts inside one transaction. A failure in either phase aborts the
-- whole replacement, so the caller never observes a partial selection.
--
-- The JSON contract is an array of objects with `scope_role` and an optional
-- `department_id`. A church_admin entry must have a null department_id;
-- department roles must name a same-church department. An empty array means
-- no explicit scope and is allowed subject to the existing last-admin guard.


DO $guard$
BEGIN
  IF to_regclass('public.account_admin_scopes') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL
     OR to_regprocedure('public.grant_account_admin_scope(uuid,uuid,text,uuid)') IS NULL
     OR to_regprocedure('public.revoke_account_admin_scope(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42P01',
      MESSAGE = 'account_admin_scopes and its guarded scope RPCs must be installed first.';
  END IF;
  IF to_regprocedure('public.replace_account_admin_scopes(uuid,uuid,jsonb)') IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42710',
      MESSAGE = 'replace_account_admin_scopes already exists; review the existing installation before applying this candidate.';
  END IF;
END
$guard$;

CREATE FUNCTION public.replace_account_admin_scopes(
  p_account_id uuid,
  p_church_id uuid,
  p_scopes jsonb
)
RETURNS SETOF public.account_admin_scopes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_role text := coalesce(auth.role(), '');
  v_account_id uuid := p_account_id;
  v_church_id uuid := p_church_id;
  v_effective_at timestamptz := now();
  v_item jsonb;
  v_scope_role text;
  v_department_id uuid;
  v_key text;
  v_desired_roles text[] := ARRAY[]::text[];
  v_desired_departments uuid[] := ARRAY[]::uuid[];
  v_seen_department_ids uuid[] := ARRAY[]::uuid[];
  v_desired_keys text[] := ARRAY[]::text[];
  v_desired_count integer := 0;
  v_has_church_scope boolean := false;
  v_has_department_scope boolean := false;
  v_index integer;
  v_target public.profiles%rowtype;
  v_existing public.account_admin_scopes%rowtype;
BEGIN
  IF v_account_id IS NULL OR v_church_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Account and church are required.';
  END IF;

  IF v_actor_role NOT IN ('authenticated', 'service_role')
     OR (v_actor_role = 'authenticated' AND v_actor_id IS NULL) THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'Authenticated administrator required.';
  END IF;

  -- Lock before reading authority or target scope rows. This is the same
  -- church key used by grant/revoke, keeping replacement and single-row
  -- mutations serialized with the last-full-admin guard.
  PERFORM pg_advisory_xact_lock(
    hashtextextended(format('account-admin-scope-church:%s', v_church_id), 0)
  );

  IF v_actor_role = 'authenticated'
     AND NOT public.can_manage_department(v_church_id, NULL::uuid) THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'A master or full church administrator is required.';
  END IF;

  -- Parse and validate the complete desired set before any grant/revoke call.
  -- In particular, a department cannot receive both department roles in one
  -- replacement and church-wide plus department scopes cannot be mixed.
  IF p_scopes IS NULL OR jsonb_typeof(p_scopes) <> 'array' THEN
    RAISE EXCEPTION USING ERRCODE = '22023',
      MESSAGE = 'Scopes must be a JSON array.';
  END IF;

  FOR v_item IN
    SELECT value
    FROM jsonb_array_elements(p_scopes)
  LOOP
    IF jsonb_typeof(v_item) <> 'object' THEN
      RAISE EXCEPTION USING ERRCODE = '22023',
        MESSAGE = 'Each administrator scope must be a JSON object.';
    END IF;

    v_scope_role := lower(btrim(coalesce(v_item ->> 'scope_role', '')));
    IF v_scope_role NOT IN ('church_admin', 'department_pastor', 'department_officer') THEN
      RAISE EXCEPTION USING ERRCODE = '23514',
        MESSAGE = 'Unknown administrator scope role.';
    END IF;

    IF v_item ? 'department_id'
       AND jsonb_typeof(v_item -> 'department_id') NOT IN ('string', 'null') THEN
      RAISE EXCEPTION USING ERRCODE = '22023',
        MESSAGE = 'department_id must be a UUID string or null.';
    END IF;

    v_department_id := NULL;
    IF v_scope_role = 'church_admin' THEN
      IF v_item ->> 'department_id' IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE = '23514',
          MESSAGE = 'A church administrator scope cannot name a department.';
      END IF;
      v_has_church_scope := true;
    ELSE
      IF nullif(btrim(v_item ->> 'department_id'), '') IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '23514',
          MESSAGE = 'A department scope requires a department.';
      END IF;
      BEGIN
        v_department_id := (v_item ->> 'department_id')::uuid;
      EXCEPTION WHEN invalid_text_representation THEN
        RAISE EXCEPTION USING ERRCODE = '22023',
          MESSAGE = 'department_id must be a valid UUID.';
      END;

      IF NOT EXISTS (
        SELECT 1
        FROM public.departments department
        WHERE department.id = v_department_id
          AND department.church_id = v_church_id
      ) THEN
        RAISE EXCEPTION USING ERRCODE = '23514',
          MESSAGE = 'Department does not belong to the requested church.';
      END IF;

      IF v_department_id = ANY(v_seen_department_ids) THEN
        RAISE EXCEPTION USING ERRCODE = '23514',
          MESSAGE = 'A department cannot receive duplicate administrator roles.';
      END IF;
      v_seen_department_ids := array_append(v_seen_department_ids, v_department_id);
      v_has_department_scope := true;
    END IF;

    v_key := v_scope_role || ':' || coalesce(v_department_id::text, '*');
    IF v_key = ANY(v_desired_keys) THEN
      RAISE EXCEPTION USING ERRCODE = '23514',
        MESSAGE = 'The desired administrator scope list contains a duplicate.';
    END IF;
    v_desired_keys := array_append(v_desired_keys, v_key);
    v_desired_roles := array_append(v_desired_roles, v_scope_role);
    v_desired_departments := array_append(v_desired_departments, v_department_id);
    v_desired_count := v_desired_count + 1;
  END LOOP;

  IF v_has_church_scope AND v_has_department_scope THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'Church-wide and department scopes cannot be mixed.';
  END IF;

  SELECT *
  INTO v_target
  FROM public.profiles profile
  WHERE profile.id = v_account_id
    AND profile.church_id = v_church_id
    AND profile.role = 'admin'
    AND profile.admin_status = 'approved'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '42501',
      MESSAGE = 'Scope target must be an approved administrator of this church.';
  END IF;
  IF coalesce(v_target.is_master, false) THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'A master account already has global administrator access.';
  END IF;

  -- Grants are performed first. The existing grant RPC repairs any stale
  -- active row and enforces its target and erasure checks. Since both calls
  -- share this transaction, an error in the later revoke phase rolls them
  -- back together with every other change.
  IF v_desired_count > 0 THEN
    FOR v_index IN 1..v_desired_count
    LOOP
      v_department_id := v_desired_departments[v_index];

      IF NOT EXISTS (
        SELECT 1
        FROM public.account_admin_scopes scope
        WHERE scope.account_id = v_account_id
          AND scope.church_id = v_church_id
          AND scope.scope_role = v_desired_roles[v_index]
          AND scope.department_id IS NOT DISTINCT FROM v_department_id
          AND scope.status = 'active'
          AND scope.starts_at <= v_effective_at
          AND (scope.ends_at IS NULL OR scope.ends_at > v_effective_at)
      ) THEN
        PERFORM public.grant_account_admin_scope(
          v_account_id,
          v_church_id,
          v_desired_roles[v_index],
          v_department_id
        );
      END IF;
    END LOOP;
  END IF;

  -- Revoke every initial active row absent from the desired key set. The
  -- existing revoke RPC retains the same self-last-scope guard and erasure
  -- trigger, while the outer transaction makes the replacement atomic.
  FOR v_existing IN
    SELECT scope.*
    FROM public.account_admin_scopes scope
    WHERE scope.account_id = v_account_id
      AND scope.church_id = v_church_id
      AND scope.status = 'active'
    ORDER BY scope.id
    FOR UPDATE
  LOOP
    v_key := v_existing.scope_role || ':' || coalesce(v_existing.department_id::text, '*');
    IF NOT (v_key = ANY(v_desired_keys)) THEN
      PERFORM public.revoke_account_admin_scope(v_existing.id);
    END IF;
  END LOOP;

  RETURN QUERY
  SELECT scope.*
  FROM public.account_admin_scopes scope
  WHERE scope.account_id = v_account_id
    AND scope.church_id = v_church_id
    AND scope.status = 'active'
  ORDER BY scope.scope_role, scope.department_id NULLS FIRST, scope.id;
END;
$function$;

REVOKE ALL ON FUNCTION public.replace_account_admin_scopes(uuid, uuid, jsonb)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.replace_account_admin_scopes(uuid, uuid, jsonb)
  TO authenticated, service_role;


-- Component: admin_scope_policy_cutover
-- Bounded administrator-scope cutover candidate.
--
-- This candidate narrows is_admin_approved() to a current church-wide
-- account_admin_scopes row (or master), then connects only the department-owned
-- policies and weekly record readers listed in tmp/admin-scope-policy-contracts.txt
-- to can_manage_department(). Existing full-admin backfill rows are untouched.
--
-- Apply and test only on an isolated local clone. No remote or DEV mutation is
-- performed by this file. The rollback restores the captured local definitions.


DO $guard$
DECLARE
  v_requirement record;
BEGIN
  IF to_regclass('public.account_admin_scopes') IS NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'account_admin_scopes and can_manage_department must be installed first.';
  END IF;

  FOR v_requirement IN
    SELECT * FROM (VALUES
      ('attendance', 'Attendance church isolation', 'SELECT'),
      ('attendance', 'Attendance manage', 'ALL'),
      ('attendance_roster_snapshot_events', 'Attendance roster snapshot events select', 'SELECT'),
      ('attendance_roster_snapshot_members', 'Attendance roster snapshot members select', 'SELECT'),
      ('attendance_roster_snapshots', 'Attendance roster snapshots select', 'SELECT'),
      ('departments', 'Depts admin manage', 'ALL'),
      ('families', 'Families admin manage', 'ALL'),
      ('groups', 'Groups admin manage', 'ALL'),
      ('member_directory', 'Directory admin manage', 'ALL'),
      ('memberships', 'Phase2 memberships admin select', 'SELECT'),
      ('no_meeting_days', 'no_meeting_days_select', 'SELECT'),
      ('no_meeting_days', 'no_meeting_days_write', 'ALL'),
      ('notices', 'Notices admin manage', 'ALL'),
      ('person_department_details', 'person_department_details_read', 'SELECT'),
      ('prayer_entries', 'Prayers church isolation', 'SELECT'),
      ('prayer_entries', 'Prayers self/admin manage', 'ALL'),
      ('regrouping_plan_assignments', 'regrouping_plan_assignments_manage_admin', 'ALL'),
      ('regrouping_plan_assignments', 'regrouping_plan_assignments_select_same_church', 'SELECT'),
      ('regrouping_plan_groups', 'regrouping_plan_groups_manage_admin', 'ALL'),
      ('regrouping_plan_groups', 'regrouping_plan_groups_select_same_church', 'SELECT'),
      ('regrouping_seasons', 'regrouping_seasons_manage_admin', 'ALL'),
      ('regrouping_seasons', 'regrouping_seasons_select_same_church', 'SELECT'),
      ('weekly_joint_groups', 'weekly_joint_groups_insert', 'INSERT'),
      ('weekly_joint_groups', 'weekly_joint_groups_select', 'SELECT')
    ) AS required(tablename, policyname, cmd)
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_policies p
      WHERE p.schemaname = 'public'
        AND p.tablename = v_requirement.tablename
        AND p.policyname = v_requirement.policyname
        AND p.cmd = v_requirement.cmd
    ) THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('Required policy is missing: public.%s / %s (%s)',
          v_requirement.tablename, v_requirement.policyname, v_requirement.cmd);
    END IF;
  END LOOP;

  IF to_regprocedure('public.can_manage_group_week_record_submission(uuid,uuid,uuid)') IS NULL
     OR to_regprocedure('public.get_prayer_pending_drafts(uuid[])') IS NULL
     OR to_regprocedure('public.create_weekly_joint_group(uuid,uuid,uuid,uuid,uuid)') IS NULL
     OR to_regprocedure('public.save_weekly_joint_group_records(uuid,jsonb,jsonb)') IS NULL
     OR to_regprocedure('public.get_weekly_joint_group_roster(uuid)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'One or more scoped runtime functions are missing.';
  END IF;
END
$guard$;

-- Narrow legacy helper to full church scope or master.
CREATE OR REPLACE FUNCTION public.is_admin_approved(target_church_id uuid DEFAULT NULL::uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_church_id uuid := target_church_id;
BEGIN
  -- Trusted server calls retain their existing bypass. Client policies only
  -- target authenticated, and authenticated callers must pass the erasure
  -- guard before master or scope evaluation.
  IF coalesce(auth.role(), '') = 'service_role' THEN
    RETURN true;
  END IF;
  IF coalesce(auth.role(), '') <> 'authenticated' OR auth.uid() IS NULL THEN
    RETURN false;
  END IF;
  IF NOT coalesce(public.account_access_allowed(), false) THEN
    RETURN false;
  END IF;
  IF public.check_is_master() THEN
    RETURN true;
  END IF;

  IF v_church_id IS NULL THEN
    SELECT p.church_id
      INTO v_church_id
    FROM public.profiles p
    WHERE p.id = auth.uid()
    LIMIT 1;
  END IF;

  IF v_church_id IS NULL THEN
    RETURN false;
  END IF;

  -- NULL means the actor's current church-wide scope. A department-only
  -- scope intentionally does not satisfy this function.
  RETURN coalesce(public.can_manage_department(v_church_id, NULL::uuid), false);
END;
$function$;

-- Keep the harmless anonymous execute surface used by older lookup clients.
-- The narrowed function returns false for anon before touching any account
-- or scope row, so preserving this grant avoids a permission-error regression.
REVOKE ALL ON FUNCTION public.is_admin_approved(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_admin_approved(uuid) TO anon, authenticated, service_role;

-- Replace the five scoped runtime authorization readers.
CREATE OR REPLACE FUNCTION public.can_manage_group_week_record_submission(p_group_id uuid, p_week_id uuid, p_church_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH target_week AS (
    SELECT w.week_date
    FROM public.weeks w
    WHERE w.id = p_week_id
      AND w.church_id = p_church_id
    LIMIT 1
  ),
  target_group AS (
    SELECT g.department_id
    FROM public.groups g
    WHERE g.id = p_group_id
      AND g.church_id = p_church_id
    LIMIT 1
  ),
  current_profile AS (
    SELECT p.person_id
    FROM public.profiles p
    WHERE p.id = auth.uid()
    LIMIT 1
  )
  SELECT coalesce(
    coalesce(auth.role(), '') = 'service_role'
    OR coalesce(public.check_is_master(), false)
    OR EXISTS (
      SELECT 1
      FROM target_group tg
      WHERE public.can_manage_department(
        p_church_id,
        tg.department_id
      )
    )
    OR EXISTS (
      SELECT 1
      FROM public.memberships m
      JOIN current_profile cp
        ON cp.person_id = m.person_id
      JOIN target_week tw
        ON true
      JOIN target_group tg
        ON true
      WHERE m.church_id = p_church_id
        AND m.group_id = p_group_id
        AND m.department_id IS NOT DISTINCT FROM tg.department_id
        AND m.role IN ('leader', 'admin')
        AND m.status IN ('active', 'ended')
        -- Service weeks are KST [week_date, week_date + 7). A membership
        -- starting midweek still governs that week's records.
        AND (
          m.starts_at IS NULL
          OR m.starts_at < ((tw.week_date + 7)::timestamp AT TIME ZONE 'Asia/Seoul')
        )
        AND (
          m.ends_at IS NULL
          OR m.ends_at >= (tw.week_date::timestamp AT TIME ZONE 'Asia/Seoul')
        )
    ),
    false
  );
$function$;

CREATE OR REPLACE FUNCTION public.get_prayer_pending_drafts(p_prayer_ids uuid[])
 RETURNS TABLE(id uuid, draft_content text, draft_updated_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF auth.uid() IS NULL OR NOT coalesce(public.account_access_allowed(),false) THEN
    RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Active authenticated account required';
  END IF;
  IF coalesce(cardinality(p_prayer_ids),0)>500 THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='At most 500 prayer IDs per request';
  END IF;
  RETURN QUERY SELECT pe.id,pe.draft_content,pe.draft_updated_at
  FROM public.prayer_entries pe
  WHERE pe.id=ANY(coalesce(p_prayer_ids,'{}'::uuid[]))
    AND (
      pe.member_id=auth.uid()
      OR EXISTS (
        SELECT 1 FROM public.weeks w JOIN public.groups g
          ON g.id=coalesce(pe.recorded_group_id,pe.group_id) AND g.church_id=w.church_id
        WHERE w.id=pe.week_id AND (
          coalesce(public.check_is_master(),false)
          OR coalesce(public.can_manage_department(
            w.church_id,
            coalesce(pe.recorded_department_id,g.department_id)
          ),false)
          OR (
            (
              pe.recorded_department_id IS NULL
              OR pe.recorded_department_id = g.department_id
            )
            AND (
              coalesce(public.can_manage_group_week_record_submission(g.id,w.id,w.church_id),false)
              OR coalesce(public.can_act_for_weekly_joint_source(g.id,w.id,w.church_id),false)
            )
          )
        )
      )
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_weekly_joint_group(p_church_id uuid, p_department_id uuid, p_week_id uuid, p_acting_group_id uuid, p_source_group_id uuid)
 RETURNS TABLE(id uuid, church_id uuid, department_id uuid, week_id uuid, acting_group_id uuid, source_group_id uuid, created_by uuid, created_at timestamp with time zone)
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_existing public.weekly_joint_groups%rowtype;
  v_created public.weekly_joint_groups%rowtype;
begin
  if not public.weekly_joint_group_scope_is_valid(
    p_church_id,
    p_department_id,
    p_week_id,
    p_acting_group_id,
    p_source_group_id
  ) then
    raise exception using
      errcode = '23514',
      message = 'weekly joint groups must share one church, department, and week';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
    or public.can_manage_group_week_record_submission(
      p_acting_group_id,
      p_week_id,
      p_church_id
    )
  ) then
    raise exception using
      errcode = '42501',
      message = 'the acting group leader is required to start a joint week';
  end if;

  select *
    into v_existing
  from public.weekly_joint_groups j
  where j.week_id = p_week_id
    and j.source_group_id = p_source_group_id
  limit 1;

  if v_existing.id is not null then
    if v_existing.acting_group_id <> p_acting_group_id
        or v_existing.church_id <> p_church_id
        or v_existing.department_id <> p_department_id then
      raise exception using
        errcode = '23505',
        message = 'the source group already has a joint actor for this week';
    end if;

    return query
    select v_existing.id,
      v_existing.church_id,
      v_existing.department_id,
      v_existing.week_id,
      v_existing.acting_group_id,
      v_existing.source_group_id,
      v_existing.created_by,
      v_existing.created_at;
    return;
  end if;

  insert into public.weekly_joint_groups (
    church_id,
    department_id,
    week_id,
    acting_group_id,
    source_group_id,
    created_by
  )
  values (
    p_church_id,
    p_department_id,
    p_week_id,
    p_acting_group_id,
    p_source_group_id,
    (select auth.uid())
  )
  returning * into v_created;

  return query
  select v_created.id,
    v_created.church_id,
    v_created.department_id,
    v_created.week_id,
    v_created.acting_group_id,
    v_created.source_group_id,
    v_created.created_by,
    v_created.created_at;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.get_weekly_joint_group_roster(p_joint_group_id uuid)
 RETURNS TABLE(joint_group_id uuid, week_id uuid, group_id uuid, person_id uuid, membership_id uuid, directory_member_id uuid, group_member_id uuid, profile_id uuid, display_name text, role text)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select distinct on (m.person_id)
    j.id,
    j.week_id,
    j.source_group_id,
    m.person_id,
    m.id,
    coalesce(m.legacy_member_directory_id, md.id),
    NULL::uuid,
    coalesce(md.profile_id, profile.id, p.primary_profile_id),
    coalesce(
      nullif(p.display_name, ''),
      nullif(md.full_name, ''),
      nullif(profile.full_name, ''),
      '이름 없음'
    ),
    m.role
  from public.weekly_joint_groups j
  join public.weeks w
    on w.id = j.week_id
   and w.church_id = j.church_id
  join public.groups source_group
    on source_group.id = j.source_group_id
   and source_group.church_id = j.church_id
   and source_group.department_id = j.department_id
  join public.memberships m
    on m.group_id = j.source_group_id
   and m.church_id = j.church_id
   and m.department_id = j.department_id
   and m.status in ('active', 'ended')
   and (m.starts_at is null
     or m.starts_at < ((w.week_date + 7)::timestamp at time zone 'Asia/Seoul'))
   and (m.ends_at is null
     or m.ends_at >= (w.week_date::timestamp at time zone 'Asia/Seoul'))
  join public.people p on p.id = m.person_id
  left join public.profiles profile on profile.person_id = m.person_id
  left join lateral (
    select md.*
    from public.member_directory md
    where md.church_id = j.church_id
      and md.department_id = j.department_id
      and (
        md.id = m.legacy_member_directory_id
        or (
          m.legacy_member_directory_id is null
          and md.person_id = m.person_id
        )
      )
    order by
      case when md.id = m.legacy_member_directory_id then 0 else 1 end,
      case when md.is_active then 0 else 1 end,
      md.joined_at desc nulls last,
      md.created_at desc nulls last,
      md.id
    limit 1
  ) md on true
  where j.id = p_joint_group_id
    and public.weekly_joint_group_scope_is_valid(
      j.church_id,
      j.department_id,
      j.week_id,
      j.acting_group_id,
      j.source_group_id
    )
    and (
      public.check_is_master()
      or public.can_manage_department(j.church_id, j.department_id)
      or public.can_manage_group_week_record_submission(
        j.acting_group_id,
        j.week_id,
        j.church_id
      )
      or public.can_manage_group_week_record_submission(
        j.source_group_id,
        j.week_id,
        j.church_id
      )
    )
  order by
    m.person_id,
    case when m.role = 'leader' then 0 else 1 end,
    case when m.status = 'active' then 0 else 1 end,
    m.starts_at desc nulls last,
    m.updated_at desc nulls last,
    coalesce(md.id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid);
$function$
;

CREATE OR REPLACE FUNCTION public.save_weekly_joint_group_records(p_joint_group_id uuid, p_attendance jsonb, p_prayers jsonb DEFAULT '[]'::jsonb)
 RETURNS TABLE(joint_group_id uuid, attendance_count integer, prayer_count integer)
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_joint public.weekly_joint_groups%rowtype;
  v_week_date date;
  v_input_count integer;
  v_valid_count integer;
  v_attendance_count integer := 0;
  v_prayer_count integer := 0;
begin
  if p_attendance is null
      or p_prayers is null
      or jsonb_typeof(p_attendance) <> 'array'
      or jsonb_typeof(p_prayers) <> 'array' then
    raise exception using
      errcode = '22P02',
      message = 'joint attendance and prayer payloads must be JSON arrays';
  end if;

  if jsonb_array_length(p_attendance) = 0 then
    raise exception using
      errcode = '23514',
      message = 'the source roster must contain attendance records';
  end if;

  if jsonb_array_length(p_attendance) > 500
      or jsonb_array_length(p_prayers) > 500 then
    raise exception using
      errcode = '22023',
      message = 'weekly joint roster is too large';
  end if;

  select *
    into v_joint
  from public.weekly_joint_groups j
  where j.id = p_joint_group_id;

  if v_joint.id is null
      or not public.weekly_joint_group_scope_is_valid(
        v_joint.church_id,
        v_joint.department_id,
        v_joint.week_id,
        v_joint.acting_group_id,
        v_joint.source_group_id
      ) then
    raise exception using
      errcode = '42501',
      message = 'weekly joint group context is invalid';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(v_joint.church_id, v_joint.department_id)
    or public.can_manage_group_week_record_submission(
      v_joint.acting_group_id,
      v_joint.week_id,
      v_joint.church_id
    )
    or public.can_manage_group_week_record_submission(
      v_joint.source_group_id,
      v_joint.week_id,
      v_joint.church_id
    )
  ) then
    raise exception using
      errcode = '42501',
      message = 'a source or acting group leader is required';
  end if;

  select w.week_date
    into v_week_date
  from public.weeks w
  where w.id = v_joint.week_id
    and w.church_id = v_joint.church_id;

  if v_week_date is null then
    raise exception using
      errcode = '23514',
      message = 'weekly joint group week was not found';
  end if;

  select count(*)::integer
    into v_input_count
  from jsonb_to_recordset(p_attendance) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    status text
  );

  if exists (
    select 1
    from jsonb_to_recordset(p_attendance) as incoming(
      directory_member_id uuid,
      person_id uuid,
      membership_id uuid,
      status text
    )
    group by incoming.membership_id
    having incoming.membership_id is null or count(*) <> 1
  ) then
    raise exception using
      errcode = '23514',
      message = 'attendance payload contains duplicate or missing memberships';
  end if;

  select count(*)::integer
    into v_valid_count
  from jsonb_to_recordset(p_attendance) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    status text
  )
  join public.memberships m
    on m.id = incoming.membership_id
   and m.person_id = incoming.person_id
   and m.group_id = v_joint.source_group_id
   and m.church_id = v_joint.church_id
   and m.department_id = v_joint.department_id
   and m.status in ('active', 'ended')
   and (m.starts_at is null
     or m.starts_at < ((v_week_date + 7)::timestamp at time zone 'Asia/Seoul'))
   and (m.ends_at is null
     or m.ends_at >= (v_week_date::timestamp at time zone 'Asia/Seoul'))
   and (
     m.legacy_member_directory_id = incoming.directory_member_id
     or (
       m.legacy_member_directory_id is null
       and exists (
         select 1
         from public.member_directory md
         where md.id = incoming.directory_member_id
           and md.person_id = m.person_id
           and md.church_id = v_joint.church_id
           and md.department_id = v_joint.department_id
       )
     )
   )
  where incoming.status in ('present', 'absent', 'late', 'excused');

  if v_valid_count <> v_input_count then
    raise exception using
      errcode = '23514',
      message = 'attendance payload contains a non-source membership';
  end if;

  insert into public.attendance (
    week_id,
    group_id,
    directory_member_id,
    person_id,
    membership_id,
    recorded_group_id,
    recorded_department_id,
    weekly_joint_group_id,
    status,
    updated_at
  )
  select
    v_joint.week_id,
    v_joint.source_group_id,
    incoming.directory_member_id,
    m.person_id,
    m.id,
    v_joint.source_group_id,
    v_joint.department_id,
    v_joint.id,
    incoming.status,
    now()
  from jsonb_to_recordset(p_attendance) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    status text
  )
  join public.memberships m
    on m.id = incoming.membership_id
   and m.person_id = incoming.person_id
   and m.group_id = v_joint.source_group_id
   and m.church_id = v_joint.church_id
   and m.department_id = v_joint.department_id
   and m.status in ('active', 'ended')
   and (m.starts_at is null
     or m.starts_at < ((v_week_date + 7)::timestamp at time zone 'Asia/Seoul'))
   and (m.ends_at is null
     or m.ends_at >= (v_week_date::timestamp at time zone 'Asia/Seoul'))
  where incoming.status in ('present', 'absent', 'late', 'excused')
  on conflict (week_id, person_id, recorded_group_id)
  do update set
    directory_member_id = coalesce(excluded.directory_member_id, public.attendance.directory_member_id),
    person_id = excluded.person_id,
    membership_id = excluded.membership_id,
    recorded_group_id = excluded.recorded_group_id,
    recorded_department_id = excluded.recorded_department_id,
    weekly_joint_group_id = excluded.weekly_joint_group_id,
    status = excluded.status,
    updated_at = now();

  get diagnostics v_attendance_count = row_count;

  select count(*)::integer
    into v_input_count
  from jsonb_to_recordset(p_prayers) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    content text,
    status text
  );

  if exists (
    select 1
    from public.prayer_entries existing
    join (
      select distinct incoming.directory_member_id
      from jsonb_to_recordset(p_prayers) as incoming(
        directory_member_id uuid,
        person_id uuid,
        membership_id uuid,
        content text,
        status text
      )
    ) incoming
      on incoming.directory_member_id = existing.directory_member_id
    where existing.week_id = v_joint.week_id
      and coalesce(existing.recorded_group_id, existing.group_id)
        is distinct from v_joint.source_group_id
  ) then
    raise exception using
      errcode = '23514',
      message = 'an existing prayer entry belongs to another group';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_prayers) as incoming(
      directory_member_id uuid,
      person_id uuid,
      membership_id uuid,
      content text,
      status text
    )
    group by incoming.membership_id
    having incoming.membership_id is null or count(*) <> 1
  ) then
    raise exception using
      errcode = '23514',
      message = 'prayer payload contains duplicate or missing memberships';
  end if;

  select count(*)::integer
    into v_valid_count
  from jsonb_to_recordset(p_prayers) as incoming(
    directory_member_id uuid,
    person_id uuid,
    membership_id uuid,
    content text,
    status text
  )
  join public.memberships m
    on m.id = incoming.membership_id
   and m.person_id = incoming.person_id
   and m.group_id = v_joint.source_group_id
   and m.church_id = v_joint.church_id
   and m.department_id = v_joint.department_id
   and m.status in ('active', 'ended')
   and (m.starts_at is null
     or m.starts_at < ((v_week_date + 7)::timestamp at time zone 'Asia/Seoul'))
   and (m.ends_at is null
     or m.ends_at >= (v_week_date::timestamp at time zone 'Asia/Seoul'))
   and (
     m.legacy_member_directory_id = incoming.directory_member_id
     or (
       m.legacy_member_directory_id is null
       and exists (
         select 1
         from public.member_directory md
         where md.id = incoming.directory_member_id
           and md.person_id = m.person_id
           and md.church_id = v_joint.church_id
           and md.department_id = v_joint.department_id
       )
     )
   )
  where nullif(btrim(incoming.content), '') is not null
    and incoming.status in ('draft', 'published');

  if v_valid_count <> v_input_count then
    raise exception using
      errcode = '23514',
      message = 'prayer payload contains a non-source membership or blank content';
  end if;

  if v_input_count > 0 then
    insert into public.prayer_entries (
      week_id,
      group_id,
      member_id,
      directory_member_id,
      content,
      status,
      person_id,
      membership_id,
      recorded_group_id,
      recorded_department_id,
      weekly_joint_group_id
    )
    select
      v_joint.week_id,
      v_joint.source_group_id,
      coalesce(profile.id, md.profile_id, p.primary_profile_id),
      incoming.directory_member_id,
      incoming.content,
      incoming.status,
      m.person_id,
      m.id,
      v_joint.source_group_id,
      v_joint.department_id,
      v_joint.id
    from jsonb_to_recordset(p_prayers) as incoming(
      directory_member_id uuid,
      person_id uuid,
      membership_id uuid,
      content text,
      status text
    )
    join public.memberships m
      on m.id = incoming.membership_id
     and m.person_id = incoming.person_id
     and m.group_id = v_joint.source_group_id
     and m.church_id = v_joint.church_id
     and m.department_id = v_joint.department_id
    join public.people p on p.id = m.person_id
    left join public.profiles profile on profile.person_id = m.person_id
    left join public.member_directory md
      on md.id = incoming.directory_member_id
    where nullif(btrim(incoming.content), '') is not null
      and incoming.status in ('draft', 'published')
    on conflict (week_id, person_id, recorded_group_id)
    do update set
      directory_member_id = coalesce(excluded.directory_member_id, public.prayer_entries.directory_member_id),
      group_id = excluded.group_id,
      member_id = coalesce(excluded.member_id, public.prayer_entries.member_id),
      content = excluded.content,
      status = excluded.status,
      person_id = excluded.person_id,
      membership_id = excluded.membership_id,
      recorded_group_id = excluded.recorded_group_id,
      recorded_department_id = excluded.recorded_department_id,
      weekly_joint_group_id = excluded.weekly_joint_group_id,
      updated_at = now();

    get diagnostics v_prayer_count = row_count;
  end if;

  insert into public.group_week_record_submissions (
    church_id,
    department_id,
    week_id,
    group_id,
    attendance_submitted_at,
    attendance_source,
    attendance_submission_kind,
    prayer_submitted_at,
    prayer_source,
    prayer_submission_kind
  )
  values (
    v_joint.church_id,
    v_joint.department_id,
    v_joint.week_id,
    v_joint.source_group_id,
    case when v_attendance_count > 0 then now() end,
    case when v_attendance_count > 0 then 'app' end,
    case when v_attendance_count > 0 then 'records' end,
    case when v_prayer_count > 0 then now() end,
    case when v_prayer_count > 0 then 'app' end,
    case when v_prayer_count > 0 then 'records' end
  )
  on conflict (week_id, group_id)
  do update set
    attendance_submitted_at = case
      when excluded.attendance_submitted_at is not null
        then excluded.attendance_submitted_at
      else public.group_week_record_submissions.attendance_submitted_at
    end,
    attendance_source = case
      when excluded.attendance_submitted_at is not null
        then excluded.attendance_source
      else public.group_week_record_submissions.attendance_source
    end,
    attendance_submission_kind = case
      when excluded.attendance_submitted_at is not null
        then excluded.attendance_submission_kind
      else public.group_week_record_submissions.attendance_submission_kind
    end,
    prayer_submitted_at = case
      when excluded.prayer_submitted_at is not null
        then excluded.prayer_submitted_at
      else public.group_week_record_submissions.prayer_submitted_at
    end,
    prayer_source = case
      when excluded.prayer_submitted_at is not null
        then excluded.prayer_source
      else public.group_week_record_submissions.prayer_source
    end,
    prayer_submission_kind = case
      when excluded.prayer_submitted_at is not null
        then excluded.prayer_submission_kind
      else public.group_week_record_submissions.prayer_submission_kind
    end,
    updated_at = now();

  return query
  select v_joint.id, v_attendance_count, v_prayer_count;
end;
$function$
;

REVOKE ALL ON FUNCTION public.can_manage_group_week_record_submission(uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_manage_group_week_record_submission(uuid, uuid, uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_prayer_pending_drafts(uuid[]) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_prayer_pending_drafts(uuid[]) TO authenticated;
REVOKE ALL ON FUNCTION public.create_weekly_joint_group(uuid, uuid, uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_weekly_joint_group(uuid, uuid, uuid, uuid, uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.save_weekly_joint_group_records(uuid, jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_weekly_joint_group_records(uuid, jsonb, jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_weekly_joint_group_roster(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_weekly_joint_group_roster(uuid) TO authenticated, service_role;

-- Department-owned policies use the explicit department scope.
ALTER POLICY "Attendance church isolation" ON public.attendance
USING (
  EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(attendance.recorded_group_id, attendance.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = attendance.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(attendance.recorded_department_id, g.department_id)
        )
        OR (
          (
            attendance.recorded_department_id IS NULL
            OR attendance.recorded_department_id = g.department_id
          )
          AND (
            public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
            OR public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
          )
        )
      )
  )
);

ALTER POLICY "Attendance manage" ON public.attendance
USING (
  EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(attendance.recorded_group_id, attendance.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = attendance.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(attendance.recorded_department_id, g.department_id)
        )
        OR (
          (
            attendance.recorded_department_id IS NULL
            OR attendance.recorded_department_id = g.department_id
          )
          AND (
            public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
            OR public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
          )
        )
      )
  )
)
WITH CHECK (
  EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(attendance.recorded_group_id, attendance.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = attendance.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(attendance.recorded_department_id, g.department_id)
        )
        OR (
          (
            attendance.recorded_department_id IS NULL
            OR attendance.recorded_department_id = g.department_id
          )
          AND public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        )
        OR public.can_write_weekly_joint_record(
          attendance.weekly_joint_group_id,
          g.id,
          w.id,
          w.church_id,
          g.department_id,
          attendance.recorded_group_id,
          attendance.recorded_department_id
        )
      )
  )
);

ALTER POLICY "Attendance roster snapshot events select" ON public.attendance_roster_snapshot_events
USING (
  EXISTS (
    SELECT 1
    FROM public.attendance_roster_snapshots s
    WHERE s.id = attendance_roster_snapshot_events.snapshot_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(s.church_id, s.department_id)
        OR s.church_id = public.get_my_church_id()
      )
  )
);

ALTER POLICY "Attendance roster snapshot members select" ON public.attendance_roster_snapshot_members
USING (
  EXISTS (
    SELECT 1
    FROM public.attendance_roster_snapshots s
    WHERE s.id = attendance_roster_snapshot_members.snapshot_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(s.church_id, s.department_id)
        OR s.church_id = public.get_my_church_id()
      )
  )
);

ALTER POLICY "Attendance roster snapshots select" ON public.attendance_roster_snapshots
USING (
  public.check_is_master()
  OR public.can_manage_department(church_id, department_id)
  OR church_id = public.get_my_church_id()
);

ALTER POLICY "Depts admin manage" ON public.departments
USING (public.can_manage_department(church_id, id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, id) OR public.check_is_master());

ALTER POLICY "Families admin manage" ON public.families
USING (public.can_manage_department(church_id, department_id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, department_id) OR public.check_is_master());

ALTER POLICY "Groups admin manage" ON public.groups
USING (public.can_manage_department(church_id, department_id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, department_id) OR public.check_is_master());

ALTER POLICY "Directory admin manage" ON public.member_directory
USING (public.can_manage_department(church_id, department_id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, department_id) OR public.check_is_master());

ALTER POLICY "Phase2 memberships admin select" ON public.memberships
USING (
  public.check_is_master()
  OR public.can_manage_department(church_id, department_id)
  OR church_id = public.get_my_church_id()
);

ALTER POLICY "no_meeting_days_select" ON public.no_meeting_days
USING (
  public.check_is_master()
  OR public.can_manage_department(
    (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
    no_meeting_days.department_id
  )
  OR department_id IN (
    SELECT p.department_id
    FROM public.profiles p
    WHERE p.id = auth.uid()
      AND p.department_id IS NOT NULL
  )
);

ALTER POLICY "no_meeting_days_write" ON public.no_meeting_days
USING (
  public.check_is_master()
  OR public.can_manage_department(
    (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
    no_meeting_days.department_id
  )
)
WITH CHECK (
  public.check_is_master()
  OR public.can_manage_department(
    (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
    no_meeting_days.department_id
  )
);

ALTER POLICY "Notices admin manage" ON public.notices
USING (public.can_manage_department(church_id, department_id) OR public.check_is_master())
WITH CHECK (public.can_manage_department(church_id, department_id) OR public.check_is_master());

ALTER POLICY person_department_details_read ON public.person_department_details
USING (
  public.check_is_master()
  OR EXISTS (
    SELECT 1
    FROM public.profiles viewer
    WHERE viewer.id = auth.uid()
      AND viewer.person_id = person_department_details.person_id
  )
  OR EXISTS (
    SELECT 1
    FROM public.departments department
    WHERE department.id = person_department_details.department_id
      AND public.can_manage_department(
        department.church_id,
        person_department_details.department_id
      )
  )
  OR EXISTS (
    SELECT 1
    FROM public.profiles viewer
    JOIN public.memberships leader
      ON leader.person_id = viewer.person_id
    JOIN public.departments department
      ON department.id = person_department_details.department_id
     AND department.id = leader.department_id
     AND department.church_id = leader.church_id
    WHERE viewer.id = auth.uid()
      AND leader.role = 'leader'
      AND leader.status = 'active'
      AND leader.starts_at <= now()
      AND (leader.ends_at IS NULL OR leader.ends_at > now())
      AND department.is_active IS NOT FALSE
      AND (department.ended_at IS NULL OR department.ended_at > now())
  )
);

ALTER POLICY "Prayers church isolation" ON public.prayer_entries
USING (
  EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(prayer_entries.recorded_group_id, prayer_entries.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = prayer_entries.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(prayer_entries.recorded_department_id, g.department_id)
        )
        OR prayer_entries.member_id = (SELECT auth.uid())
        OR (
          (
            prayer_entries.recorded_department_id IS NULL
            OR prayer_entries.recorded_department_id = g.department_id
          )
          AND (
            public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
            OR public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
          )
        )
        OR (
          prayer_entries.status = 'published'
          AND (
            prayer_entries.recorded_department_id IS NULL
            OR prayer_entries.recorded_department_id = g.department_id
          )
          AND EXISTS (
            SELECT 1
            FROM public.profiles viewer
            JOIN public.memberships viewer_membership
              ON viewer_membership.person_id = viewer.person_id
             AND viewer_membership.church_id = w.church_id
             AND viewer_membership.department_id = g.department_id
             AND viewer_membership.status = 'active'
             AND (viewer_membership.starts_at IS NULL
               OR viewer_membership.starts_at < ((w.week_date + 7)::timestamp AT TIME ZONE 'Asia/Seoul'))
             AND (viewer_membership.ends_at IS NULL
               OR viewer_membership.ends_at >= (w.week_date::timestamp AT TIME ZONE 'Asia/Seoul'))
            WHERE viewer.id = (SELECT auth.uid())
              AND (
                viewer_membership.role = 'leader'
                OR viewer_membership.group_id = g.id
              )
          )
        )
      )
  )
);

ALTER POLICY "Prayers self/admin manage" ON public.prayer_entries
USING (
  prayer_entries.member_id = (SELECT auth.uid())
  OR EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(prayer_entries.recorded_group_id, prayer_entries.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = prayer_entries.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(prayer_entries.recorded_department_id, g.department_id)
        )
        OR (
          (
            prayer_entries.recorded_department_id IS NULL
            OR prayer_entries.recorded_department_id = g.department_id
          )
          AND (
            public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
            OR public.can_act_for_weekly_joint_source(g.id, w.id, w.church_id)
          )
        )
      )
  )
)
WITH CHECK (
  prayer_entries.member_id = (SELECT auth.uid())
  OR EXISTS (
    SELECT 1
    FROM public.weeks w
    JOIN public.groups g
      ON g.id = COALESCE(prayer_entries.recorded_group_id, prayer_entries.group_id)
     AND g.church_id = w.church_id
    WHERE w.id = prayer_entries.week_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(
          w.church_id,
          COALESCE(prayer_entries.recorded_department_id, g.department_id)
        )
        OR (
          (
            prayer_entries.recorded_department_id IS NULL
            OR prayer_entries.recorded_department_id = g.department_id
          )
          AND public.can_manage_group_week_record_submission(g.id, w.id, w.church_id)
        )
        OR public.can_write_weekly_joint_record(
          prayer_entries.weekly_joint_group_id,
          g.id,
          w.id,
          w.church_id,
          g.department_id,
          prayer_entries.recorded_group_id,
          prayer_entries.recorded_department_id
        )
      )
  )
);

ALTER POLICY regrouping_plan_assignments_manage_admin ON public.regrouping_plan_assignments
USING (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_assignments.season_id
      AND (public.check_is_master() OR public.can_manage_department(s.church_id, s.department_id))
  )
)
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_assignments.season_id
      AND (public.check_is_master() OR public.can_manage_department(s.church_id, s.department_id))
  )
);

ALTER POLICY regrouping_plan_assignments_select_same_church ON public.regrouping_plan_assignments
USING (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_assignments.season_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(s.church_id, s.department_id)
        OR s.church_id = public.get_my_church_id()
      )
  )
);

ALTER POLICY regrouping_plan_groups_manage_admin ON public.regrouping_plan_groups
USING (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_groups.season_id
      AND (public.check_is_master() OR public.can_manage_department(s.church_id, s.department_id))
  )
)
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_groups.season_id
      AND (public.check_is_master() OR public.can_manage_department(s.church_id, s.department_id))
  )
);

ALTER POLICY regrouping_plan_groups_select_same_church ON public.regrouping_plan_groups
USING (
  EXISTS (
    SELECT 1 FROM public.regrouping_seasons s
    WHERE s.id = regrouping_plan_groups.season_id
      AND (
        public.check_is_master()
        OR public.can_manage_department(s.church_id, s.department_id)
        OR s.church_id = public.get_my_church_id()
      )
  )
);

ALTER POLICY regrouping_seasons_manage_admin ON public.regrouping_seasons
USING (public.check_is_master() OR public.can_manage_department(church_id, department_id))
WITH CHECK (public.check_is_master() OR public.can_manage_department(church_id, department_id));

ALTER POLICY regrouping_seasons_select_same_church ON public.regrouping_seasons
USING (
  public.check_is_master()
  OR public.can_manage_department(church_id, department_id)
  OR church_id = public.get_my_church_id()
);

ALTER POLICY weekly_joint_groups_insert ON public.weekly_joint_groups
WITH CHECK (
  created_by = (SELECT auth.uid())
  AND public.weekly_joint_group_scope_is_valid(
    church_id, department_id, week_id, acting_group_id, source_group_id
  )
  AND (
    public.check_is_master()
    OR public.can_manage_department(church_id, department_id)
    OR public.can_manage_group_week_record_submission(acting_group_id, week_id, church_id)
  )
);

ALTER POLICY weekly_joint_groups_select ON public.weekly_joint_groups
USING (
  public.weekly_joint_group_scope_is_valid(
    church_id, department_id, week_id, acting_group_id, source_group_id
  )
  AND (
    public.check_is_master()
    OR public.can_manage_department(church_id, department_id)
    OR public.can_manage_group_week_record_submission(acting_group_id, week_id, church_id)
    OR public.can_manage_group_week_record_submission(source_group_id, week_id, church_id)
  )
);

DO $verify$
BEGIN
  IF public.is_admin_approved(NULL::uuid) IS NULL THEN
    RAISE EXCEPTION 'FAIL: narrowed is_admin_approved returned NULL';
  END IF;
  RAISE NOTICE 'PASS: administrator scope policy cutover definitions installed.';
END
$verify$;


-- Component: canonical_leader_admin_scope
-- Explicit administrator scopes and real leader memberships.
CREATE OR REPLACE FUNCTION public.check_group_leader_permission(
  target_church_id uuid,
  target_department_id uuid,
  target_group_name text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.role(), '') = 'service_role' THEN RETURN true; END IF;
  IF NOT coalesce(public.account_access_allowed(), false) THEN RETURN false; END IF;
  IF public.check_is_master() OR public.can_manage_department(target_church_id, target_department_id) THEN
    RETURN true;
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM public.profiles p
    JOIN public.memberships m
      ON m.person_id = p.person_id
     AND m.church_id = target_church_id
    JOIN public.groups g
      ON g.id = m.group_id
     AND g.church_id = target_church_id
    WHERE p.id = auth.uid()
      AND m.department_id = target_department_id
      AND m.role = 'leader'
      AND m.status = 'active'
      AND (m.starts_at IS NULL OR m.starts_at <= now())
      AND (m.ends_at IS NULL OR m.ends_at > now())
      AND g.is_active = true
      AND (
        g.active_from IS NULL
        OR g.active_from <= (now() AT TIME ZONE 'Asia/Seoul')::date
      )
      AND (g.ended_at IS NULL OR g.ended_at > now())
      AND g.department_id = target_department_id
      AND g.name = target_group_name
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.is_leader(
  target_church_id uuid DEFAULT NULL::uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  RETURN EXISTS (
    SELECT 1
    FROM public.profiles p
    JOIN public.memberships m
      ON m.person_id = p.person_id
    JOIN public.groups g
      ON g.id = m.group_id
     AND g.church_id = m.church_id
    WHERE p.id = auth.uid()
      AND m.role = 'leader'
      AND m.status = 'active'
      AND (m.starts_at IS NULL OR m.starts_at <= now())
      AND (m.ends_at IS NULL OR m.ends_at > now())
      AND g.is_active = true
      AND (
        g.active_from IS NULL
        OR g.active_from <= (now() AT TIME ZONE 'Asia/Seoul')::date
      )
      AND (g.ended_at IS NULL OR g.ended_at > now())
      AND (target_church_id IS NULL OR m.church_id = target_church_id)
  );
END;
$function$;



-- Component: canonical_person_upsert_authority
-- Internal-only person writer; retain service-only EXECUTE and outer scope checks.
CREATE OR REPLACE FUNCTION public.phase2_upsert_person(p_church_id uuid, p_existing_person_id uuid, p_profile_id uuid, p_member_directory_id uuid, p_display_name text, p_phone text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_profile_person_id uuid;
  v_person_id uuid;
  v_normalized_phone text;
  v_existing public.people%rowtype;
  v_directory_person_id uuid;
  v_profile_church_id uuid;
BEGIN
  IF p_church_id IS NULL THEN
    RETURN NULL;
  END IF;

  IF p_profile_id IS NOT NULL THEN
    SELECT person_id, church_id INTO v_profile_person_id, v_profile_church_id
    FROM public.profiles
    WHERE id = p_profile_id;
    IF NOT FOUND OR v_profile_church_id IS DISTINCT FROM p_church_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Profile and person must belong to the same church.';
    END IF;
  END IF;

  IF p_member_directory_id IS NOT NULL THEN
    IF (SELECT count(DISTINCT m.person_id) FROM public.memberships m
        WHERE m.legacy_member_directory_id = p_member_directory_id) > 1 THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Ambiguous historical person reference.';
    END IF;
    SELECT m.person_id INTO v_directory_person_id FROM public.memberships m
    WHERE m.legacy_member_directory_id = p_member_directory_id LIMIT 1;
  END IF;
  IF p_existing_person_id IS NOT NULL AND (
    v_directory_person_id IS NOT NULL AND v_directory_person_id <> p_existing_person_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Existing person links cannot be reassigned by a member update.';
  END IF;

  v_person_id := COALESCE(
    p_existing_person_id,
    v_profile_person_id,
    p_profile_id,
    p_member_directory_id,
    gen_random_uuid()
  );
  v_normalized_phone := public.phase2_normalize_phone(p_phone);

  SELECT * INTO v_existing FROM public.people WHERE id = v_person_id FOR UPDATE;
  IF FOUND THEN
    IF auth.uid() IS NOT NULL AND coalesce(auth.role(), '') <> 'service_role'
       AND NOT coalesce(public.is_admin_approved(p_church_id), false)
       AND v_existing.primary_profile_id IS DISTINCT FROM auth.uid()
       AND NOT coalesce(private.can_claim_verified_person(v_person_id, p_profile_id, p_display_name, p_phone), false)
       AND NOT EXISTS (
         SELECT 1 FROM public.memberships m
         LEFT JOIN public.groups g ON g.id = m.group_id AND g.church_id = m.church_id
         WHERE m.person_id = v_person_id AND m.church_id = p_church_id
           AND (public.can_manage_department(m.church_id, m.department_id)
             OR public.check_group_leader_permission(m.church_id, m.department_id, g.name))
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Person is outside your management scope.';
    END IF;
    IF private.resolve_person_write_church(v_person_id) IS DISTINCT FROM p_church_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Church transfer requires a dedicated workflow.';
    END IF;
    -- Church admins must not attach their own/another account to gain access
    -- to a person's private history from a previous church.
    IF p_profile_id IS NOT NULL AND v_existing.primary_profile_id IS NULL
       AND EXISTS (SELECT 1 FROM public.memberships m WHERE m.person_id=v_person_id AND m.church_id<>p_church_id)
       AND coalesce(auth.role(), '') <> 'service_role'
       AND NOT coalesce(public.check_is_master(),false)
       AND NOT coalesce(private.can_claim_verified_person(v_person_id,p_profile_id,p_display_name,p_phone),false) THEN
      RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Verified ownership is required to link a person with cross-church history';
    END IF;
    IF p_profile_id IS NOT NULL AND v_existing.primary_profile_id IS NOT NULL
       AND v_existing.primary_profile_id <> p_profile_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Person is already linked to a different account.';
    END IF;
  END IF;

  INSERT INTO public.people (
    id,
    church_id,
    display_name,
    normalized_phone,
    primary_profile_id
  )
  VALUES (
    v_person_id,
    p_church_id,
    COALESCE(NULLIF(p_display_name, ''), '[unknown]'),
    v_normalized_phone,
    p_profile_id
  )
  ON CONFLICT (id) DO UPDATE SET
    church_id = EXCLUDED.church_id,
    display_name = COALESCE(NULLIF(EXCLUDED.display_name, ''), public.people.display_name),
    normalized_phone = COALESCE(EXCLUDED.normalized_phone, public.people.normalized_phone),
    primary_profile_id = COALESCE(EXCLUDED.primary_profile_id, public.people.primary_profile_id),
    updated_at = now()
  WHERE private.resolve_person_write_church(public.people.id) = EXCLUDED.church_id
    AND (EXCLUDED.primary_profile_id IS NULL OR public.people.primary_profile_id IS NULL
         OR public.people.primary_profile_id = EXCLUDED.primary_profile_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Conflicting person link.';
  END IF;

  RETURN v_person_id;
END;
$function$;


-- Component: canonical_directory_person_scope
CREATE OR REPLACE FUNCTION public.guard_directory_person_boundary()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_person public.people%rowtype;
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.person_id IS NOT NULL AND NEW.person_id IS DISTINCT FROM OLD.person_id THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Existing directory identity cannot be replaced by an update.';
  END IF;
  IF NEW.department_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.departments d WHERE d.id = NEW.department_id AND d.church_id = NEW.church_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Department belongs to another church.';
  END IF;
  IF NEW.profile_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.id = NEW.profile_id AND p.church_id = NEW.church_id
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Profile belongs to another church.';
  END IF;
  SELECT * INTO v_person FROM public.people WHERE id = NEW.person_id FOR UPDATE;
  IF FOUND THEN
    IF private.resolve_person_write_church(NEW.person_id) IS DISTINCT FROM NEW.church_id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Church transfer requires a dedicated workflow.';
    END IF;
    IF coalesce(auth.role(), '') = 'authenticated'
       AND NOT coalesce(public.can_manage_department(NEW.church_id, NEW.department_id), false)
       AND v_person.primary_profile_id IS DISTINCT FROM auth.uid()
       AND NOT coalesce(private.can_claim_verified_person(NEW.person_id, NEW.profile_id, NEW.full_name, NEW.phone), false)
       AND NOT EXISTS (
         SELECT 1 FROM public.memberships m
         LEFT JOIN public.groups g ON g.id=m.group_id AND g.church_id=m.church_id
         WHERE m.person_id = NEW.person_id AND m.church_id = NEW.church_id
           AND public.check_group_leader_permission(m.church_id, m.department_id, g.name)
       )
       AND NOT EXISTS (
         -- Only a server-created affiliation for this exact pending directory.
         -- Authenticated clients have no membership write policy.
         SELECT 1 FROM public.memberships m
         WHERE TG_OP='INSERT' AND m.legacy_member_directory_id=NEW.id
           AND m.person_id=NEW.person_id AND m.church_id=NEW.church_id
           AND m.department_id IS NOT DISTINCT FROM NEW.department_id
           AND public.check_group_leader_permission(NEW.church_id,NEW.department_id,NEW.group_name)
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Person is outside your management scope.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;


-- Component: canonical_people_admin_scope
ALTER POLICY "People current affiliation or self" ON public.people USING (
 public.check_is_master()
 OR primary_profile_id = auth.uid()
 OR EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.person_id=people.id)
 OR public.is_admin_approved(people.church_id)
 OR EXISTS (
   SELECT 1 FROM public.memberships managed
   WHERE managed.person_id=people.id AND managed.church_id=people.church_id
    AND public.can_manage_department(managed.church_id,managed.department_id)
 )
 OR EXISTS (
  SELECT 1 FROM public.memberships m
  WHERE m.person_id=people.id AND m.church_id=public.get_my_church_id()
   AND m.status='active' AND m.starts_at<=now()
   AND (m.ends_at IS NULL OR m.ends_at>now())
 )
);

-- Component: canonical_transfer_pool_scope
-- Approved department staff may find same-church graduates for intake.
-- This grants no prayer access and retains current-church person isolation.
CREATE OR REPLACE FUNCTION public.can_access_department_transfer_pool(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
 SELECT coalesce(public.can_manage_department(p_church_id, NULL), false)
 OR EXISTS (
   SELECT 1 FROM public.account_admin_scopes s
   WHERE s.account_id=auth.uid() AND s.church_id=p_church_id
     AND s.status='active' AND s.starts_at<=now() AND (s.ends_at IS NULL OR s.ends_at>now())
     AND public.can_manage_department(p_church_id,s.department_id)
 );
$function$;
REVOKE ALL ON FUNCTION public.can_access_department_transfer_pool(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_access_department_transfer_pool(uuid) TO authenticated,service_role;
ALTER POLICY department_transfers_read_same_church ON public.department_transfers
USING (public.can_access_department_transfer_pool(church_id));
ALTER POLICY department_transfer_members_read_same_church ON public.department_transfer_members
USING (EXISTS (SELECT 1 FROM public.department_transfers t WHERE t.id=transfer_id AND public.can_access_department_transfer_pool(t.church_id)));
ALTER POLICY people_department_transfer_read ON public.people
USING (public.check_is_master() OR EXISTS (
 SELECT 1 FROM public.department_transfer_members tm JOIN public.department_transfers t ON t.id=tm.transfer_id
 WHERE tm.person_id=people.id AND people.church_id=t.church_id AND public.can_access_department_transfer_pool(t.church_id)
));

-- Component: canonical_transfer_admin_scope
-- Graduation requires source scope; acceptance requires every destination scope.
CREATE OR REPLACE FUNCTION public.accept_department_transfer_members(p_transfer_id uuid, p_assignments jsonb, p_started_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS TABLE(person_id uuid, membership_id uuid, destination_department_id uuid, destination_group_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamptz := now();
  v_started_at timestamptz := coalesce(p_started_at, now());
  v_transfer public.department_transfers%rowtype;
  v_transfer_member public.department_transfer_members%rowtype;
  v_destination_department public.departments%rowtype;
  v_destination_group public.groups%rowtype;
  v_person public.people%rowtype;
  v_source_membership public.memberships%rowtype;
  v_destination_detail public.person_department_details%rowtype;
  v_directory_id uuid;
  v_membership_id uuid;
  v_full_name text;
  v_phone text;
  v_assignment record;
  v_assignment_count integer;
  v_pending_count integer;
  v_accepted_count integer;
begin
  if p_transfer_id is null then
    raise exception using errcode = '23514', message = 'Transfer ID is required.';
  end if;

  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array' then
    raise exception using errcode = '23514', message = 'Transfer assignments must be a JSON array.';
  end if;

  select count(*)::integer
  into v_assignment_count
  from jsonb_array_elements(p_assignments);

  if v_assignment_count = 0 or v_assignment_count > 1000 then
    raise exception using errcode = '23514', message = 'One to one thousand transfer assignments are required.';
  end if;

  if exists (
    select 1
    from jsonb_array_elements(p_assignments) as element(value)
    where jsonb_typeof(element.value) <> 'object'
  ) then
    raise exception using errcode = '23514', message = 'Each transfer assignment must be an object.';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    where assignment.person_id is null
      or assignment.destination_department_id is null
  ) then
    raise exception using errcode = '23514', message = 'Person and destination department are required.';
  end if;

  if exists (
    select assignment.person_id
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    group by assignment.person_id
    having count(*) > 1
  ) then
    raise exception using errcode = '23505', message = 'Duplicate transfer assignment.';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(format('department-transfer:%s', p_transfer_id), 0)
  );

  select *
  into v_transfer
  from public.department_transfers t
  where t.id = p_transfer_id
  for update;

  if not found then
    raise exception using errcode = 'P0002', message = 'Transfer not found.';
  end if;

  if coalesce((select auth.jwt() ->> 'role'), '') <> 'service_role'
     and not (
       coalesce(public.check_is_master(), false)
       or coalesce(public.is_admin_approved(v_transfer.church_id), false)
       or (jsonb_array_length(p_assignments) > 0 AND NOT EXISTS (
         SELECT 1 FROM jsonb_to_recordset(p_assignments) AS requested(destination_department_id uuid)
         WHERE NOT coalesce(public.can_manage_department(v_transfer.church_id, requested.destination_department_id), false)
       ))
     ) then
    raise exception using errcode = '42501', message = 'Approved church administrator required.';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    where not exists (
      select 1
      from public.department_transfer_members tm
      where tm.transfer_id = v_transfer.id
        and tm.person_id = assignment.person_id
    )
  ) then
    raise exception using errcode = '23514', message = 'Person is not in this graduation batch.';
  end if;

  -- Lock transfer-member rows in the same order for every caller. This makes
  -- concurrent partial acceptance calls wait instead of interleaving state.
  perform 1
  from public.department_transfer_members tm
  join jsonb_to_recordset(p_assignments) as assignment(
    person_id uuid,
    destination_department_id uuid,
    destination_group_id uuid
  ) on assignment.person_id = tm.person_id
  where tm.transfer_id = v_transfer.id
  order by tm.person_id
  for update;

  if exists (
    select 1
    from public.department_transfer_members tm
    join jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    ) on assignment.person_id = tm.person_id
    where tm.transfer_id = v_transfer.id
      and tm.status <> 'pending'
  ) then
    raise exception using errcode = '23505', message = 'Transfer member already accepted.';
  end if;

  -- Person locks and destination validation happen before each write. Any
  -- invalid assignment aborts the entire RPC, so a partial handoff cannot be
  -- committed accidentally.
  for v_assignment in
    select assignment.person_id,
           assignment.destination_department_id,
           assignment.destination_group_id
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    order by assignment.person_id
  loop
    select *
    into v_transfer_member
    from public.department_transfer_members tm
    where tm.transfer_id = v_transfer.id
      and tm.person_id = v_assignment.person_id
    for update;

    if v_transfer_member.status <> 'pending' then
      raise exception using errcode = '23505', message = 'Transfer member already accepted.';
    end if;

    select *
    into v_person
    from public.people p
    where p.id = v_assignment.person_id
    for update;

    if not found then
      raise exception using errcode = '23503', message = 'Person not found.';
    end if;

    if v_assignment.destination_department_id = v_transfer.source_department_id then
      raise exception using errcode = '23514', message = 'Destination department must differ from source department.';
    end if;

    select *
    into v_destination_department
    from public.departments d
    where d.id = v_assignment.destination_department_id
      and d.church_id = v_transfer.church_id
      and d.is_active is not false
    for share;

    if not found then
      raise exception using errcode = '23514', message = 'Destination department is not active in this church.';
    end if;

    if v_assignment.destination_group_id is not null then
      select *
      into v_destination_group
      from public.groups g
      where g.id = v_assignment.destination_group_id
        and g.church_id = v_transfer.church_id
        and g.department_id = v_destination_department.id
        and g.is_active is not false
        and (g.ended_at is null or g.ended_at >= v_started_at)
      for share;

      if not found then
        raise exception using errcode = '23514', message = 'Destination group is not active in the destination department.';
      end if;
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id <> v_transfer.church_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23514', message = 'A different church period overlaps the destination period.';
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_transfer.source_department_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23514', message = 'Source department affiliation is still active.';
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_destination_department.id
        and m.group_id is not distinct from v_assignment.destination_group_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23505', message = 'Person already has an active membership in this destination group.';
    end if;

    -- Resolve display fields from the canonical person. Source directory
    -- aliases are historical projections and must not become the new row's
    -- person-wide identity values.
    v_source_membership := null;
    if (v_transfer_member.metadata ->> 'source_membership_id') is not null then
      select m.*
      into v_source_membership
      from public.memberships m
      join public.person_department_lifecycle_events e
        on e.id = v_transfer_member.source_lifecycle_event_id
       and e.person_id = v_transfer_member.person_id
       and e.church_id = m.church_id
       and e.department_id = m.department_id
       and e.action = 'archive'
      where m.id = (v_transfer_member.metadata ->> 'source_membership_id')::uuid
        and m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_transfer.source_department_id
        and m.archived_by_event_id = e.id
      limit 1;
    end if;

    v_full_name := coalesce(nullif(btrim(v_person.display_name), ''), '성도');
    v_phone := v_person.normalized_phone;

    -- Destination details belong to the destination department. Preserve an
    -- existing canonical row; a new department starts with an empty detail row.
    insert into public.person_department_details (
      person_id,
      department_id
    )
    values (
      v_person.id,
      v_destination_department.id
    )
    on conflict on constraint person_department_details_pkey do nothing;

    select pdd.*
    into v_destination_detail
    from public.person_department_details AS pdd
    where pdd.person_id = v_person.id
      and pdd.department_id = v_destination_department.id;

    -- A new directory projection keeps the existing admin roster usable while
    -- preserving the source department row. Private source notes and account
    -- links are deliberately not copied to the new projection.
    insert into public.member_directory (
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
      is_linked,
      profile_id,
      is_active,
      joined_at,
      person_id
    )
    values (
      v_transfer.church_id,
      v_destination_department.id,
      v_full_name,
      v_phone,
      case when v_assignment.destination_group_id is null then null else v_destination_group.name end,
      'member',
      v_destination_detail.family_name,
      v_destination_detail.spouse_name,
      v_destination_detail.children_info,
      v_person.birth_date,
      v_person.wedding_anniversary,
      v_destination_detail.notes,
      v_person.avatar_url,
      false,
      null,
      true,
      v_started_at,
      v_person.id
    )
    returning id into v_directory_id;

    -- Current deployments have the legacy-to-canonical trigger. Resolve that
    -- membership if it exists; the fallback keeps this candidate compatible
    -- with the later direct-canonical write switch.
    select m.id
    into v_membership_id
    from public.memberships m
    where m.person_id = v_person.id
      and m.church_id = v_transfer.church_id
      and m.department_id = v_destination_department.id
      and m.legacy_member_directory_id = v_directory_id
      and m.status = 'active'
    order by m.created_at desc, m.id
    limit 1
    for update;

    if v_membership_id is null then
      insert into public.memberships (
        person_id,
        church_id,
        department_id,
        group_id,
        role,
        status,
        starts_at,
        ends_at,
        legacy_member_directory_id
      )
      values (
        v_person.id,
        v_transfer.church_id,
        v_destination_department.id,
        v_assignment.destination_group_id,
        'member',
        'active',
        v_started_at,
        null,
        v_directory_id
      )
      returning id into v_membership_id;
    else
      update public.memberships m
      set department_id = v_destination_department.id,
          group_id = v_assignment.destination_group_id,
          role = 'member',
          status = 'active',
          starts_at = v_started_at,
          ends_at = null,
          updated_at = v_now
      where m.id = v_membership_id;
    end if;

    update public.department_transfer_members tm
    set status = 'accepted',
        destination_department_id = v_destination_department.id,
        destination_group_id = v_assignment.destination_group_id,
        destination_membership_id = v_membership_id,
        destination_member_directory_id = v_directory_id,
        accepted_by = auth.uid(),
        accepted_at = v_now,
        updated_at = v_now,
        metadata = coalesce(tm.metadata, '{}'::jsonb) || jsonb_build_object(
          'source', 'accept_department_transfer_members'
        )
    where tm.id = v_transfer_member.id;

    person_id := v_person.id;
    membership_id := v_membership_id;
    destination_department_id := v_destination_department.id;
    destination_group_id := v_assignment.destination_group_id;
    return next;
  end loop;

  select
    count(*) filter (where tm.status = 'pending')::integer,
    count(*) filter (where tm.status = 'accepted')::integer
  into v_pending_count, v_accepted_count
  from public.department_transfer_members tm
  where tm.transfer_id = v_transfer.id;

  update public.department_transfers t
  set status = case
        when v_pending_count = 0 then 'completed'
        when v_accepted_count = 0 then 'pending'
        else 'partial'
      end,
      handoff_by = auth.uid(),
      handoff_at = v_now,
      completed_by = case when v_pending_count = 0 then auth.uid() else null end,
      completed_at = case when v_pending_count = 0 then v_now else null end,
      updated_at = v_now
  where t.id = v_transfer.id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.graduate_department_members(p_church_id uuid, p_source_department_id uuid, p_graduation_year integer, p_person_ids uuid[] DEFAULT NULL::uuid[])
 RETURNS TABLE(transfer_id uuid, member_count integer, status text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamptz := now();
  v_transfer public.department_transfers%rowtype;
  v_source_department public.departments%rowtype;
  v_person public.people%rowtype;
  v_source_membership public.memberships%rowtype;
  v_existing_member public.department_transfer_members%rowtype;
  v_person_id uuid;
  v_archive_event_id uuid;
  v_member_count integer;
begin
  if p_church_id is null or p_source_department_id is null then
    raise exception using errcode = '23514', message = 'Church and source department are required.';
  end if;

  if p_graduation_year is null or p_graduation_year < 1900 or p_graduation_year > 2200 then
    raise exception using errcode = '23514', message = 'Graduation year must be between 1900 and 2200.';
  end if;

  if coalesce((select auth.jwt() ->> 'role'), '') <> 'service_role'
     and not (
       coalesce(public.check_is_master(), false)
       or coalesce(public.can_manage_department(p_church_id, p_source_department_id), false)
     ) then
    raise exception using errcode = '42501', message = 'Approved church administrator required.';
  end if;

  -- Serialise the same church/source/year batch. The lock also makes retries
  -- deterministic when two administrators select the same graduating class.
  perform pg_advisory_xact_lock(
    hashtextextended(
      format('department-graduation:%s:%s:%s', p_church_id, p_source_department_id, p_graduation_year),
      0
    )
  );

  select *
  into v_source_department
  from public.departments d
  where d.id = p_source_department_id
    and d.church_id = p_church_id
    and d.is_active is not false
  for update;

  if not found then
    raise exception using errcode = '23514', message = 'Source department does not belong to this church.';
  end if;

  insert into public.department_transfers (
    church_id,
    source_department_id,
    graduation_year,
    status,
    created_by,
    handoff_by,
    handoff_at,
    metadata
  )
  values (
    p_church_id,
    p_source_department_id,
    p_graduation_year,
    'pending',
    auth.uid(),
    auth.uid(),
    v_now,
    jsonb_build_object('source', 'graduate_department_members')
  )
  on conflict (church_id, source_department_id, graduation_year) do nothing
  returning * into v_transfer;

  if not found then
    select *
    into v_transfer
    from public.department_transfers t
    where t.church_id = p_church_id
      and t.source_department_id = p_source_department_id
      and t.graduation_year = p_graduation_year
    for update;
  end if;

  if p_person_ids is not null and exists (
    select 1
    from unnest(p_person_ids) as requested(person_id)
    where requested.person_id is null
  ) then
    raise exception using errcode = '23514', message = 'Graduation person IDs cannot be null.';
  end if;

  if p_person_ids is not null and exists (
    select requested.person_id
    from unnest(p_person_ids) as requested(person_id)
    group by requested.person_id
    having count(*) > 1
  ) then
    raise exception using errcode = '23505', message = 'Duplicate graduation person IDs are not allowed.';
  end if;

  -- Lock source rows in person order before calling the existing lifecycle
  -- RPC. The RPC closes all active affiliations for one person and writes the
  -- canonical archive event used by the existing archive/restore screens.
  perform 1
  from public.memberships m
  where m.church_id = p_church_id
    and m.department_id = p_source_department_id
    and m.status = 'active'
  order by m.person_id, m.id
  for update;

  for v_person_id in
    select target.person_id
    from (
      select distinct requested.person_id
      from unnest(p_person_ids) as requested(person_id)
      where p_person_ids is not null
      union
      select distinct m.person_id
      from public.memberships m
      where p_person_ids is null
        and m.church_id = p_church_id
        and m.department_id = p_source_department_id
        and m.status = 'active'
        and m.starts_at <= v_now
        and (m.ends_at is null or m.ends_at > v_now)
    ) target
    order by target.person_id
  loop
    select *
    into v_existing_member
    from public.department_transfer_members tm
    where tm.transfer_id = v_transfer.id
      and tm.person_id = v_person_id
    for update;

    if found then
      -- Retrying a graduation is idempotent for members already recorded in
      -- this immutable class. Acceptance itself remains non-idempotent and is
      -- rejected by the acceptance RPC below.
      continue;
    end if;

    if v_transfer.status = 'completed' then
      raise exception using errcode = '55000', message = 'Graduation batch already completed.';
    end if;

    select *
    into v_person
    from public.people p
    where p.id = v_person_id
    for update;

    if not found then
      raise exception using errcode = '23503', message = 'Person not found.';
    end if;

    select *
    into v_source_membership
    from public.memberships m
    where m.person_id = v_person_id
      and m.church_id = p_church_id
      and m.department_id = p_source_department_id
      and m.status = 'active'
      and m.starts_at <= v_now
      and (m.ends_at is null or m.ends_at > v_now)
    order by m.starts_at desc, m.created_at desc, m.id
    limit 1
    for update;

    if not found then
      raise exception using errcode = '23514', message = 'Person is not an active member of the source department.';
    end if;

    perform public.set_person_department_active_status(
      v_person_id,
      p_church_id,
      p_source_department_id,
      false
    );

    select e.id
    into v_archive_event_id
    from public.person_department_lifecycle_events e
    where e.person_id = v_person_id
      and e.church_id = p_church_id
      and e.department_id = p_source_department_id
      and e.action = 'archive'
    order by e.occurred_at desc, e.id desc
    limit 1;

    if v_archive_event_id is null then
      raise exception using errcode = '23514', message = 'Canonical graduation archive event was not recorded.';
    end if;

    update public.person_department_lifecycle_events e
    set metadata = coalesce(e.metadata, '{}'::jsonb) || jsonb_build_object(
      'source', 'department_transfer',
      'department_transfer_id', v_transfer.id,
      'graduation_year', p_graduation_year,
      'graduated_at', v_now
    )
    where e.id = v_archive_event_id;

    insert into public.department_transfer_members (
      transfer_id,
      person_id,
      source_lifecycle_event_id,
      status,
      metadata
    )
    values (
      v_transfer.id,
      v_person_id,
      v_archive_event_id,
      'pending',
      jsonb_build_object(
        'source_membership_id', v_source_membership.id,
        'graduation_year', p_graduation_year
      )
    );
  end loop;

  select count(*)::integer
  into v_member_count
  from public.department_transfer_members tm
  where tm.transfer_id = v_transfer.id;

  update public.department_transfers t
  set updated_at = v_now
  where t.id = v_transfer.id;

  return query
  select t.id, v_member_count, t.status
  from public.department_transfers t
  where t.id = v_transfer.id;
end;
$function$;


-- Component: canonical_department_runtime_scope
-- Department-aware authority cutover for the seven requested runtime names.
-- This candidate does not change can_manage_department(), private unchecked
-- writers, tables, policies, or any other runtime function.

DO $guard$
BEGIN
  IF to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'can_manage_department(uuid, uuid) must be installed before this candidate.';
  END IF;

  IF to_regprocedure('public.create_regrouping_season(uuid,uuid,text,date)') IS NULL
     OR to_regprocedure('public.create_regrouping_season(uuid,uuid,text,date,date)') IS NULL
     OR to_regprocedure('public.register_current_regrouping_season(uuid,uuid,text,date)') IS NULL
     OR to_regprocedure('public.register_current_regrouping_season(uuid,uuid,text,date,date)') IS NULL
     OR to_regprocedure('public.restore_person_department_affiliation(uuid,uuid,uuid,uuid[])') IS NULL
     OR to_regprocedure('public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb)') IS NULL
     OR to_regprocedure('public.save_regrouping_memberships(uuid,uuid,jsonb,jsonb,date)') IS NULL
     OR to_regprocedure('public.rename_member_directory_group_assignments(uuid,uuid,text,text)') IS NULL
     OR to_regprocedure('public.set_person_department_active_status(uuid,uuid,uuid,boolean)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'One or more targeted runtime overloads are missing.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.create_regrouping_season(p_church_id uuid, p_department_id uuid, p_title text, p_effective_week_date date)
 RETURNS uuid
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select public.create_regrouping_season(
    p_church_id,
    p_department_id,
    p_title,
    p_effective_week_date,
    null::date
  );
$function$;

CREATE OR REPLACE FUNCTION public.create_regrouping_season(p_church_id uuid, p_department_id uuid, p_title text, p_effective_week_date date, p_end_week_date date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season_id uuid;
  v_title text := nullif(btrim(p_title), '');
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if not exists (
    select 1
    from public.departments d
    where d.id = p_department_id
      and d.church_id = p_church_id
  ) then
    raise exception 'department does not belong to church.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
  ) then
    raise exception 'not allowed to create regrouping season.';
  end if;

  if v_title is null then
    raise exception 'title is required.';
  end if;

  if p_effective_week_date is null then
    raise exception 'effective_week_date is required.';
  end if;

  if extract(dow from p_effective_week_date)::integer <> 0 then
    raise exception 'effective_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and extract(dow from p_end_week_date)::integer <> 0 then
    raise exception 'end_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and p_end_week_date < p_effective_week_date then
    raise exception 'end_week_date must be on or after effective_week_date.';
  end if;

  insert into public.regrouping_seasons (
    church_id,
    department_id,
    title,
    effective_week_date,
    end_week_date,
    created_by
  )
  values (
    p_church_id,
    p_department_id,
    v_title,
    p_effective_week_date,
    p_end_week_date,
    auth.uid()
  )
  returning id into v_season_id;

  return v_season_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.register_current_regrouping_season(p_church_id uuid, p_department_id uuid, p_title text, p_effective_week_date date)
 RETURNS uuid
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select public.register_current_regrouping_season(
    p_church_id,
    p_department_id,
    p_title,
    p_effective_week_date,
    null::date
  );
$function$;

CREATE OR REPLACE FUNCTION public.register_current_regrouping_season(p_church_id uuid, p_department_id uuid, p_title text, p_effective_week_date date, p_end_week_date date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season_id uuid;
  v_title text := nullif(btrim(p_title), '');
  v_group_count integer := 0;
  v_assignment_count integer := 0;
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if not exists (
    select 1
    from public.departments d
    where d.id = p_department_id
      and d.church_id = p_church_id
  ) then
    raise exception 'department does not belong to church.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
  ) then
    raise exception 'not allowed to register regrouping season.';
  end if;

  if v_title is null then
    raise exception 'title is required.';
  end if;

  if p_effective_week_date is null then
    raise exception 'effective_week_date is required.';
  end if;

  if extract(dow from p_effective_week_date)::integer <> 0 then
    raise exception 'effective_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and extract(dow from p_end_week_date)::integer <> 0 then
    raise exception 'end_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and p_end_week_date < p_effective_week_date then
    raise exception 'end_week_date must be on or after effective_week_date.';
  end if;

  if exists (
    select 1
    from public.regrouping_seasons s
    where s.church_id = p_church_id
      and s.department_id = p_department_id
      and s.status = 'applied'
      and s.effective_week_date <= p_effective_week_date
      and (s.end_week_date is null or s.end_week_date >= p_effective_week_date)
  ) then
    raise exception 'an applied regrouping season already covers this week.';
  end if;

  select count(*)
  into v_group_count
  from public.groups g
  where g.church_id = p_church_id
    and g.department_id = p_department_id
    and g.is_active is not false;

  select count(*)
  into v_assignment_count
  from public.memberships m
  where m.church_id = p_church_id
    and m.department_id = p_department_id
    and m.status = 'active';

  if v_group_count = 0 and v_assignment_count = 0 then
    raise exception 'there is no active grouping to register.';
  end if;

  insert into public.regrouping_seasons (
    church_id,
    department_id,
    title,
    status,
    effective_week_date,
    end_week_date,
    created_by,
    applied_by,
    applied_at
  )
  values (
    p_church_id,
    p_department_id,
    v_title,
    'applied',
    p_effective_week_date,
    p_end_week_date,
    auth.uid(),
    auth.uid(),
    now()
  )
  returning id into v_season_id;

  insert into public.regrouping_plan_groups (
    season_id,
    source_group_id,
    name,
    color_hex,
    sort_order,
    leader_person_id,
    starts_week_date,
    ends_week_date
  )
  select
    v_season_id,
    g.id,
    g.name,
    g.color_hex,
    row_number() over (order by lower(g.name), g.created_at, g.id)::integer - 1,
    (
      select lm.person_id
      from public.memberships lm
      where lm.church_id = p_church_id
        and lm.department_id = p_department_id
        and lm.group_id = g.id
        and lm.status = 'active'
        and lm.role = 'leader'
      order by lm.updated_at desc nulls last, lm.starts_at desc nulls last, lm.id
      limit 1
    ),
    greatest(coalesce(public.phase3_week_start(g.active_from), p_effective_week_date), p_effective_week_date),
    p_end_week_date
  from public.groups g
  where g.church_id = p_church_id
    and g.department_id = p_department_id
    and g.is_active is not false
  order by lower(g.name), g.created_at, g.id;

  insert into public.regrouping_plan_assignments (
    season_id,
    plan_group_id,
    person_id,
    role_in_group,
    sort_order,
    source_membership_id,
    source_member_directory_id,
    starts_week_date,
    ends_week_date
  )
  with ranked_memberships as (
    select
      m.*,
      row_number() over (
        partition by m.person_id, m.group_id
        order by m.updated_at desc nulls last, m.starts_at desc nulls last, m.id
      ) as duplicate_rank
    from public.memberships m
    where m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status = 'active'
  ),
  canonical_memberships as (
    select *
    from ranked_memberships
    where duplicate_rank = 1
  ),
  mapped_memberships as (
    select
      cm.id as membership_id,
      cm.person_id,
      cm.legacy_member_directory_id,
      case
        when cm.role = 'leader' then 'leader'
        else 'member'
      end as plan_role,
      rpg.id as plan_group_id,
      coalesce(p.display_name, md.full_name, '') as display_name,
      greatest(coalesce(public.phase3_week_start(cm.starts_at::date), p_effective_week_date), p_effective_week_date) as starts_week_date
    from canonical_memberships cm
    left join public.regrouping_plan_groups rpg
      on rpg.season_id = v_season_id
     and rpg.source_group_id = cm.group_id
    left join public.people p on p.id = cm.person_id
    left join public.member_directory md on md.id = cm.legacy_member_directory_id
  )
  select
    v_season_id,
    mapped.plan_group_id,
    mapped.person_id,
    mapped.plan_role,
    row_number() over (
      partition by mapped.plan_group_id
      order by case when mapped.plan_role = 'leader' then 0 else 1 end,
               lower(mapped.display_name),
               mapped.person_id
    )::integer - 1,
    mapped.membership_id,
    mapped.legacy_member_directory_id,
    mapped.starts_week_date,
    p_end_week_date
  from mapped_memberships mapped
  where mapped.person_id is not null
  on conflict do nothing;

  update public.regrouping_seasons
  set updated_at = now()
  where id = v_season_id;

  return v_season_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.rename_member_directory_group_assignments(p_church_id uuid, p_department_id uuid, p_old_group_name text, p_new_group_name text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE changed integer; actual_name text;
BEGIN
 IF coalesce(auth.role(),'')<>'service_role' AND (
  auth.uid() IS NULL OR NOT (coalesce(public.check_is_master(),false) OR coalesce(public.can_manage_department(p_church_id, p_department_id),false))
 ) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Approved church administrator required.'; END IF;
 IF p_church_id IS NULL OR p_department_id IS NULL OR NOT EXISTS(
  SELECT 1 FROM public.departments WHERE id=p_department_id AND church_id=p_church_id
 ) OR nullif(btrim(p_old_group_name),'') IS NULL OR nullif(btrim(p_new_group_name),'') IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Valid church, department and group names required.';
 END IF;
 SELECT name INTO actual_name FROM public.groups WHERE church_id=p_church_id AND department_id=p_department_id AND btrim(name)=btrim(p_new_group_name);
 IF actual_name IS NULL OR EXISTS(SELECT 1 FROM public.groups WHERE church_id=p_church_id AND department_id=p_department_id AND btrim(name)=btrim(p_old_group_name) AND btrim(name)<>btrim(p_new_group_name)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Rename the group record before synchronizing its projection.';
 END IF;
 UPDATE public.member_directory SET group_name=actual_name
 WHERE church_id=p_church_id AND department_id=p_department_id
  AND btrim(group_name)=btrim(p_old_group_name) AND is_active IS NOT FALSE;
 GET DIAGNOSTICS changed=ROW_COUNT;
 RETURN changed;
END $function$;

CREATE OR REPLACE FUNCTION public.restore_person_department_affiliation(p_person_id uuid, p_church_id uuid, p_department_id uuid, p_group_ids uuid[] DEFAULT NULL::uuid[])
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamp with time zone := now();
  v_archive_event_id uuid;
  v_restore_event_id uuid;
  v_restore_cutoff timestamp with time zone;
  v_has_active_memberships boolean := false;
  v_selected_membership public.memberships%rowtype;
  v_directory_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' and not (
    auth.uid() is not null and (
      coalesce(public.check_is_master(), false)
      or coalesce(public.can_manage_department(p_church_id, p_department_id), false)
    )
  ) then raise exception using errcode='42501',message='Approved church administrator required.'; end if;
  if not exists(select 1 from public.departments d where d.id=p_department_id and d.church_id=p_church_id) then
    raise exception using errcode='23514',message='Department belongs to another church.';
  end if;

  if p_person_id is null then
    raise exception 'person_id is required.';
  end if;

  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(
      format('person-department-lifecycle:%s:%s:%s', p_person_id, p_church_id, p_department_id),
      0
    )
  );

  select e.id
  into v_archive_event_id
  from public.person_department_lifecycle_events e
  where e.person_id = p_person_id
    and e.church_id = p_church_id
    and e.department_id = p_department_id
    and e.action = 'archive'
  order by e.occurred_at desc
  limit 1;

  select max(m.ends_at)
  into v_restore_cutoff
  from public.memberships m
  where m.person_id = p_person_id
    and m.church_id = p_church_id
    and m.department_id = p_department_id
    and m.status in ('inactive', 'ended')
    and m.ends_at is not null;

  insert into public.person_department_lifecycle_events (
    person_id,
    church_id,
    department_id,
    action,
    occurred_at,
    selected_group_ids,
    restored_from_event_id,
    metadata
  )
  values (
    p_person_id,
    p_church_id,
    p_department_id,
    'restore',
    v_now,
    p_group_ids,
    v_archive_event_id,
    jsonb_build_object('source', 'restore_person_department_affiliation')
  )
  returning id into v_restore_event_id;

  -- A restore starts a new current period.  The selected inactive/ended
  -- rows stay as immutable lifecycle history; an already-active group is
  -- reused so the active person/group uniqueness guard cannot be violated.
  for v_selected_membership in
    select distinct on (m.group_id) m.*
    from public.memberships m
    where m.person_id = p_person_id
      and m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status in ('inactive', 'ended')
      and (
        m.group_id is null
        or exists (
          select 1
          from public.groups g
          where g.id = m.group_id
            and g.church_id = m.church_id
            and g.is_active = true
        )
      )
      and (
        (
          p_group_ids is not null
          and (
            (
              cardinality(coalesce(p_group_ids, '{}'::uuid[])) = 0
              and m.group_id is null
            )
            or m.group_id = any(p_group_ids)
          )
        )
        or (
          p_group_ids is null
          and (
            (
              v_archive_event_id is not null
              and m.archived_by_event_id = v_archive_event_id
            )
            or (
              v_archive_event_id is null
              and (
                v_restore_cutoff is null
                or m.ends_at >= v_restore_cutoff - interval '5 seconds'
              )
            )
          )
        )
      )
    order by
      m.group_id,
      m.ends_at desc nulls last,
      m.starts_at desc nulls last,
      m.updated_at desc nulls last,
      m.created_at desc nulls last,
      m.id
  loop
    if exists (
      select 1
      from public.memberships current_membership
      where current_membership.person_id = p_person_id
        and current_membership.church_id = p_church_id
        and current_membership.department_id = p_department_id
        and current_membership.group_id is not distinct from v_selected_membership.group_id
        and current_membership.status = 'active'
    ) then
      continue;
    end if;

    v_directory_id := null;
    if v_selected_membership.legacy_member_directory_id is not null
       and exists (
         select 1
         from public.member_directory md
         where md.id = v_selected_membership.legacy_member_directory_id
           and md.person_id = p_person_id
           and md.church_id = p_church_id
           and md.department_id = p_department_id
       )
    then
      v_directory_id := v_selected_membership.legacy_member_directory_id;
    end if;

    -- Re-home the directory pointer to the new current period.  If another
    -- active row already owns that pointer, the direct person directory
    -- resolver below still rebuilds the projection without violating its
    -- compatibility uniqueness key.
    if v_directory_id is not null
       and exists (
         select 1
         from public.memberships current_membership
         where current_membership.id <> v_selected_membership.id
           and current_membership.person_id = p_person_id
           and current_membership.church_id = p_church_id
           and current_membership.department_id = p_department_id
           and current_membership.legacy_member_directory_id = v_directory_id
           and current_membership.status = 'active'
       )
    then
      v_directory_id := null;
    end if;

    if v_directory_id is not null then
      update public.memberships
      set legacy_member_directory_id = null
      where id = v_selected_membership.id
        and legacy_member_directory_id = v_directory_id;
    end if;

    insert into public.memberships (
      person_id,
      church_id,
      department_id,
      group_id,
      role,
      status,
      starts_at,
      ends_at,
      legacy_member_directory_id,
      archived_by_event_id,
      restored_by_event_id
    )
    values (
      p_person_id,
      p_church_id,
      p_department_id,
      v_selected_membership.group_id,
      v_selected_membership.role,
      'active',
      v_now,
      null,
      v_directory_id,
      null,
      v_restore_event_id
    );
  end loop;

  with ranked_active_memberships as (
    select
      m.id,
      row_number() over (
        partition by m.group_id
        order by
          (directory.is_active is true) desc,
          m.starts_at desc nulls last,
          m.updated_at desc nulls last,
          m.created_at desc
      ) as active_rank
    from public.memberships m
    left join lateral (
      select md.id, md.is_active
      from public.member_directory md
      where md.person_id = m.person_id
        and md.church_id = m.church_id
        and md.department_id = m.department_id
      order by
        (md.id = m.legacy_member_directory_id) desc,
        (md.is_active is true) desc,
        md.created_at desc nulls last,
        md.id
      limit 1
    ) directory on true
    where m.person_id = p_person_id
      and m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status = 'active'
      and m.group_id is not null
  )
  update public.memberships m
  set status = 'inactive',
      ends_at = case
        when m.starts_at is null then coalesce(m.ends_at, v_now)
        else greatest(coalesce(m.ends_at, v_now), m.starts_at)
      end,
      updated_at = v_now
  from ranked_active_memberships ranked
  where m.id = ranked.id
    and ranked.active_rank > 1;

  select exists (
    select 1
    from public.memberships m
    where m.person_id = p_person_id
      and m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status = 'active'
      and m.group_id is not null
  )
  into v_has_active_memberships;

  update public.member_directory md
  set group_name = null
  where md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = false
    and md.group_name is not null
    and md.person_id = p_person_id;

  update public.member_directory md
  set is_active = true,
      left_at = null,
      department_id = canonical.department_id,
      group_name = canonical.group_name,
      role_in_group = coalesce(canonical.role, md.role_in_group, 'member')
  from (
    select distinct on (m.group_id)
      directory.id as resolved_member_directory_id,
      m.department_id,
      g.name as group_name,
      m.role
    from public.memberships m
    join public.groups g
      on g.id = m.group_id
     and g.church_id = m.church_id
    left join lateral (
      select md.id, md.is_active
      from public.member_directory md
      where md.person_id = m.person_id
        and md.church_id = m.church_id
        and md.department_id = m.department_id
      order by
        (md.id = m.legacy_member_directory_id) desc,
        (md.is_active is true) desc,
        md.created_at desc nulls last,
        md.id
      limit 1
    ) directory on true
    where m.person_id = p_person_id
      and m.church_id = p_church_id
      and m.department_id = p_department_id
      and m.status = 'active'
      and m.group_id is not null
      and directory.id is not null
    order by
      m.group_id,
      (directory.is_active is true) desc,
      m.starts_at desc nulls last,
      m.updated_at desc nulls last,
      m.created_at desc
  ) canonical
  where md.id = canonical.resolved_member_directory_id;

  if v_has_active_memberships = false then
    update public.member_directory md
    set is_active = true,
        left_at = null,
        department_id = p_department_id,
        group_name = null,
        role_in_group = coalesce(md.role_in_group, 'member')
    where md.id = (
      select md2.id
      from public.member_directory md2
      where md2.person_id = p_person_id
        and md2.church_id = p_church_id
        and md2.department_id = p_department_id
      order by md2.left_at desc nulls last, md2.created_at desc
      limit 1
    );
  end if;

  return query
  select md.id
  from public.member_directory md
  where md.person_id = p_person_id
    and md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = true;
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if not (
    coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
  ) then
    raise exception 'not allowed to save regrouping memberships.';
  end if;

  return query
  select saved.member_directory_id
  from public.save_regrouping_memberships_unchecked(
    p_church_id,
    p_department_id,
    p_groups,
    p_assignments
  ) as saved;
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb, p_effective_week_date date)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if not (
    coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(p_church_id, p_department_id)
  ) then
    raise exception 'not allowed to save regrouping memberships.';
  end if;

  return query
  select saved.member_directory_id
  from public.save_regrouping_memberships_unchecked(
    p_church_id,
    p_department_id,
    p_groups,
    p_assignments,
    p_effective_week_date
  ) as saved;
end;
$function$;

CREATE OR REPLACE FUNCTION public.set_person_department_active_status(p_person_id uuid, p_church_id uuid, p_department_id uuid, p_is_active boolean)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamp with time zone := now();
  v_archive_event_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' and not (
    auth.uid() is not null and (
      coalesce(public.check_is_master(), false)
      or coalesce(public.can_manage_department(p_church_id, p_department_id), false)
    )
  ) then raise exception using errcode='42501',message='Approved church administrator required.'; end if;
  if not exists(select 1 from public.departments d where d.id=p_department_id and d.church_id=p_church_id) then
    raise exception using errcode='23514',message='Department belongs to another church.';
  end if;

  if p_person_id is null then
    raise exception 'person_id is required.';
  end if;

  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(
      format('person-department-lifecycle:%s:%s:%s', p_person_id, p_church_id, p_department_id),
      0
    )
  );

  if coalesce(p_is_active, true) = true then
    return query
    select *
    from public.restore_person_department_affiliation(
      p_person_id,
      p_church_id,
      p_department_id,
      null::uuid[]
    );
    return;
  end if;

  insert into public.person_department_lifecycle_events (
    person_id,
    church_id,
    department_id,
    action,
    occurred_at,
    metadata
  )
  values (
    p_person_id,
    p_church_id,
    p_department_id,
    'archive',
    v_now,
    jsonb_build_object('source', 'set_person_department_active_status')
  )
  returning id into v_archive_event_id;

  update public.memberships
  set status = 'inactive',
      ends_at = case
        when starts_at is null then least(coalesce(ends_at, v_now), v_now)
        else greatest(least(coalesce(ends_at, v_now), v_now), starts_at)
      end,
      updated_at = v_now,
      archived_by_event_id = v_archive_event_id,
      restored_by_event_id = null
  where person_id = p_person_id
    and church_id = p_church_id
    and department_id = p_department_id
    and status = 'active';

  update public.member_directory md
  set is_active = false,
      left_at = coalesce(left_at, v_now)
  where md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.person_id = p_person_id;

  return query
  select md.id
  from public.member_directory md
  where md.person_id = p_person_id
    and md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = true;
end;
$function$;


-- Component: canonical_season_admin_scope
-- Department scope for existing season management RPCs. Requires account_admin_scopes.
CREATE OR REPLACE FUNCTION public.apply_regrouping_season(p_season_id uuid)
 RETURNS TABLE(created_group_count integer, ended_group_count integer, created_membership_count integer, ended_membership_count integer, affected_person_count integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_groups jsonb := '[]'::jsonb;
  v_assignments jsonb := '[]'::jsonb;
  v_ended_group_count integer := 0;
  v_ended_membership_count integer := 0;
  v_saved_count integer := 0;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id
  for update;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to apply regrouping season.';
  end if;

  if v_season.status = 'applied' then
    raise exception 'regrouping season already applied.';
  end if;

  if v_season.status in ('cancelled', 'archived') then
    raise exception 'cancelled or archived regrouping seasons cannot be applied.';
  end if;

  if v_season.effective_week_date > (now() at time zone 'Asia/Seoul')::date then
    raise exception 'future regrouping seasons cannot be applied before the effective week.';
  end if;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', coalesce(rpg.source_group_id::text, 'plan-' || rpg.id::text),
      'source_group_id', rpg.source_group_id,
      'name', rpg.name,
      'color_hex', rpg.color_hex,
      'sort_order', rpg.sort_order,
      'leader_person_id', rpg.leader_person_id
    )
    order by rpg.sort_order, rpg.name
  ), '[]'::jsonb)
  into v_groups
  from public.regrouping_plan_groups rpg
  where rpg.season_id = p_season_id
    and rpg.plan_status = 'active';

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', rpa.source_member_directory_id,
      'group_id', case
        when rpg.id is null then null
        else coalesce(rpg.source_group_id::text, 'plan-' || rpg.id::text)
      end,
      'full_name', coalesce(nullif(p.display_name, ''), '이름 없음'),
      'phone', coalesce(nullif(p.normalized_phone, ''), ''),
      'role_in_group', case when rpa.role_in_group = 'leader' then 'leader' else 'member' end,
      'family_name', pd.family_name,
      'spouse_name', pd.spouse_name,
      'children_info', pd.children_info,
      'birth_date', p.birth_date,
      'wedding_anniversary', p.wedding_anniversary,
      'notes', pd.notes,
      'avatar_url', p.avatar_url,
      'person_id', rpa.person_id,
      'phase2_person_id', rpa.person_id,
      'phase2_membership_id', rpa.source_membership_id,
      'profile_id', account.id,
      'sort_order', rpa.sort_order
    )
    order by rpg.sort_order nulls last, rpa.sort_order
  ), '[]'::jsonb)
  into v_assignments
  from public.regrouping_plan_assignments rpa
  left join public.regrouping_plan_groups rpg
    on rpg.id = rpa.plan_group_id
   and rpg.plan_status = 'active'
  join public.people p
    on p.id = rpa.person_id
  left join public.person_department_details pd
    on pd.person_id = p.id and pd.department_id = v_season.department_id
  left join public.profiles account
    on account.id = p.primary_profile_id and account.person_id = p.id
  where rpa.season_id = p_season_id;

  select count(*)::integer
  into v_ended_group_count
  from public.groups g
  where g.church_id = v_season.church_id
    and g.department_id = v_season.department_id
    and g.is_active is not false
    and not exists (
      select 1
      from public.regrouping_plan_groups rpg
      where rpg.season_id = p_season_id
        and rpg.source_group_id = g.id
        and rpg.plan_status = 'active'
    );

  select count(*)::integer
  into v_ended_membership_count
  from public.memberships m
  where m.church_id = v_season.church_id
    and m.department_id = v_season.department_id
    and m.status = 'active'
    and not exists (
      select 1
      from public.regrouping_plan_assignments rpa
      where rpa.season_id = p_season_id
        and rpa.person_id = m.person_id
    );

  with saved as (
    select *
    from public.save_regrouping_memberships(
      v_season.church_id,
      v_season.department_id,
      v_groups,
      v_assignments,
      v_season.effective_week_date
    )
  )
  select count(*)::integer
  into v_saved_count
  from saved;

  update public.regrouping_seasons
  set status = 'applied',
      applied_at = now(),
      applied_by = auth.uid(),
      updated_at = now()
  where id = p_season_id;

  return query
  select
    (
      select count(*)::integer
      from public.regrouping_plan_groups rpg
      where rpg.season_id = p_season_id
        and rpg.source_group_id is null
        and rpg.plan_status = 'active'
    ),
    v_ended_group_count,
    v_saved_count,
    v_ended_membership_count,
    (
      select count(distinct rpa.person_id)::integer
      from public.regrouping_plan_assignments rpa
      where rpa.season_id = p_season_id
    );
end;
$function$;

CREATE OR REPLACE FUNCTION public.delete_pending_regrouping_season(p_season_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
begin
  if p_season_id is null then
    raise exception 'season_id is required.';
  end if;

  select *
    into v_season
    from public.regrouping_seasons
   where id = p_season_id
   for update;

  if not found then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to delete regrouping season.';
  end if;

  if v_season.status not in ('draft', 'ready') then
    raise exception 'only pending regrouping seasons can be deleted.';
  end if;

  delete from public.regrouping_plan_assignments
   where season_id = p_season_id;

  delete from public.regrouping_plan_groups
   where season_id = p_season_id;

  delete from public.regrouping_seasons
   where id = p_season_id;

  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION public.repair_applied_regrouping_live_state(p_season_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_today date := (now() at time zone 'Asia/Seoul')::date;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    session_user in ('postgres', 'service_role', 'supabase_admin')
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to repair applied regrouping season.';
  end if;

  create temporary table if not exists pg_temp.regrouping_live_group_resolution (
    plan_group_id uuid primary key,
    live_group_id uuid not null,
    plan_status text,
    starts_week_date date,
    ends_week_date date,
    is_new_member_group boolean,
    climbing_threshold integer
  ) on commit drop;

  truncate table pg_temp.regrouping_live_group_resolution;

  insert into pg_temp.regrouping_live_group_resolution (
    plan_group_id,
    live_group_id,
    plan_status,
    starts_week_date,
    ends_week_date,
    is_new_member_group,
    climbing_threshold
  )
  select
    rpg.id,
    coalesce(rpg.source_group_id, live_group.id),
    coalesce(nullif(rpg.plan_status, ''), 'active'),
    greatest(coalesce(rpg.starts_week_date, v_season.effective_week_date), v_season.effective_week_date),
    case
      when rpg.ends_week_date is not null and rpg.ends_week_date < v_season.effective_week_date
        then v_season.end_week_date
      else coalesce(rpg.ends_week_date, v_season.end_week_date)
    end,
    coalesce(rpg.is_new_member_group, false),
    case
      when coalesce(rpg.is_new_member_group, false) then coalesce(rpg.climbing_threshold, 4)
      else null
    end
  from public.regrouping_plan_groups rpg
  left join public.groups live_group
    on live_group.church_id = v_season.church_id
   and live_group.department_id = v_season.department_id
   and live_group.name = rpg.name
  where rpg.season_id = p_season_id
    and coalesce(rpg.source_group_id, live_group.id) is not null
  on conflict (plan_group_id) do update
  set live_group_id = excluded.live_group_id,
      plan_status = excluded.plan_status,
      starts_week_date = excluded.starts_week_date,
      ends_week_date = excluded.ends_week_date,
      is_new_member_group = excluded.is_new_member_group,
      climbing_threshold = excluded.climbing_threshold;

  update public.regrouping_plan_groups rpg
  set source_group_id = resolved.live_group_id,
      starts_week_date = resolved.starts_week_date,
      ends_week_date = resolved.ends_week_date
  from pg_temp.regrouping_live_group_resolution resolved
  where rpg.id = resolved.plan_group_id
    and (
      rpg.source_group_id is distinct from resolved.live_group_id
      or rpg.starts_week_date is distinct from resolved.starts_week_date
      or rpg.ends_week_date is distinct from resolved.ends_week_date
    );

  update public.groups g
  set is_new_member_group = resolved.is_new_member_group,
      climbing_threshold = resolved.climbing_threshold,
      active_from = case
        when resolved.plan_status = 'active' then resolved.starts_week_date
        when g.active_from is null then resolved.starts_week_date
        else greatest(g.active_from, v_season.effective_week_date)
      end,
      is_active = (resolved.plan_status = 'active'),
      ended_at = case
        when resolved.plan_status = 'ended' and resolved.ends_week_date is not null
          then resolved.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
        when resolved.plan_status = 'active' then null
        else g.ended_at
      end
  from pg_temp.regrouping_live_group_resolution resolved
  where g.id = resolved.live_group_id
    and g.church_id = v_season.church_id
    and g.department_id = v_season.department_id;

  create temporary table if not exists pg_temp.regrouping_live_membership_targets (
    membership_id uuid primary key,
    starts_week_date date not null,
    ends_week_date date
  ) on commit drop;

  truncate table pg_temp.regrouping_live_membership_targets;

  insert into pg_temp.regrouping_live_membership_targets (
    membership_id,
    starts_week_date,
    ends_week_date
  )
  select
    normalized.membership_id,
    normalized.starts_week_date,
    normalized.ends_week_date
  from (
    select
      ranked.membership_id,
      greatest(ranked.raw_starts_week_date, v_season.effective_week_date) as starts_week_date,
      case
        when ranked.raw_ends_week_date is not null
          and ranked.raw_ends_week_date < greatest(ranked.raw_starts_week_date, v_season.effective_week_date)
          then v_season.end_week_date
        else ranked.raw_ends_week_date
      end as ends_week_date
    from (
      select
        m.id as membership_id,
        coalesce(rpa.starts_week_date, resolved.starts_week_date, v_season.effective_week_date) as raw_starts_week_date,
        coalesce(rpa.ends_week_date, resolved.ends_week_date, v_season.end_week_date) as raw_ends_week_date,
        row_number() over (
          partition by rpa.id
          order by
            case
              when m.legacy_member_directory_id = coalesce(rpa.source_member_directory_id, source_membership.legacy_member_directory_id) then 0
              else 1
            end,
            case when m.person_id = rpa.person_id then 0 else 1 end,
            case when m.status = 'active' then 0 else 1 end,
            m.updated_at desc nulls last,
            m.starts_at desc nulls last,
            m.id
        ) as rn
      from public.regrouping_plan_assignments rpa
      join pg_temp.regrouping_live_group_resolution resolved
        on resolved.plan_group_id = rpa.plan_group_id
       and resolved.plan_status = 'active'
      left join public.memberships source_membership
        on source_membership.id = rpa.source_membership_id
      join public.memberships m
        on m.church_id = v_season.church_id
       and m.department_id = v_season.department_id
       and m.group_id = resolved.live_group_id
       and (
         (
           rpa.person_id is not null
           and m.person_id = rpa.person_id
         )
         or (
           coalesce(rpa.source_member_directory_id, source_membership.legacy_member_directory_id) is not null
           and m.legacy_member_directory_id = coalesce(rpa.source_member_directory_id, source_membership.legacy_member_directory_id)
         )
       )
      where rpa.season_id = p_season_id
        and rpa.plan_group_id is not null
    ) ranked
    where ranked.rn = 1
  ) normalized
  on conflict (membership_id) do update
  set starts_week_date = excluded.starts_week_date,
      ends_week_date = excluded.ends_week_date;

  update public.memberships m
  set starts_at = targets.starts_week_date::timestamp with time zone,
      ends_at = case
        when targets.ends_week_date is not null
          then targets.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
        else null
      end,
      status = case
        when targets.ends_week_date is not null
          and targets.ends_week_date < public.phase3_week_start(v_today)
          then 'ended'
        else 'active'
      end,
      updated_at = now()
  from pg_temp.regrouping_live_membership_targets targets
  where m.id = targets.membership_id;

  update public.memberships m
  set status = 'ended',
      ends_at = least(
        coalesce(m.ends_at, v_season.effective_week_date::timestamp with time zone - interval '1 second'),
        v_season.effective_week_date::timestamp with time zone - interval '1 second'
      ),
      updated_at = now()
  where m.church_id = v_season.church_id
    and m.department_id = v_season.department_id
    and m.status = 'active'
    and m.ends_at is not null
    and m.ends_at < v_season.effective_week_date::timestamp with time zone
    and not exists (
      select 1
      from pg_temp.regrouping_live_membership_targets targets
      where targets.membership_id = m.id
    );
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_regrouping_season_draft(p_season_id uuid, p_groups jsonb, p_assignments jsonb)
 RETURNS TABLE(plan_group_count integer, assignment_count integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_group jsonb;
  v_group_id uuid;
  v_source_group_id uuid;
  v_leader_person_id uuid;
  v_group_name text;
  v_group_status text;
  v_group_starts_week date;
  v_group_ends_week date;
  v_is_new_member_group boolean;
  v_climbing_threshold integer;
  v_assignment jsonb;
  v_plan_group_id uuid;
  v_person_id uuid;
  v_source_membership_id uuid;
  v_source_member_directory_id uuid;
  v_previous_source_group_id uuid;
  v_assignment_starts_week date;
  v_assignment_ends_week date;
  v_role text;
  v_change_type text;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id
  for update;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to save regrouping season.';
  end if;

  if not (
    v_season.status in ('draft', 'ready')
    or (
      v_season.status = 'applied'
      and public.phase3_regrouping_season_is_current(
        v_season.effective_week_date,
        v_season.end_week_date
      )
    )
  ) then
    raise exception 'only draft, ready, or current applied regrouping seasons are editable.';
  end if;

  create temporary table if not exists pg_temp.regrouping_plan_group_input (
    client_group_id text primary key,
    plan_group_id uuid not null
  ) on commit drop;

  truncate table pg_temp.regrouping_plan_group_input;

  delete from public.regrouping_plan_assignments
  where season_id = p_season_id;

  delete from public.regrouping_plan_groups
  where season_id = p_season_id;

  for v_group in
    select value
    from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb)) as g(value)
  loop
    v_group_name := nullif(btrim(v_group->>'name'), '');
    if v_group_name is null then
      continue;
    end if;

    v_group_id := case
      when public.phase3_is_uuid(nullif(v_group->>'plan_group_id', ''))
        then nullif(v_group->>'plan_group_id', '')::uuid
      else gen_random_uuid()
    end;

    v_source_group_id := case
      when public.phase3_is_uuid(nullif(v_group->>'source_group_id', ''))
        then nullif(v_group->>'source_group_id', '')::uuid
      when public.phase3_is_uuid(nullif(v_group->>'id', ''))
           and not public.phase3_is_uuid(nullif(v_group->>'plan_group_id', ''))
        then nullif(v_group->>'id', '')::uuid
      else null
    end;

    v_leader_person_id := case
      when public.phase3_is_uuid(nullif(v_group->>'leader_person_id', ''))
        then nullif(v_group->>'leader_person_id', '')::uuid
      else null
    end;

    v_group_status := case
      when v_group->>'plan_status' = 'ended' then 'ended'
      else 'active'
    end;
    v_is_new_member_group := coalesce((v_group->>'is_new_member_group')::boolean, false);
    v_climbing_threshold := case
      when v_is_new_member_group then coalesce(nullif(v_group->>'climbing_threshold', '')::integer, 4)
      else null
    end;

    v_group_starts_week := coalesce(
      public.phase3_week_start(nullif(v_group->>'starts_week_date', '')::date),
      v_season.effective_week_date
    );
    v_group_ends_week := coalesce(
      public.phase3_week_start(nullif(v_group->>'ends_week_date', '')::date),
      v_season.end_week_date
    );

    if v_group_status = 'ended' and v_group_ends_week is null then
      v_group_ends_week := coalesce(v_season.end_week_date, public.phase3_week_start(current_date));
    end if;

    if v_group_ends_week is not null and v_group_ends_week < v_group_starts_week then
      raise exception 'group end week must be on or after start week.';
    end if;

    insert into public.regrouping_plan_groups (
      id,
      season_id,
      source_group_id,
      name,
      color_hex,
      sort_order,
      leader_person_id,
      starts_week_date,
      ends_week_date,
      plan_status,
      is_new_member_group,
      climbing_threshold
    )
    values (
      v_group_id,
      p_season_id,
      v_source_group_id,
      v_group_name,
      nullif(v_group->>'color_hex', ''),
      coalesce(nullif(v_group->>'sort_order', '')::integer, 0),
      v_leader_person_id,
      v_group_starts_week,
      v_group_ends_week,
      v_group_status,
      v_is_new_member_group,
      v_climbing_threshold
    );

    if nullif(v_group->>'id', '') is not null then
      insert into pg_temp.regrouping_plan_group_input (client_group_id, plan_group_id)
      values (v_group->>'id', v_group_id)
      on conflict (client_group_id) do update
      set plan_group_id = excluded.plan_group_id;
    end if;

    insert into pg_temp.regrouping_plan_group_input (client_group_id, plan_group_id)
    values (v_group_id::text, v_group_id)
    on conflict (client_group_id) do update
    set plan_group_id = excluded.plan_group_id;
  end loop;

  for v_assignment in
    select value
    from jsonb_array_elements(coalesce(p_assignments, '[]'::jsonb)) as a(value)
  loop
    v_person_id := case
      when public.phase3_is_uuid(nullif(coalesce(v_assignment->>'person_id', v_assignment->>'phase2_person_id'), ''))
        then nullif(coalesce(v_assignment->>'person_id', v_assignment->>'phase2_person_id'), '')::uuid
      else null
    end;

    if v_person_id is null then
      continue;
    end if;

    v_plan_group_id := case
      when public.phase3_is_uuid(nullif(v_assignment->>'plan_group_id', ''))
        then nullif(v_assignment->>'plan_group_id', '')::uuid
      when nullif(v_assignment->>'group_id', '') is not null
        then (
          select m.plan_group_id
          from pg_temp.regrouping_plan_group_input m
          where m.client_group_id = v_assignment->>'group_id'
          limit 1
        )
      else null
    end;

    v_source_membership_id := case
      when public.phase3_is_uuid(nullif(v_assignment->>'source_membership_id', ''))
        then nullif(v_assignment->>'source_membership_id', '')::uuid
      when public.phase3_is_uuid(nullif(v_assignment->>'membership_id', ''))
        then nullif(v_assignment->>'membership_id', '')::uuid
      else null
    end;

    v_source_member_directory_id := case
      when public.phase3_is_uuid(nullif(v_assignment->>'source_member_directory_id', ''))
        then nullif(v_assignment->>'source_member_directory_id', '')::uuid
      when public.phase3_is_uuid(nullif(v_assignment->>'id', ''))
        then nullif(v_assignment->>'id', '')::uuid
      else null
    end;

    v_previous_source_group_id := case
      when public.phase3_is_uuid(nullif(v_assignment->>'previous_source_group_id', ''))
        then nullif(v_assignment->>'previous_source_group_id', '')::uuid
      else null
    end;

    v_assignment_starts_week := coalesce(
      public.phase3_week_start(nullif(v_assignment->>'starts_week_date', '')::date),
      v_season.effective_week_date
    );
    v_assignment_ends_week := coalesce(
      public.phase3_week_start(nullif(v_assignment->>'ends_week_date', '')::date),
      v_season.end_week_date
    );

    if v_assignment_ends_week is not null and v_assignment_ends_week < v_assignment_starts_week then
      raise exception 'assignment end week must be on or after start week.';
    end if;

    v_role := coalesce(nullif(v_assignment->>'role_in_group', ''), nullif(v_assignment->>'role', ''), 'member');
    if v_role not in ('leader', 'member', 'admin', 'sub_leader') then
      v_role := 'member';
    end if;

    v_change_type := nullif(v_assignment->>'change_type', '');
    if v_change_type not in ('moved', 'added', 'removed', 'period') then
      v_change_type := null;
    end if;

    insert into public.regrouping_plan_assignments (
      season_id,
      plan_group_id,
      person_id,
      role_in_group,
      sort_order,
      change_type,
      previous_source_group_id,
      previous_group_name,
      source_membership_id,
      source_member_directory_id,
      starts_week_date,
      ends_week_date
    )
    values (
      p_season_id,
      v_plan_group_id,
      v_person_id,
      v_role,
      coalesce(nullif(v_assignment->>'sort_order', '')::integer, 0),
      v_change_type,
      v_previous_source_group_id,
      nullif(btrim(v_assignment->>'previous_group_name'), ''),
      v_source_membership_id,
      v_source_member_directory_id,
      v_assignment_starts_week,
      v_assignment_ends_week
    )
    on conflict do nothing;
  end loop;

  update public.regrouping_seasons
  set updated_at = now()
  where id = p_season_id;

  return query
  select
    (select count(*)::integer from public.regrouping_plan_groups where season_id = p_season_id),
    (select count(*)::integer from public.regrouping_plan_assignments where season_id = p_season_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_current_regrouping_season_plan_from_live(p_season_id uuid)
 RETURNS TABLE(plan_group_count integer, assignment_count integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_season_end_date date;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id
  for update;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to sync regrouping season.';
  end if;

  if v_season.status <> 'applied'
     or not public.phase3_regrouping_season_is_current(
       v_season.effective_week_date,
       v_season.end_week_date
     ) then
    raise exception 'only current applied regrouping seasons can sync live plan rows.';
  end if;

  v_season_end_date := coalesce(v_season.end_week_date + 6, '9999-12-31'::date);

  delete from public.regrouping_plan_assignments
  where season_id = p_season_id;

  delete from public.regrouping_plan_groups
  where season_id = p_season_id;

  insert into public.regrouping_plan_groups (
    season_id,
    source_group_id,
    name,
    color_hex,
    sort_order,
    leader_person_id,
    starts_week_date,
    ends_week_date,
    plan_status
  )
  with eligible_groups as (
    select
      g.*,
      greatest(
        coalesce(public.phase3_week_start(g.active_from), v_season.effective_week_date),
        v_season.effective_week_date
      ) as plan_starts_week,
      case
        when g.is_active is false and g.ended_at is not null
          then greatest(public.phase3_week_start(g.ended_at::date), v_season.effective_week_date)
        else v_season.end_week_date
      end as plan_ends_week,
      case when g.is_active is false then 'ended' else 'active' end as plan_status
    from public.groups g
    where g.church_id = v_season.church_id
      and g.department_id = v_season.department_id
      and (
        g.is_active is not false
        or (
          g.ended_at is not null
          and g.ended_at::date >= v_season.effective_week_date
          and g.ended_at::date <= v_season_end_date
        )
      )
  )
  select
    p_season_id,
    eg.id,
    eg.name,
    eg.color_hex,
    row_number() over (order by case when eg.plan_status = 'ended' then 1 else 0 end, lower(eg.name), eg.created_at, eg.id)::integer - 1,
    (
      select lm.person_id
      from public.memberships lm
      where lm.church_id = v_season.church_id
        and lm.department_id = v_season.department_id
        and lm.group_id = eg.id
        and lm.status = 'active'
        and lm.role = 'leader'
      order by lm.updated_at desc nulls last, lm.starts_at desc nulls last, lm.id
      limit 1
    ),
    eg.plan_starts_week,
    eg.plan_ends_week,
    eg.plan_status
  from eligible_groups eg
  where eg.plan_starts_week <= coalesce(eg.plan_ends_week, eg.plan_starts_week)
  order by case when eg.plan_status = 'ended' then 1 else 0 end, lower(eg.name), eg.created_at, eg.id;

  insert into public.regrouping_plan_assignments (
    season_id,
    plan_group_id,
    person_id,
    role_in_group,
    sort_order,
    source_membership_id,
    source_member_directory_id,
    starts_week_date,
    ends_week_date
  )
  with ranked_memberships as (
    select
      m.*,
      row_number() over (
        partition by m.person_id, m.group_id
        order by m.updated_at desc nulls last, m.starts_at desc nulls last, m.id
      ) as duplicate_rank
    from public.memberships m
    where m.church_id = v_season.church_id
      and m.department_id = v_season.department_id
      and m.status = 'active'
  ),
  canonical_memberships as (
    select *
    from ranked_memberships
    where duplicate_rank = 1
  ),
  mapped_memberships as (
    select
      cm.id as membership_id,
      cm.person_id,
      cm.legacy_member_directory_id,
      case
        when cm.role = 'leader' then 'leader'
        else 'member'
      end as plan_role,
      rpg.id as plan_group_id,
      coalesce(p.display_name, '') as display_name,
      greatest(
        coalesce(public.phase3_week_start(cm.starts_at::date), v_season.effective_week_date),
        v_season.effective_week_date
      ) as starts_week_date
    from canonical_memberships cm
    left join public.regrouping_plan_groups rpg
      on rpg.season_id = p_season_id
     and rpg.source_group_id = cm.group_id
     and rpg.plan_status = 'active'
    left join public.people p on p.id = cm.person_id
    where cm.group_id is null
       or rpg.id is not null
  )
  select
    p_season_id,
    mapped.plan_group_id,
    mapped.person_id,
    mapped.plan_role,
    row_number() over (
      partition by mapped.plan_group_id
      order by case when mapped.plan_role = 'leader' then 0 else 1 end,
               lower(mapped.display_name),
               mapped.person_id
    )::integer - 1,
    mapped.membership_id,
    mapped.legacy_member_directory_id,
    mapped.starts_week_date,
    v_season.end_week_date
  from mapped_memberships mapped
  where mapped.person_id is not null
    and mapped.starts_week_date <= coalesce(v_season.end_week_date, mapped.starts_week_date)
  on conflict do nothing;

  update public.regrouping_seasons
  set updated_at = now()
  where id = p_season_id;

  return query
  select
    (select count(*)::integer from public.regrouping_plan_groups where season_id = p_season_id),
    (select count(*)::integer from public.regrouping_plan_assignments where season_id = p_season_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.update_current_regrouping_group_periods(p_season_id uuid, p_groups jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_group jsonb;
  v_source_group_id uuid;
  v_status text;
  v_current_week date := public.phase3_week_start((now() at time zone 'Asia/Seoul')::date);
  v_starts_week date;
  v_ends_week date;
  v_updated_count integer := 0;
  v_row_count integer := 0;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id
  for update;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to update current regrouping group periods.';
  end if;

  if v_season.status <> 'applied'
     or not public.phase3_regrouping_season_is_current(
       v_season.effective_week_date,
       v_season.end_week_date
     ) then
    raise exception 'only current applied regrouping seasons can update live group periods.';
  end if;

  for v_group in
    select value
    from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb)) as g(value)
  loop
    v_source_group_id := case
      when public.phase3_is_uuid(nullif(v_group->>'source_group_id', ''))
        then nullif(v_group->>'source_group_id', '')::uuid
      else null
    end;

    if v_source_group_id is null then
      continue;
    end if;

    v_status := case
      when v_group->>'plan_status' = 'ended' then 'ended'
      else 'active'
    end;

    v_starts_week := coalesce(
      public.phase3_week_start(nullif(v_group->>'starts_week_date', '')::date),
      v_season.effective_week_date
    );
    if v_starts_week > v_current_week then
      v_starts_week := v_current_week;
    end if;
    if v_starts_week < v_season.effective_week_date then
      v_starts_week := v_season.effective_week_date;
    end if;

    v_ends_week := coalesce(
      public.phase3_week_start(nullif(v_group->>'ends_week_date', '')::date),
      v_season.end_week_date,
      v_current_week
    );

    if v_ends_week < v_starts_week then
      raise exception 'group end week must be on or after start week.';
    end if;

    update public.groups g
    set active_from = v_starts_week,
        is_active = (v_status = 'active'),
        ended_at = case
          when v_status = 'ended'
            then ((v_ends_week + 7)::timestamp - interval '1 second')
          else null
        end
    where g.id = v_source_group_id
      and g.church_id = v_season.church_id
      and g.department_id = v_season.department_id;

    get diagnostics v_row_count = row_count;
    v_updated_count := v_updated_count + v_row_count;
  end loop;

  return v_updated_count;
end;
$function$;

CREATE OR REPLACE FUNCTION public.update_regrouping_season(p_season_id uuid, p_title text, p_effective_week_date date, p_end_week_date date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season public.regrouping_seasons%rowtype;
  v_title text := nullif(btrim(p_title), '');
  v_old_effective_week_date date;
  v_old_end_week_date date;
  v_active_plan_group_count integer := 0;
  v_default_plan_group_count integer := 0;
  v_default_plan_group_start date;
  v_default_plan_group_end date;
begin
  select *
  into v_season
  from public.regrouping_seasons
  where id = p_season_id
  for update;

  if v_season.id is null then
    raise exception 'regrouping season not found.';
  end if;

  if not (
    public.check_is_master()
    or public.can_manage_department(v_season.church_id, v_season.department_id)
  ) then
    raise exception 'not allowed to update regrouping season.';
  end if;

  if v_season.status not in ('draft', 'ready', 'applied') then
    raise exception 'only draft, ready, or applied regrouping season periods are editable.';
  end if;

  if v_title is null then
    raise exception 'title is required.';
  end if;

  if p_effective_week_date is null then
    raise exception 'effective_week_date is required.';
  end if;

  if extract(dow from p_effective_week_date)::integer <> 0 then
    raise exception 'effective_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and extract(dow from p_end_week_date)::integer <> 0 then
    raise exception 'end_week_date must be a Sunday.';
  end if;

  if p_end_week_date is not null and p_end_week_date < p_effective_week_date then
    raise exception 'end_week_date must be on or after effective_week_date.';
  end if;

  v_old_effective_week_date := v_season.effective_week_date;
  v_old_end_week_date := v_season.end_week_date;

  select count(*)::integer
  into v_active_plan_group_count
  from public.regrouping_plan_groups
  where season_id = p_season_id
    and coalesce(plan_status, 'active') <> 'ended';

  select starts_week_date, ends_week_date, count(*)::integer
  into v_default_plan_group_start, v_default_plan_group_end, v_default_plan_group_count
  from public.regrouping_plan_groups
  where season_id = p_season_id
    and coalesce(plan_status, 'active') <> 'ended'
  group by starts_week_date, ends_week_date
  order by count(*) desc
  limit 1;

  if v_default_plan_group_count < greatest(2, ceil(v_active_plan_group_count::numeric * 0.6)::integer) then
    v_default_plan_group_start := null;
    v_default_plan_group_end := null;
  end if;

  update public.regrouping_plan_groups rpg
  set starts_week_date = p_effective_week_date,
      ends_week_date = p_end_week_date,
      updated_at = now()
  where rpg.season_id = p_season_id
    and (
      (
        rpg.starts_week_date is not distinct from v_old_effective_week_date
        and rpg.ends_week_date is not distinct from v_old_end_week_date
      )
      or (
        v_default_plan_group_start is not null
        and rpg.starts_week_date is not distinct from v_default_plan_group_start
        and rpg.ends_week_date is not distinct from v_default_plan_group_end
      )
    );

  update public.regrouping_plan_assignments rpa
  set starts_week_date = p_effective_week_date,
      ends_week_date = p_end_week_date,
      updated_at = now()
  where rpa.season_id = p_season_id
    and (
      (
        rpa.starts_week_date is not distinct from v_old_effective_week_date
        and rpa.ends_week_date is not distinct from v_old_end_week_date
      )
      or (
        v_default_plan_group_start is not null
        and rpa.starts_week_date is not distinct from v_default_plan_group_start
        and rpa.ends_week_date is not distinct from v_default_plan_group_end
      )
    )
    and (
      rpa.plan_group_id is null
      or exists (
        select 1
        from public.regrouping_plan_groups updated_rpg
        where updated_rpg.id = rpa.plan_group_id
          and updated_rpg.season_id = p_season_id
          and updated_rpg.starts_week_date is not distinct from p_effective_week_date
          and updated_rpg.ends_week_date is not distinct from p_end_week_date
      )
    );

  update public.regrouping_seasons
  set title = v_title,
      effective_week_date = p_effective_week_date,
      end_week_date = p_end_week_date,
      updated_at = now()
  where id = p_season_id;
end;
$function$;


-- Component: canonical_attendance_snapshot_department_scope
-- Department-scoped authority for attendance roster snapshots.
--
-- This candidate replaces only the six current snapshot RPC definitions.
-- Snapshot writes and reads are authorized by the snapshot's department,
-- preserving service-role and master maintenance paths while preventing a
-- same-church administrator scope from crossing into another department.
-- The ensure RPC additionally requires the requested week and department to
-- belong to the same church.
--
-- Apply and test only on an isolated local clone. No DEV or remote database
-- access is performed by this file.


DO $guard$
DECLARE
  v_name text;
  v_definition text;
BEGIN
  IF to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL
     OR to_regclass('public.attendance_roster_snapshots') IS NULL
     OR to_regclass('public.attendance_roster_snapshot_members') IS NULL
     OR to_regclass('public.attendance_roster_snapshot_events') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'department scope helper or attendance snapshot tables are missing';
  END IF;

  FOREACH v_name IN ARRAY ARRAY[
    'public.ensure_attendance_roster_snapshot(uuid,uuid)',
    'public.load_missing_group_rosters_into_attendance_snapshot(uuid)',
    'public.add_attendance_roster_snapshot_member(uuid,uuid,uuid,text)',
    'public.load_group_roster_into_attendance_snapshot(uuid,uuid)',
    'public.set_attendance_roster_snapshot_member_included(uuid,boolean,text)',
    'public.set_attendance_roster_snapshot_member_status(uuid,text,text)'
  ] LOOP
    IF to_regprocedure(v_name) IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('required snapshot function is missing: %s', v_name);
    END IF;
    SELECT pg_get_functiondef(v_name::regprocedure)
      INTO v_definition;
    IF coalesce(v_definition, '') !~* 'is_admin_approved' THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('snapshot function already changed or rollback source is unavailable: %s', v_name);
    END IF;
    IF coalesce(v_definition, '') ~* 'member_profiles|group_members'
       AND NOT (
         v_name IN (
           'public.ensure_attendance_roster_snapshot(uuid,uuid)',
           'public.load_group_roster_into_attendance_snapshot(uuid,uuid)'
         )
         AND coalesce(v_definition, '') ~* 'public[.]member_profiles'
         AND coalesce(v_definition, '') !~* 'public[.]group_members'
         AND coalesce(v_definition, '') ~* 'public[.]member_directory'
       ) THEN
      RAISE EXCEPTION USING ERRCODE = '55000',
        MESSAGE = format('snapshot function has a retired table dependency: %s', v_name);
    END IF;
  END LOOP;
END
$guard$;

CREATE OR REPLACE FUNCTION public.add_attendance_roster_snapshot_member(p_snapshot_id uuid, p_person_id uuid, p_group_id uuid DEFAULT NULL::uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_snapshot public.attendance_roster_snapshots%rowtype;
  v_person public.people%rowtype;
  v_group_name text;
  v_membership public.memberships%rowtype;
begin
  select * into v_snapshot
  from public.attendance_roster_snapshots
  where id = p_snapshot_id;

  if v_snapshot.id is null then
    raise exception 'snapshot not found';
  end if;

  if (
    (session_user in ('postgres', 'service_role')
      and coalesce(current_setting('role', true), 'none') in ('none', 'postgres', 'service_role'))
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(
      v_snapshot.church_id,
      v_snapshot.department_id
    )
  ) is not true then
    raise exception using errcode = '42501', message = 'not allowed to edit attendance roster snapshot';
  end if;

  if v_snapshot.status = 'locked' then
    raise exception 'snapshot is locked';
  end if;

  select * into v_person
  from public.people
  where id = p_person_id
    and church_id = v_snapshot.church_id;

  if v_person.id is null then
    raise exception 'person not found in snapshot church';
  end if;

  if p_group_id is not null then
    select name into v_group_name
    from public.groups
    where id = p_group_id
      and department_id = v_snapshot.department_id
      and church_id = v_snapshot.church_id;

    if v_group_name is null then
      raise exception 'group not found in snapshot department';
    end if;
  end if;

  select *
    into v_membership
  from public.memberships m
  where m.person_id = p_person_id
    and m.church_id = v_snapshot.church_id
    and m.department_id = v_snapshot.department_id
    and (p_group_id is null or m.group_id = p_group_id)
  order by
    case when m.status = 'active' then 0 else 1 end,
    m.updated_at desc nulls last
  limit 1;

  insert into public.attendance_roster_snapshot_members (
    snapshot_id,
    person_id,
    membership_id,
    legacy_member_directory_id,
    group_id,
    role,
    display_name,
    group_name,
    attendance_status,
    included,
    source,
    reason
  )
  values (
    p_snapshot_id,
    p_person_id,
    v_membership.id,
    v_membership.legacy_member_directory_id,
    p_group_id,
    coalesce(v_membership.role, 'member'),
    coalesce(nullif(v_person.display_name, ''), '이름 없음'),
    v_group_name,
    'unknown',
    true,
    'manual_add',
    p_reason
  )
  on conflict (snapshot_id, person_id) do update
    set included = true,
        membership_id = excluded.membership_id,
        legacy_member_directory_id = coalesce(excluded.legacy_member_directory_id, attendance_roster_snapshot_members.legacy_member_directory_id),
        group_id = excluded.group_id,
        role = excluded.role,
        group_name = excluded.group_name,
        source = 'manual_add',
        reason = excluded.reason,
        updated_at = now();

  update public.attendance_roster_snapshots
     set status = 'admin_adjusted',
         source = 'manual',
         updated_at = now(),
         updated_by = auth.uid()
   where id = p_snapshot_id;

  insert into public.attendance_roster_snapshot_events (
    snapshot_id,
    person_id,
    event_type,
    after,
    reason,
    created_by
  )
  values (
    p_snapshot_id,
    p_person_id,
    'member_added',
    jsonb_build_object('group_id', p_group_id, 'group_name', v_group_name),
    p_reason,
    auth.uid()
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.ensure_attendance_roster_snapshot(p_department_id uuid, p_week_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_snapshot_id uuid;
  v_week_date date;
  v_church_id uuid;
  v_season_id uuid;
  v_created boolean := false;
begin
  select w.week_date, d.church_id
    into v_week_date, v_church_id
  from public.weeks w
  join public.departments d
    on d.id = p_department_id
   and d.church_id = w.church_id
  where w.id = p_week_id;

  if v_week_date is null or v_church_id is null then
    raise exception 'week or department not found';
  end if;

  if (
    (session_user in ('postgres', 'service_role')
      and coalesce(current_setting('role', true), 'none') in ('none', 'postgres', 'service_role'))
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(v_church_id, p_department_id)
  ) is not true then
    raise exception using errcode = '42501', message = 'not allowed to read attendance roster snapshot';
  end if;

  select s.id
    into v_season_id
  from public.regrouping_seasons s
  where s.church_id = v_church_id
    and s.department_id = p_department_id
    and s.status in ('applied', 'archived')
    and s.effective_week_date <= v_week_date
    and (s.end_week_date is null or s.end_week_date >= v_week_date)
  order by s.effective_week_date desc, s.updated_at desc, s.created_at desc
  limit 1;

  insert into public.attendance_roster_snapshots (
    church_id,
    department_id,
    week_id,
    status,
    source,
    generated_by,
    updated_by
  )
  values (
    v_church_id,
    p_department_id,
    p_week_id,
    'system_generated',
    'auto',
    auth.uid(),
    auth.uid()
  )
  on conflict (department_id, week_id) do update
    set updated_at = public.attendance_roster_snapshots.updated_at
  returning id, (xmax = 0) into v_snapshot_id, v_created;

  if v_created then
    insert into public.attendance_roster_snapshot_events (
      snapshot_id,
      event_type,
      after,
      created_by
    )
    values (
      v_snapshot_id,
      'snapshot_created',
      jsonb_build_object(
        'department_id', p_department_id,
        'week_id', p_week_id,
        'week_date', v_week_date,
        'season_id', v_season_id
      ),
      auth.uid()
    );
  end if;

  if v_season_id is not null then
    with plan_roster as (
      select distinct on (rpa.person_id)
        rpa.person_id,
        rpa.source_membership_id as membership_id,
        rpa.source_member_directory_id as legacy_member_directory_id,
        rpg.source_group_id as group_id,
        rpa.role_in_group as role,
        coalesce(
          nullif(md.full_name, ''),
          nullif(p.display_name, ''),
          nullif(p.display_name, ''),
          '이름 없음'
        ) as display_name,
        rpg.name as group_name
      from public.regrouping_plan_assignments rpa
      join public.regrouping_plan_groups rpg
        on rpg.id = rpa.plan_group_id
       and rpg.season_id = rpa.season_id
      join public.regrouping_seasons s
        on s.id = rpa.season_id
      join public.people p
        on p.id = rpa.person_id
      left join public.member_directory md
        on md.id = rpa.source_member_directory_id
      where rpa.season_id = v_season_id
        and rpa.plan_group_id is not null
        and coalesce(rpg.starts_week_date, s.effective_week_date) <= v_week_date
        and (
          coalesce(rpg.ends_week_date, s.end_week_date) is null
          or coalesce(rpg.ends_week_date, s.end_week_date) >= v_week_date
        )
        and coalesce(rpa.starts_week_date, rpg.starts_week_date, s.effective_week_date) <= v_week_date
        and (
          coalesce(rpa.ends_week_date, rpg.ends_week_date, s.end_week_date) is null
          or coalesce(rpa.ends_week_date, rpg.ends_week_date, s.end_week_date) >= v_week_date
        )
      order by
        rpa.person_id,
        case when rpa.role_in_group = 'leader' then 0 else 1 end,
        rpg.sort_order nulls last,
        rpa.sort_order nulls last,
        rpa.updated_at desc
    )
    delete from public.attendance_roster_snapshot_members sm
    where sm.snapshot_id = v_snapshot_id
      and sm.source = 'auto_membership'
      and sm.attendance_status = 'unknown'
      and (sm.reason is null or sm.reason in ('bulk load missing group rosters', 'load group roster'))
      and not exists (
        select 1
        from plan_roster pr
        where pr.person_id = sm.person_id
      );

    insert into public.attendance_roster_snapshot_members (
      snapshot_id,
      person_id,
      membership_id,
      legacy_member_directory_id,
      group_id,
      role,
      display_name,
      group_name,
      attendance_status,
      included,
      source,
      reason
    )
    with plan_roster as (
      select distinct on (rpa.person_id)
        rpa.person_id,
        rpa.source_membership_id as membership_id,
        rpa.source_member_directory_id as legacy_member_directory_id,
        rpg.source_group_id as group_id,
        rpa.role_in_group as role,
        coalesce(
          nullif(md.full_name, ''),
          nullif(p.display_name, ''),
          nullif(p.display_name, ''),
          '이름 없음'
        ) as display_name,
        rpg.name as group_name
      from public.regrouping_plan_assignments rpa
      join public.regrouping_plan_groups rpg
        on rpg.id = rpa.plan_group_id
       and rpg.season_id = rpa.season_id
      join public.regrouping_seasons s
        on s.id = rpa.season_id
      join public.people p
        on p.id = rpa.person_id
      left join public.member_directory md
        on md.id = rpa.source_member_directory_id
      where rpa.season_id = v_season_id
        and rpa.plan_group_id is not null
        and coalesce(rpg.starts_week_date, s.effective_week_date) <= v_week_date
        and (
          coalesce(rpg.ends_week_date, s.end_week_date) is null
          or coalesce(rpg.ends_week_date, s.end_week_date) >= v_week_date
        )
        and coalesce(rpa.starts_week_date, rpg.starts_week_date, s.effective_week_date) <= v_week_date
        and (
          coalesce(rpa.ends_week_date, rpg.ends_week_date, s.end_week_date) is null
          or coalesce(rpa.ends_week_date, rpg.ends_week_date, s.end_week_date) >= v_week_date
        )
      order by
        rpa.person_id,
        case when rpa.role_in_group = 'leader' then 0 else 1 end,
        rpg.sort_order nulls last,
        rpa.sort_order nulls last,
        rpa.updated_at desc
    )
    select
      v_snapshot_id,
      pr.person_id,
      pr.membership_id,
      pr.legacy_member_directory_id,
      pr.group_id,
      pr.role,
      pr.display_name,
      pr.group_name,
      'unknown',
      true,
      'auto_membership',
      null
    from plan_roster pr
    on conflict (snapshot_id, person_id) do update
      set
        membership_id = excluded.membership_id,
        legacy_member_directory_id = coalesce(excluded.legacy_member_directory_id, attendance_roster_snapshot_members.legacy_member_directory_id),
        group_id = excluded.group_id,
        role = excluded.role,
        display_name = coalesce(nullif(excluded.display_name, ''), attendance_roster_snapshot_members.display_name),
        group_name = coalesce(nullif(excluded.group_name, ''), attendance_roster_snapshot_members.group_name),
        included = true,
        source = attendance_roster_snapshot_members.source,
        reason = case
          when attendance_roster_snapshot_members.source = 'auto_membership' then null
          else attendance_roster_snapshot_members.reason
        end,
        updated_at = now()
      where (
        (
          attendance_roster_snapshot_members.source = 'auto_membership'
          and attendance_roster_snapshot_members.attendance_status = 'unknown'
          and (
            attendance_roster_snapshot_members.reason is null
            or attendance_roster_snapshot_members.reason in ('bulk load missing group rosters', 'load group roster')
          )
        )
        or attendance_roster_snapshot_members.source = 'attendance_snapshot'
      );
  else
    insert into public.attendance_roster_snapshot_members (
      snapshot_id,
      person_id,
      membership_id,
      legacy_member_directory_id,
      group_id,
      role,
      display_name,
      group_name,
      attendance_status,
      included,
      source
    )
    select distinct on (m.person_id)
      v_snapshot_id,
      m.person_id,
      m.id,
      m.legacy_member_directory_id,
      m.group_id,
      m.role,
      coalesce(nullif(md.full_name, ''), nullif(p.display_name, ''), '이름 없음') as display_name,
      g.name as group_name,
      'unknown',
      true,
      'auto_membership'
    from public.memberships m
    join public.people p on p.id = m.person_id
    left join public.member_directory md on md.id = m.legacy_member_directory_id
    left join public.groups g on g.id = m.group_id
    where m.department_id = p_department_id
      and m.church_id = v_church_id
      and m.status = 'active'
      and (m.starts_at is null or m.starts_at::date <= v_week_date)
      and (m.ends_at is null or m.ends_at::date >= v_week_date)
      and (
        g.id is null
        or (
          g.department_id = p_department_id
          and (g.active_from is null or g.active_from::date <= v_week_date)
          and (g.ended_at is null or g.ended_at::date >= v_week_date)
        )
      )
    order by
      m.person_id,
      case when m.role = 'leader' then 0 else 1 end,
      case when m.group_id is not null then 0 else 1 end,
      m.starts_at nulls first,
      m.created_at nulls first
    on conflict (snapshot_id, person_id) do nothing;
  end if;

  insert into public.attendance_roster_snapshot_members (
    snapshot_id,
    person_id,
    membership_id,
    legacy_member_directory_id,
    group_id,
    role,
    display_name,
    group_name,
    attendance_status,
    included,
    source
  )
  select distinct on (coalesce(a.person_id, md.person_id))
    v_snapshot_id,
    coalesce(a.person_id, md.person_id) as person_id,
    coalesce(a.membership_id, m.id) as membership_id,
    a.directory_member_id,
    coalesce(a.recorded_group_id, a.group_id, g.id),
    coalesce(m.role, md.role_in_group, 'member') as role,
    coalesce(nullif(md.full_name, ''), nullif(p.display_name, ''), p.display_name, '이름 없음') as display_name,
    coalesce(g.name, md.group_name) as group_name,
    case
      when a.status in ('present', 'late', 'absent') then a.status
      else 'unknown'
    end as attendance_status,
    true,
    'attendance_snapshot'
  from public.attendance a
  join public.groups g on g.id = coalesce(a.recorded_group_id, a.group_id)
  left join public.member_directory md on md.id = a.directory_member_id
  left join public.people p on p.id = coalesce(a.person_id, md.person_id)
  left join public.memberships m
    on m.person_id = coalesce(a.person_id, md.person_id)
   and m.department_id = p_department_id
   and m.church_id = v_church_id
   and (
     m.id = a.membership_id
     or m.legacy_member_directory_id = a.directory_member_id
     or m.group_id = coalesce(a.recorded_group_id, a.group_id, g.id)
   )
  where a.week_id = p_week_id
    and g.department_id = p_department_id
    and coalesce(a.person_id, md.person_id) is not null
  order by
    coalesce(a.person_id, md.person_id),
    case when a.status in ('present', 'late') then 0 else 1 end,
    a.updated_at desc nulls last,
    a.created_at desc nulls last
  on conflict (snapshot_id, person_id) do update
    set
      membership_id = coalesce(excluded.membership_id, attendance_roster_snapshot_members.membership_id),
      legacy_member_directory_id = coalesce(excluded.legacy_member_directory_id, attendance_roster_snapshot_members.legacy_member_directory_id),
      group_id = case
        when v_season_id is not null then attendance_roster_snapshot_members.group_id
        else coalesce(excluded.group_id, attendance_roster_snapshot_members.group_id)
      end,
      role = case
        when v_season_id is not null then coalesce(attendance_roster_snapshot_members.role, excluded.role)
        else coalesce(excluded.role, attendance_roster_snapshot_members.role)
      end,
      display_name = coalesce(nullif(excluded.display_name, ''), attendance_roster_snapshot_members.display_name),
      group_name = case
        when v_season_id is not null then attendance_roster_snapshot_members.group_name
        else coalesce(nullif(excluded.group_name, ''), attendance_roster_snapshot_members.group_name)
      end,
      attendance_status = excluded.attendance_status,
      included = true,
      source = 'attendance_snapshot'
    where attendance_roster_snapshot_members.source = 'auto_membership'
      and attendance_roster_snapshot_members.attendance_status = 'unknown'
      and (
        attendance_roster_snapshot_members.reason is null
        or attendance_roster_snapshot_members.reason in ('bulk load missing group rosters', 'load group roster')
      );

  return v_snapshot_id;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.load_group_roster_into_attendance_snapshot(p_snapshot_id uuid, p_group_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_snapshot public.attendance_roster_snapshots%rowtype;
  v_group public.groups%rowtype;
  v_week_date date;
  v_season_id uuid;
  v_before integer := 0;
  v_after integer := 0;
  v_inserted integer := 0;
begin
  select * into v_snapshot
  from public.attendance_roster_snapshots
  where id = p_snapshot_id;

  if v_snapshot.id is null then
    raise exception 'snapshot not found';
  end if;

  if (
    (session_user in ('postgres', 'service_role')
      and coalesce(current_setting('role', true), 'none') in ('none', 'postgres', 'service_role'))
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(
      v_snapshot.church_id,
      v_snapshot.department_id
    )
  ) is not true then
    raise exception using errcode = '42501', message = 'not allowed to edit attendance roster snapshot';
  end if;

  if v_snapshot.status = 'locked' then
    raise exception 'snapshot is locked';
  end if;

  select * into v_group
  from public.groups
  where id = p_group_id
    and church_id = v_snapshot.church_id
    and department_id = v_snapshot.department_id;

  if v_group.id is null then
    raise exception 'group not found in snapshot department';
  end if;

  select w.week_date
    into v_week_date
  from public.weeks w
  where w.id = v_snapshot.week_id
    and w.church_id = v_snapshot.church_id;

  select s.id
    into v_season_id
  from public.regrouping_seasons s
  where s.church_id = v_snapshot.church_id
    and s.department_id = v_snapshot.department_id
    and s.status in ('applied', 'archived')
    and s.effective_week_date <= v_week_date
    and (s.end_week_date is null or s.end_week_date >= v_week_date)
  order by s.effective_week_date desc, s.updated_at desc, s.created_at desc
  limit 1;

  if v_season_id is not null then
    select count(*)::integer
      into v_before
    from public.attendance_roster_snapshot_members
    where snapshot_id = p_snapshot_id
      and group_id = p_group_id
      and included = true;

    perform public.ensure_attendance_roster_snapshot(
      v_snapshot.department_id,
      v_snapshot.week_id
    );

    select count(*)::integer
      into v_after
    from public.attendance_roster_snapshot_members
    where snapshot_id = p_snapshot_id
      and group_id = p_group_id
      and included = true;

    return greatest(v_after - v_before, 0);
  end if;

  insert into public.attendance_roster_snapshot_members (
    snapshot_id,
    person_id,
    membership_id,
    legacy_member_directory_id,
    group_id,
    role,
    display_name,
    group_name,
    attendance_status,
    included,
    source,
    reason
  )
  select distinct on (m.person_id)
    p_snapshot_id,
    m.person_id,
    m.id,
    m.legacy_member_directory_id,
    p_group_id,
    m.role,
    coalesce(nullif(md.full_name, ''), nullif(p.display_name, ''), '이름 없음'),
    v_group.name,
    'unknown',
    true,
    'auto_membership',
    'load group roster'
  from public.memberships m
  join public.people p on p.id = m.person_id
  left join public.member_directory md on md.id = m.legacy_member_directory_id
  where m.church_id = v_snapshot.church_id
    and m.department_id = v_snapshot.department_id
    and m.group_id = p_group_id
    and m.status = 'active'
    and (m.starts_at is null or m.starts_at::date <= v_week_date)
    and (m.ends_at is null or m.ends_at::date >= v_week_date)
    and (v_group.active_from is null or v_group.active_from::date <= v_week_date)
    and (v_group.ended_at is null or v_group.ended_at::date >= v_week_date)
  order by
    m.person_id,
    case when m.role = 'leader' then 0 else 1 end,
    m.updated_at desc nulls last
  on conflict (snapshot_id, person_id) do update
    set included = true,
        membership_id = excluded.membership_id,
        legacy_member_directory_id = coalesce(excluded.legacy_member_directory_id, attendance_roster_snapshot_members.legacy_member_directory_id),
        group_id = excluded.group_id,
        role = excluded.role,
        group_name = excluded.group_name,
        source = excluded.source,
        reason = excluded.reason,
        updated_at = now();

  get diagnostics v_inserted = row_count;

  update public.attendance_roster_snapshots
     set status = 'admin_adjusted',
         source = 'manual',
         updated_at = now(),
         updated_by = auth.uid()
   where id = p_snapshot_id;

  return v_inserted;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.load_missing_group_rosters_into_attendance_snapshot(p_snapshot_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_snapshot public.attendance_roster_snapshots%rowtype;
  v_before integer := 0;
  v_after integer := 0;
begin
  select * into v_snapshot
  from public.attendance_roster_snapshots
  where id = p_snapshot_id;

  if v_snapshot.id is null then
    raise exception 'snapshot not found';
  end if;

  if (
    (session_user in ('postgres', 'service_role')
      and coalesce(current_setting('role', true), 'none') in ('none', 'postgres', 'service_role'))
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(
      v_snapshot.church_id,
      v_snapshot.department_id
    )
  ) is not true then
    raise exception using errcode = '42501', message = 'not allowed to edit attendance roster snapshot';
  end if;

  if v_snapshot.status = 'locked' then
    raise exception 'snapshot is locked';
  end if;

  select count(*)::integer
    into v_before
  from public.attendance_roster_snapshot_members
  where snapshot_id = p_snapshot_id
    and included = true;

  perform public.ensure_attendance_roster_snapshot(
    v_snapshot.department_id,
    v_snapshot.week_id
  );

  select count(*)::integer
    into v_after
  from public.attendance_roster_snapshot_members
  where snapshot_id = p_snapshot_id
    and included = true;

  if v_after > v_before then
    update public.attendance_roster_snapshots
       set status = 'admin_adjusted',
           source = 'manual',
           updated_at = now(),
           updated_by = auth.uid()
     where id = p_snapshot_id;

    insert into public.attendance_roster_snapshot_events (
      snapshot_id,
      event_type,
      after,
      reason,
      created_by
    )
    values (
      p_snapshot_id,
      'member_added',
      jsonb_build_object('count', v_after - v_before, 'mode', 'season_plan_missing_rosters'),
      'season plan missing roster sync',
      auth.uid()
    );
  end if;

  return greatest(v_after - v_before, 0);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.set_attendance_roster_snapshot_member_included(p_snapshot_member_id uuid, p_included boolean, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_snapshot_id uuid;
  v_church_id uuid;
  v_department_id uuid;
  v_person_id uuid;
  v_before jsonb;
begin
  select sm.snapshot_id, s.church_id, s.department_id, sm.person_id, to_jsonb(sm)
    into v_snapshot_id, v_church_id, v_department_id, v_person_id, v_before
  from public.attendance_roster_snapshot_members sm
  join public.attendance_roster_snapshots s on s.id = sm.snapshot_id
  where sm.id = p_snapshot_member_id;

  if v_snapshot_id is null then
    raise exception 'snapshot member not found';
  end if;

  if (
    (session_user in ('postgres', 'service_role')
      and coalesce(current_setting('role', true), 'none') in ('none', 'postgres', 'service_role'))
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(v_church_id, v_department_id)
  ) is not true then
    raise exception using errcode = '42501', message = 'not allowed to edit attendance roster snapshot';
  end if;

  update public.attendance_roster_snapshot_members
     set included = p_included,
         source = case when p_included then 'manual_add' else 'manual_exclude' end,
         reason = p_reason,
         updated_at = now()
   where id = p_snapshot_member_id;

  update public.attendance_roster_snapshots
     set status = 'admin_adjusted',
         source = 'manual',
         updated_at = now(),
         updated_by = auth.uid()
   where id = v_snapshot_id
     and status <> 'locked';

  insert into public.attendance_roster_snapshot_events (
    snapshot_id,
    person_id,
    event_type,
    before,
    after,
    reason,
    created_by
  )
  values (
    v_snapshot_id,
    v_person_id,
    case when p_included then 'member_restored' else 'member_excluded' end,
    v_before,
    jsonb_build_object('included', p_included),
    p_reason,
    auth.uid()
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.set_attendance_roster_snapshot_member_status(p_snapshot_member_id uuid, p_attendance_status text, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_snapshot_id uuid;
  v_church_id uuid;
  v_department_id uuid;
  v_person_id uuid;
  v_before jsonb;
begin
  if p_attendance_status not in ('present', 'late', 'absent', 'unknown') then
    raise exception 'invalid attendance status';
  end if;

  select sm.snapshot_id, s.church_id, s.department_id, sm.person_id, to_jsonb(sm)
    into v_snapshot_id, v_church_id, v_department_id, v_person_id, v_before
  from public.attendance_roster_snapshot_members sm
  join public.attendance_roster_snapshots s on s.id = sm.snapshot_id
  where sm.id = p_snapshot_member_id;

  if v_snapshot_id is null then
    raise exception 'snapshot member not found';
  end if;

  if (
    (session_user in ('postgres', 'service_role')
      and coalesce(current_setting('role', true), 'none') in ('none', 'postgres', 'service_role'))
    or coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(v_church_id, v_department_id)
  ) is not true then
    raise exception using errcode = '42501', message = 'not allowed to edit attendance roster snapshot';
  end if;

  update public.attendance_roster_snapshot_members
     set attendance_status = p_attendance_status,
         reason = p_reason,
         updated_at = now()
   where id = p_snapshot_member_id;

  update public.attendance_roster_snapshots
     set status = 'admin_adjusted',
         source = 'manual',
         updated_at = now(),
         updated_by = auth.uid()
   where id = v_snapshot_id
     and status <> 'locked';

  insert into public.attendance_roster_snapshot_events (
    snapshot_id,
    person_id,
    event_type,
    before,
    after,
    reason,
    created_by
  )
  values (
    v_snapshot_id,
    v_person_id,
    'attendance_status_changed',
    v_before,
    jsonb_build_object('attendance_status', p_attendance_status),
    p_reason,
    auth.uid()
  );
end;
$function$
;
REVOKE ALL ON FUNCTION public.ensure_attendance_roster_snapshot(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ensure_attendance_roster_snapshot(uuid, uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.load_missing_group_rosters_into_attendance_snapshot(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.load_missing_group_rosters_into_attendance_snapshot(uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.add_attendance_roster_snapshot_member(uuid, uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_attendance_roster_snapshot_member(uuid, uuid, uuid, text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.load_group_roster_into_attendance_snapshot(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.load_group_roster_into_attendance_snapshot(uuid, uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_attendance_roster_snapshot_member_included(uuid, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_attendance_roster_snapshot_member_included(uuid, boolean, text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_attendance_roster_snapshot_member_status(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_attendance_roster_snapshot_member_status(uuid, text, text) TO authenticated, service_role;

DO $verify$
BEGIN
  RAISE NOTICE 'PASS: attendance snapshot functions now use snapshot department scope.';
END
$verify$;


-- Component: canonical_last_department_scope
-- Department-aware authority cutover for the three final member-directory RPCs.
-- Caller/account-person proof and the existing group-leader fallback remain
-- unchanged.  This candidate does not edit any unchecked writer or helper.

DO $guard$
BEGIN
  IF to_regprocedure('public.can_manage_department(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'can_manage_department(uuid, uuid) must be installed first.';
  END IF;

  IF to_regprocedure('public.move_member_directory_to_group(uuid,uuid,uuid,date)') IS NULL
     OR to_regprocedure('public.set_member_directory_active_status(uuid,boolean)') IS NULL
     OR to_regprocedure('public.link_member_account(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'One or more targeted member-directory RPCs are missing.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.link_member_account(p_member_directory_id uuid, p_profile_id uuid)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE directory public.member_directory; account public.profiles; old_person uuid; target public.people;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 SELECT * INTO account FROM public.profiles WHERE id=p_profile_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account not found.'; END IF;
 SELECT * INTO directory FROM public.member_directory WHERE id=p_member_directory_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Directory not found.'; END IF;
 IF NOT coalesce(public.can_manage_department(directory.church_id,NULL),false) AND NOT coalesce(public.check_is_master(),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Approved church administrator required.';
 END IF;
 IF account.church_id IS DISTINCT FROM directory.church_id OR directory.person_id IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account and directory church must match.';
 END IF;
 IF directory.profile_id IS NOT NULL AND directory.profile_id<>account.id THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Directory already belongs to another account.';
 END IF;
 SELECT * INTO target FROM public.people WHERE id=directory.person_id FOR UPDATE;
 IF NOT FOUND OR (target.primary_profile_id IS NOT NULL AND target.primary_profile_id<>account.id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Person already belongs to another account or is missing.';
 END IF;
 IF account.person_id IS DISTINCT FROM directory.person_id THEN
  IF public.phase2_normalize_phone(account.phone) IS NULL
    OR public.phase2_normalize_phone(account.phone) IS DISTINCT FROM public.phase2_normalize_phone(directory.phone)
    OR btrim(account.full_name) IS DISTINCT FROM btrim(directory.full_name) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Confirm the same name and verified account phone before linking.';
  END IF;
  IF EXISTS(SELECT 1 FROM public.memberships WHERE person_id=directory.person_id AND church_id<>directory.church_id)
    AND NOT coalesce(private.can_claim_verified_person(directory.person_id,account.id,account.full_name,account.phone),false) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Verified ownership required for cross-church history.';
  END IF;
  old_person:=account.person_id;
  PERFORM 1 FROM public.people WHERE id=old_person FOR UPDATE;
  IF private.profile_person_has_history(old_person,account.id,account.church_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Account already has person history; an explicit reviewed merge is required.';
  END IF;
  -- Release only the verified empty placeholder before assigning the same account.
  -- The transaction restores this link if any subsequent write fails.
  UPDATE public.people SET primary_profile_id=NULL
  WHERE id=old_person AND primary_profile_id=account.id;
  UPDATE public.profiles SET person_id=directory.person_id WHERE id=account.id;
  -- Profile sync moves its own detail and identifiers, then links this person's directory rows.
  IF old_person IS NOT NULL THEN DELETE FROM public.people WHERE id=old_person; END IF;
 END IF;
 UPDATE public.member_directory SET profile_id=account.id,is_linked=true WHERE id=directory.id;
 SELECT * INTO directory FROM public.member_directory WHERE id=directory.id;
 RETURN directory;
END;
$function$;

CREATE OR REPLACE FUNCTION public.move_member_directory_to_group(p_member_directory_id uuid, p_source_group_id uuid, p_target_group_id uuid, p_effective_week_date date)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_member public.member_directory%rowtype;
  v_target_group public.groups%rowtype;
begin
  if p_member_directory_id is null then
    raise exception 'member_directory_id is required.';
  end if;

  if p_target_group_id is null then
    raise exception 'target_group_id is required.';
  end if;

  select *
  into v_member
  from public.member_directory
  where id = p_member_directory_id;

  if not found then
    raise exception 'Member directory row % does not exist.', p_member_directory_id;
  end if;

  select *
  into v_target_group
  from public.groups
  where id = p_target_group_id;

  if not found then
    raise exception 'Target group % does not exist.', p_target_group_id;
  end if;

  if v_target_group.church_id <> v_member.church_id
     or v_target_group.department_id <> v_member.department_id then
    raise exception 'Target group belongs to another church or department.';
  end if;

  if not (
    coalesce(auth.role(), '') = 'service_role'
    or public.check_is_master()
    or public.can_manage_department(v_member.church_id, v_member.department_id)
  ) then
    raise exception 'not allowed to move member directory group.';
  end if;

  return public.move_member_directory_to_group_unchecked(
    p_member_directory_id,
    p_source_group_id,
    p_target_group_id,
    p_effective_week_date
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.set_member_directory_active_status(p_member_directory_id uuid, p_is_active boolean)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_existing public.member_directory%rowtype;
  v_saved public.member_directory%rowtype;
begin
  if p_member_directory_id is null then
    raise exception 'member_directory_id is required.';
  end if;

  select *
  into v_existing
  from public.member_directory
  where id = p_member_directory_id
  for update;

  if not found then
    raise exception 'Member directory row % does not exist.', p_member_directory_id;
  end if;

  if coalesce(auth.role(), '') <> 'service_role' and not (
    auth.uid() is not null and (
      coalesce(public.check_is_master(), false)
      or coalesce(public.can_manage_department(v_existing.church_id,v_existing.department_id), false)
      or coalesce(public.check_group_leader_permission(v_existing.church_id,v_existing.department_id,v_existing.group_name), false)
    )
  ) then raise exception using errcode='42501',message='Member management permission required.'; end if;

  update public.member_directory
  set
    is_active = coalesce(p_is_active, true),
    left_at = case
      when coalesce(p_is_active, true) then null
      else coalesce(left_at, now())
    end
  where id = p_member_directory_id
  returning * into v_saved;

  return v_saved;
end;
$function$;

NOTIFY pgrst, 'reload schema';
COMMIT;
