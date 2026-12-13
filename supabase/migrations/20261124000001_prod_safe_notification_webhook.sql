-- Production-safe notification webhook secret verifier.
--
-- Previously, verify_notification_webhook_secret(text) and Vault secret
-- `notification_webhook_token` were only created inside the DEV-only guard in
-- 20260925145438_dev_notification_scheduler.sql. This migration ensures both
-- DEV and PROD databases have the verifier RPC and Vault token provisioned
-- with least-privilege grants (service_role only), without scheduling any
-- DEV dry-run cron job on production.

DO $migration$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_extension WHERE extname = 'supabase_vault'
  ) AND EXISTS (
    SELECT 1 FROM pg_available_extensions WHERE name = 'supabase_vault'
  ) THEN
    EXECUTE 'CREATE EXTENSION IF NOT EXISTS supabase_vault WITH SCHEMA vault';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_extension WHERE extname = 'supabase_vault'
  ) THEN
    RAISE NOTICE 'notification webhook verifier skipped: supabase_vault is unavailable';
    RETURN;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM vault.secrets WHERE name = 'notification_webhook_token'
  ) THEN
    PERFORM vault.create_secret(
      encode(extensions.gen_random_bytes(32), 'hex'),
      'notification_webhook_token'
    );
  END IF;

  EXECUTE $verify_function$
    CREATE OR REPLACE FUNCTION public.verify_notification_webhook_secret(
      p_token text
    )
    RETURNS boolean
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public, extensions, vault, pg_temp
    AS $verify_body$
    DECLARE
      _expected text;
    BEGIN
      IF p_token IS NULL OR length(p_token) = 0 THEN
        RETURN false;
      END IF;
      SELECT decrypted_secret INTO _expected
      FROM vault.decrypted_secrets
      WHERE name = 'notification_webhook_token';
      IF _expected IS NULL THEN
        RETURN false;
      END IF;
      RETURN digest(p_token, 'sha256') = digest(_expected, 'sha256');
    END;
    $verify_body$;
  $verify_function$;

  EXECUTE 'REVOKE ALL ON FUNCTION public.verify_notification_webhook_secret(text) FROM PUBLIC, anon, authenticated';
  EXECUTE 'GRANT EXECUTE ON FUNCTION public.verify_notification_webhook_secret(text) TO service_role';
END;
$migration$;
