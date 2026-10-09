-- Supabase default function grants can include anon/authenticated explicitly.
-- Revoking PUBLIC alone does not remove those grants from a replacement RPC.
REVOKE ALL ON FUNCTION public.verify_notification_webhook_secret(text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_notification_webhook_secret(text)
  TO service_role;
