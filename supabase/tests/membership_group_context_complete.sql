-- Run against an isolated local clone after applying
-- supabase/candidates/membership_group_context_complete.sql.
-- Every fixture is synthetic and the outer transaction is rolled back.
\set ON_ERROR_STOP on

BEGIN;

-- Verify that the guard is private, deferred, and cannot be called as an API.
DO $function$
DECLARE
  v_prosecdef boolean;
  v_proconfig text[];
  v_deferrable boolean;
  v_deferred boolean;
BEGIN
  SELECT p.prosecdef, p.proconfig
    INTO v_prosecdef, v_proconfig
  FROM pg_proc AS p
  JOIN pg_namespace AS n ON n.oid = p.pronamespace
  WHERE n.nspname = 'private'
    AND p.proname = 'enforce_membership_group_department_context'
    AND p.pronargs = 0;

  IF NOT FOUND OR NOT v_prosecdef OR NOT ('search_path=""' = ANY(v_proconfig)) THEN
    RAISE EXCEPTION 'FAIL: private membership guard is not SECURITY DEFINER with empty search_path';
  END IF;

  SELECT t.tgdeferrable, t.tginitdeferred
    INTO v_deferrable, v_deferred
  FROM pg_trigger AS t
  WHERE t.tgrelid = 'public.memberships'::regclass
    AND t.tgname = 'memberships_group_department_context'
    AND NOT t.tgisinternal;

  IF NOT FOUND OR NOT v_deferrable OR NOT v_deferred THEN
    RAISE EXCEPTION 'FAIL: membership group/department guard is not initially deferred';
  END IF;

  IF has_function_privilege('anon', 'private.enforce_membership_group_department_context()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'private.enforce_membership_group_department_context()', 'EXECUTE')
     OR has_function_privilege('service_role', 'private.enforce_membership_group_department_context()', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: private membership guard is executable by an API role';
  END IF;

  RAISE NOTICE 'PASS: private SECURITY DEFINER guard is initially deferred and API-inaccessible';
END
$function$;

DO $function$
DECLARE
  v_church_id uuid := gen_random_uuid();
  v_department_id uuid := gen_random_uuid();
  v_group_id uuid := gen_random_uuid();
  v_person_id uuid := gen_random_uuid();
  v_membership_id uuid := gen_random_uuid();
  v_rejected boolean;
  v_started_at timestamptz := now() - interval '14 days';
BEGIN
  INSERT INTO public.churches(id, name)
  VALUES (v_church_id, 'Synthetic membership context church');
  INSERT INTO public.departments(id, church_id, name)
  VALUES (v_department_id, v_church_id, 'Synthetic membership context department');
  INSERT INTO public.groups(id, church_id, department_id, name)
  VALUES (v_group_id, v_church_id, v_department_id, 'Synthetic membership context group');
  INSERT INTO public.people(id, church_id, display_name)
  VALUES (v_person_id, v_church_id, 'Synthetic membership context person');

  -- Cause reproduction: the composite FK alone accepts a group with a NULL
  -- department because MATCH SIMPLE skips rows containing a NULL FK column.
  v_membership_id := gen_random_uuid();
  v_rejected := false;
  BEGIN
    INSERT INTO public.memberships(
      id, person_id, church_id, department_id, group_id, role, status, starts_at
    ) VALUES (
      v_membership_id, v_person_id, v_church_id, NULL, v_group_id,
      'member', 'active', v_started_at
    );
    SET CONSTRAINTS memberships_group_department_context IMMEDIATE;
    RAISE EXCEPTION 'FAIL: invalid INSERT with group and NULL department committed';
  EXCEPTION WHEN check_violation THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'FAIL: invalid INSERT with group and NULL department was accepted';
  END IF;
  RAISE NOTICE 'PASS: invalid INSERT is rejected at the deferred boundary';

  -- The exception block rolled back the invalid INSERT and restored the
  -- initially-deferred mode for the surrounding transaction.
  INSERT INTO public.memberships(
    id, person_id, church_id, department_id, group_id, role, status, starts_at
  ) VALUES (
    v_membership_id, v_person_id, v_church_id, v_department_id, v_group_id,
    'member', 'active', v_started_at
  );
  -- Capture the stored value in case another local guard clamps the period.
  SELECT starts_at INTO v_started_at
  FROM public.memberships
  WHERE id = v_membership_id;

  -- Cause reproduction for UPDATE: a valid row cannot be changed to a
  -- group-linked NULL-department state that survives the transaction.
  v_rejected := false;
  BEGIN
    UPDATE public.memberships
    SET department_id = NULL
    WHERE id = v_membership_id;
    SET CONSTRAINTS memberships_group_department_context IMMEDIATE;
    RAISE EXCEPTION 'FAIL: invalid UPDATE with group and NULL department committed';
  EXCEPTION WHEN check_violation THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'FAIL: invalid UPDATE with group and NULL department was accepted';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_membership_id
      AND group_id = v_group_id
      AND department_id = v_department_id
  ) THEN
    RAISE EXCEPTION 'FAIL: rejected UPDATE damaged the valid membership';
  END IF;
  RAISE NOTICE 'PASS: invalid UPDATE is rejected and the valid row is preserved';

  -- A temporary NULL is allowed if the same transaction restores the context
  -- before the deferred trigger fires.
  UPDATE public.memberships SET department_id = NULL WHERE id = v_membership_id;
  UPDATE public.memberships
  SET department_id = v_department_id
  WHERE id = v_membership_id;
  SET CONSTRAINTS memberships_group_department_context IMMEDIATE;
  SET CONSTRAINTS memberships_group_department_context DEFERRED;
  RAISE NOTICE 'PASS: temporary NULL department can be restored in one transaction';

  -- Deleting a group keeps the membership/history row and clears only the
  -- group pointer through the existing ON DELETE SET NULL action.
  DELETE FROM public.groups WHERE id = v_group_id;
  SET CONSTRAINTS ALL IMMEDIATE;
  IF NOT EXISTS (SELECT 1 FROM public.memberships WHERE id = v_membership_id) THEN
    RAISE EXCEPTION 'FAIL: deleting a group removed membership history';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_membership_id
      AND (person_id IS DISTINCT FROM v_person_id
           OR church_id IS DISTINCT FROM v_church_id
           OR department_id IS DISTINCT FROM v_department_id
           OR group_id IS NOT NULL
           OR starts_at IS DISTINCT FROM v_started_at)
  ) THEN
    RAISE EXCEPTION 'FAIL: deleting a group changed membership history unexpectedly';
  END IF;
  RAISE NOTICE 'PASS: group deletion keeps membership history and clears only group_id';

  -- A direct membership DELETE must not fail when the deferred trigger later
  -- looks up the now-missing current row.
  SET CONSTRAINTS ALL DEFERRED;
  DELETE FROM public.memberships WHERE id = v_membership_id;
  SET CONSTRAINTS ALL IMMEDIATE;
  IF EXISTS (SELECT 1 FROM public.memberships WHERE id = v_membership_id) THEN
    RAISE EXCEPTION 'FAIL: deleted membership row still exists';
  END IF;
  RAISE NOTICE 'PASS: deleting a membership row produces no deferred-trigger error';
