-- Guarded rollback for account_admin_scopes.sql.
--
-- This rollback removes only an untouched installation whose rows are the
-- one-time legacy_admin_backfill records. Any manual grant, revocation, or
-- dependency from a migrated runtime path aborts the transaction instead of
-- silently deleting administrator history or another object's authority.

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.account_admin_scopes') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42P01',
      MESSAGE = 'account_admin_scopes is not installed; rollback cannot proceed.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.account_admin_scopes
    WHERE grant_source <> 'legacy_admin_backfill'
       OR status <> 'active'
       OR revoked_at IS NOT NULL
       OR revoked_by IS NOT NULL
       OR ends_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Administrator scope history contains manual or changed rows; rollback is intentionally fail-closed.';
  END IF;
END
$guard$;

DROP POLICY IF EXISTS account_admin_scopes_erasure_access
  ON public.account_admin_scopes;
DROP POLICY IF EXISTS account_admin_scopes_select
  ON public.account_admin_scopes;

DROP FUNCTION public.revoke_account_admin_scope(uuid);
DROP FUNCTION public.grant_account_admin_scope(uuid, uuid, text, uuid);
DROP FUNCTION public.can_manage_department(uuid, uuid);

DROP TRIGGER IF EXISTS account_admin_scopes_erasure_guard
  ON public.account_admin_scopes;
DROP FUNCTION private.guard_account_admin_scope_erasure();

DROP TABLE public.account_admin_scopes;

DO $verify$
BEGIN
  IF to_regclass('public.account_admin_scopes') IS NOT NULL
     OR to_regprocedure('public.can_manage_department(uuid,uuid)') IS NOT NULL
     OR to_regprocedure('public.grant_account_admin_scope(uuid,uuid,text,uuid)') IS NOT NULL
     OR to_regprocedure('public.revoke_account_admin_scope(uuid)') IS NOT NULL
     OR to_regprocedure('private.guard_account_admin_scope_erasure()') IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'Administrator scope rollback left an object behind.';
  END IF;
  RAISE NOTICE 'PASS: untouched account administrator scope candidate was rolled back.';
END
$verify$;

COMMIT;
