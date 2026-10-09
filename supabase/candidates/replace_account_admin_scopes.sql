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

\set ON_ERROR_STOP on
BEGIN;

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

COMMIT;