END
$function$;

DO $function$
DECLARE
  v_church_id uuid := gen_random_uuid();
  v_department_id uuid := gen_random_uuid();
  v_group_id uuid := gen_random_uuid();
  v_person_id uuid := gen_random_uuid();
  v_membership_id uuid := gen_random_uuid();
  v_started_at timestamptz := now() - interval '21 days';
BEGIN
  SET CONSTRAINTS ALL DEFERRED;
  INSERT INTO public.churches(id, name)
  VALUES (v_church_id, 'Synthetic department delete church');
  INSERT INTO public.departments(id, church_id, name)
  VALUES (v_department_id, v_church_id, 'Synthetic department delete department');
  INSERT INTO public.groups(id, church_id, department_id, name)
  VALUES (v_group_id, v_church_id, v_department_id, 'Synthetic department delete group');
  INSERT INTO public.people(id, church_id, display_name)
  VALUES (v_person_id, v_church_id, 'Synthetic department delete person');
  INSERT INTO public.memberships(
    id, person_id, church_id, department_id, group_id, role, status, starts_at
  ) VALUES (
    v_membership_id, v_person_id, v_church_id, v_department_id, v_group_id,
    'member', 'active', v_started_at
  );
  -- Capture the stored value in case another local guard clamps the period.
  SELECT starts_at INTO v_started_at
  FROM public.memberships
  WHERE id = v_membership_id;

  -- groups.department_id cascades with the department.  The membership's
  -- two nullable context columns are cleared by their existing FKs, while
  -- the membership/person/history row itself remains.
  DELETE FROM public.departments WHERE id = v_department_id;
  SET CONSTRAINTS ALL IMMEDIATE;
  IF NOT EXISTS (
    SELECT 1 FROM public.memberships
    WHERE id = v_membership_id
      AND person_id = v_person_id
      AND church_id = v_church_id
      AND group_id IS NULL
      AND department_id IS NULL
      AND starts_at IS NOT DISTINCT FROM v_started_at
  ) THEN
    RAISE EXCEPTION 'FAIL: deleting a department did not preserve membership history';
  END IF;
  RAISE NOTICE 'PASS: department deletion preserves membership/person history with NULL context';
END
$function$;

ROLLBACK;
