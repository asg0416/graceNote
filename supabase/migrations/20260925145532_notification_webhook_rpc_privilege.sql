-- Supabase default function grants can include anon/authenticated explicitly.
-- Revoking PUBLIC alone does not remove those grants from a replacement RPC.
-- Guarded so non-DEV environments that skipped 20260925145438 do not fail before
-- 20261124000001_prod_safe_notification_webhook.sql provisions the RPC.
DO $$
BEGIN
  IF to_regprocedure('public.verify_notification_webhook_secret(text)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.verify_notification_webhook_secret(text)
      FROM PUBLIC, anon, authenticated;
    GRANT EXECUTE ON FUNCTION public.verify_notification_webhook_secret(text)
      TO service_role;
  END IF;
END;
$$;
