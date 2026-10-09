-- DEV-only scheduler wiring for notify-scheduler.
--
-- This migration is deliberately inert outside the cloned DEV project. It
-- only installs the cron job when app_config.edge_function_base_url points at
-- the known DEV Supabase project. The service-role key is never stored in the
-- repository: provision Vault secret `edge_function_service_role_key`
-- separately in DEV before applying this migration.

DO $migration$
DECLARE
  _edge_url text;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_available_extensions
    WHERE name = 'pg_cron'
  ) THEN
    RAISE NOTICE 'DEV scheduler skipped: pg_cron is unavailable';
    RETURN;
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_available_extensions
    WHERE name = 'pg_net'
  ) THEN
    RAISE NOTICE 'DEV scheduler skipped: pg_net is unavailable';
    RETURN;
  END IF;

  SELECT value INTO _edge_url
  FROM public.app_config
  WHERE key = 'edge_function_base_url';

  IF rtrim(lower(coalesce(_edge_url, '')), '/') <>
    'https://eftdfxmdiefdduksdpwg.supabase.co/functions/v1' THEN
    RAISE NOTICE 'DEV scheduler skipped: edge function URL is not the cloned DEV project';
    RETURN;
  END IF;

  EXECUTE 'CREATE EXTENSION IF NOT EXISTS pg_cron';
  EXECUTE 'CREATE EXTENSION IF NOT EXISTS pg_net';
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
    RAISE NOTICE 'DEV scheduler skipped: supabase_vault is unavailable';
    RETURN;
  END IF;

  -- Generate the DEV callback token inside Vault without ever returning or
  -- logging its plaintext. The Edge function verifies it through the service
  -- role RPC below.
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

  EXECUTE 'REVOKE ALL ON FUNCTION public.verify_notification_webhook_secret(text) FROM PUBLIC';
  EXECUTE 'GRANT EXECUTE ON FUNCTION public.verify_notification_webhook_secret(text) TO service_role';

  EXECUTE $function$
    CREATE OR REPLACE FUNCTION public.run_dev_notification_scheduler()
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public, extensions, vault, net, pg_temp
    AS $body$
    DECLARE
      _url text;
      _service_role_key text;
      _webhook_secret text;
    BEGIN
      SELECT value INTO _url
      FROM public.app_config
      WHERE key = 'edge_function_base_url';

      -- Keep the runtime check in addition to the migration-time check so an
      -- app_config edit cannot turn this DEV job into an arbitrary dispatcher.
      IF rtrim(lower(coalesce(_url, '')), '/') <>
        'https://eftdfxmdiefdduksdpwg.supabase.co/functions/v1' THEN
        RAISE WARNING 'DEV scheduler skipped: non-DEV edge function URL';
        RETURN;
      END IF;

      SELECT decrypted_secret INTO _service_role_key
      FROM vault.decrypted_secrets
      WHERE name = 'edge_function_service_role_key';

      SELECT decrypted_secret INTO _webhook_secret
      FROM vault.decrypted_secrets
      WHERE name = 'notification_webhook_token';

      IF (_service_role_key IS NULL OR length(_service_role_key) = 0)
        AND (_webhook_secret IS NULL OR length(_webhook_secret) = 0) THEN
        RAISE WARNING 'DEV scheduler skipped: callback credentials are missing';
        RETURN;
      END IF;

      PERFORM net.http_post(
        -- DEV is inspection-only: the Edge delivery guard permits dry_run,
        -- while a real call intentionally returns 503 without touching FCM.
        url := rtrim(_url, '/') || '/notify-scheduler?task=all_tasks&dry_run=true',
        headers := jsonb_strip_nulls(jsonb_build_object(
          'Authorization', CASE WHEN _service_role_key IS NOT NULL
            THEN 'Bearer ' || _service_role_key ELSE NULL END,
          'x-groo-webhook-secret', _webhook_secret,
          'Content-Type', 'application/json'
        )),
        body := '{}'::jsonb
      );
    END;
    $body$;
  $function$;

  EXECUTE 'REVOKE ALL ON FUNCTION public.run_dev_notification_scheduler() FROM PUBLIC';
  EXECUTE 'REVOKE ALL ON FUNCTION public.run_dev_notification_scheduler() FROM anon, authenticated';
  PERFORM cron.unschedule(jobid)
  FROM cron.job
  WHERE jobname = 'dev-notification-scheduler';
  PERFORM cron.schedule(
    'dev-notification-scheduler',
    '* * * * *',
    'SELECT public.run_dev_notification_scheduler();'
  );
END;
$migration$;
