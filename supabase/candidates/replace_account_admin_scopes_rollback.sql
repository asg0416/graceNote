-- Guarded rollback for replace_account_admin_scopes.sql.
-- The additive RPC has no table or row side effects of its own; removing it
-- leaves account_admin_scopes and the original grant/revoke contracts intact.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF to_regprocedure('public.replace_account_admin_scopes(uuid,uuid,jsonb)') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42883',
      MESSAGE = 'replace_account_admin_scopes is not installed; rollback cannot proceed.';
  END IF;
END
$guard$;

REVOKE ALL ON FUNCTION public.replace_account_admin_scopes(uuid, uuid, jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
DROP FUNCTION public.replace_account_admin_scopes(uuid, uuid, jsonb);

COMMIT;
