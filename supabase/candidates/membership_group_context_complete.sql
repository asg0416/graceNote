-- Close the MATCH SIMPLE hole in the composite memberships -> groups FK.
--
-- The existing FK deliberately keeps group_id nullable for history.  Its
-- default MATCH SIMPLE semantics skip the reference check when
-- department_id is NULL, so a row can otherwise retain a group without its
-- department context.  A deferred constraint trigger adds only the missing
-- implication while leaving the existing ON DELETE SET NULL behaviour intact.
BEGIN;

SET LOCAL lock_timeout = '5s';

-- Close the write window between the existing-row audit and trigger install.
-- Reads remain available while INSERT/UPDATE/DELETE waits for this lock.
LOCK TABLE public.memberships IN SHARE ROW EXCLUSIVE MODE;

-- Do not repair existing data implicitly.  The caller must resolve any
-- violation and rerun this candidate so the new guard starts cleanly.
DO $preflight$
DECLARE
  v_invalid_count bigint;
BEGIN
  SELECT count(*)
    INTO v_invalid_count
  FROM public.memberships
  WHERE group_id IS NOT NULL
    AND department_id IS NULL;

  IF v_invalid_count > 0 THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = format(
        'Cannot install membership group/department guard: %s existing row(s) have group_id without department_id.',
        v_invalid_count
      ),
      DETAIL = 'Repair the listed memberships explicitly, then rerun this candidate.';
  END IF;
END
$preflight$;

CREATE SCHEMA IF NOT EXISTS private;

CREATE OR REPLACE FUNCTION private.enforce_membership_group_department_context()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_group_id uuid;
  v_department_id uuid;
BEGIN
  -- Check the final stored row, not an intermediate event's NEW values.
  SELECT group_id, department_id INTO v_group_id, v_department_id
  FROM public.memberships
  WHERE id = CASE WHEN TG_OP = 'DELETE' THEN OLD.id ELSE NEW.id END;
  IF FOUND AND v_group_id IS NOT NULL AND v_department_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514',
      MESSAGE = 'A membership with a group must include a department.';
  END IF;
  RETURN NULL;
END;
$function$;

-- Clear the group pointer before the existing department-delete trigger
-- nulls department_id: otherwise MATCH SIMPLE loses the composite reference
-- before ON DELETE SET NULL can find it. Keep the history row and person.
CREATE OR REPLACE FUNCTION public.phase2_sync_department_delete()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  UPDATE public.memberships SET group_id = NULL
  WHERE department_id = OLD.id AND group_id IS NOT NULL;

  UPDATE public.memberships
  SET status = 'ended', ends_at = COALESCE(ends_at, now()),
      department_id = NULL, updated_at = now()
  WHERE department_id = OLD.id AND status = 'active';

  UPDATE public.profiles SET department_id = NULL
  WHERE department_id = OLD.id;
  RETURN OLD;
END;
$function$;
REVOKE ALL ON FUNCTION public.phase2_sync_department_delete()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.phase2_sync_department_delete() TO service_role;

REVOKE ALL ON FUNCTION private.enforce_membership_group_department_context()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS memberships_group_department_context
  ON public.memberships;

CREATE CONSTRAINT TRIGGER memberships_group_department_context
  AFTER INSERT OR UPDATE OR DELETE ON public.memberships
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_membership_group_department_context();

COMMIT;
