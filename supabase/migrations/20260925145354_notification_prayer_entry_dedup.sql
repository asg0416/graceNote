-- A group can publish several prayer entries in the same week. Deduplicating
-- only by group/week therefore drops valid notifications for later members.
-- Keep the historical columns for diagnostics, but key the atomic guard by the
-- actual prayer entry, event kind, and stable revision key.
ALTER TABLE public.notification_dedup
  ADD COLUMN IF NOT EXISTS prayer_entry_id uuid,
  ADD COLUMN IF NOT EXISTS event_key text;

ALTER TABLE public.notification_dedup
  DROP CONSTRAINT IF EXISTS notification_dedup_unique;

-- Restored DEV schemas may contain a standalone index with the same legacy
-- name rather than a constraint-owned index. Drop both forms so group/week
-- uniqueness cannot continue to block later prayer revisions.
DROP INDEX IF EXISTS public.notification_dedup_unique;
DROP INDEX IF EXISTS public.notification_dedup_prayer_event_key;

CREATE UNIQUE INDEX IF NOT EXISTS notification_dedup_prayer_event_revision_key
  ON public.notification_dedup (prayer_entry_id, event_type, event_key)
  WHERE prayer_entry_id IS NOT NULL AND event_key IS NOT NULL;

CREATE OR REPLACE FUNCTION public.notify_on_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  _payload jsonb;
  _url text;
  _service_role_key text;
  _webhook_secret text;
BEGIN
  IF TG_TABLE_NAME = 'prayer_entries' THEN
    IF TG_OP = 'INSERT' AND coalesce(NEW.status, '') <> 'published' THEN
      RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE' THEN
      -- Draft edits and timestamp/metadata maintenance must stay silent.
      IF coalesce(NEW.status, '') <> 'published' THEN
        RETURN NEW;
      END IF;
      IF coalesce(OLD.status, '') = 'published' AND NOT (
        OLD.content IS DISTINCT FROM NEW.content OR
        OLD.ai_refined_content IS DISTINCT FROM NEW.ai_refined_content OR
        OLD.group_id IS DISTINCT FROM NEW.group_id OR
        OLD.week_id IS DISTINCT FROM NEW.week_id OR
        OLD.author_id IS DISTINCT FROM NEW.author_id OR
        OLD.member_id IS DISTINCT FROM NEW.member_id OR
        OLD.directory_member_id IS DISTINCT FROM NEW.directory_member_id
      ) THEN
        RETURN NEW;
      END IF;
    END IF;
  END IF;

  SELECT value INTO _url
  FROM public.app_config
  WHERE key = 'edge_function_base_url';
  IF _url IS NULL THEN
    RAISE WARNING 'edge_function_base_url not configured in app_config';
    RETURN NEW;
  END IF;

  -- Keep both callback credentials in Vault and never put them in app_config
  -- or SQL text. The service JWT supports the current verify_jwt=true gateway;
  -- the private webhook token is the application-level boundary when the
  -- callback function is configured with verify_jwt=false.
  SELECT decrypted_secret INTO _service_role_key
  FROM vault.decrypted_secrets
  WHERE name = 'edge_function_service_role_key';
  SELECT decrypted_secret INTO _webhook_secret
  FROM vault.decrypted_secrets
  WHERE name = 'notification_webhook_token';
  IF (_service_role_key IS NULL OR length(_service_role_key) = 0)
    AND (_webhook_secret IS NULL OR length(_webhook_secret) = 0) THEN
    RAISE WARNING 'notification callback credentials are not configured in Vault';
    RETURN NEW;
  END IF;

  _payload := jsonb_build_object(
    'type', TG_OP,
    'table', TG_TABLE_NAME,
    'record', row_to_json(NEW)::jsonb,
    'schema', TG_TABLE_SCHEMA,
    'old_record', CASE WHEN TG_OP = 'UPDATE' THEN row_to_json(OLD)::jsonb ELSE NULL END
  );

  PERFORM net.http_post(
    url := _url || '/notify-event',
    headers := jsonb_strip_nulls(jsonb_build_object(
      'Authorization', CASE WHEN _service_role_key IS NOT NULL
        THEN 'Bearer ' || _service_role_key ELSE NULL END,
      'x-groo-webhook-secret', _webhook_secret,
      'Content-Type', 'application/json'
    )),
    body := _payload
  );

  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    RAISE WARNING 'Push notification trigger failed: %', SQLERRM;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.notify_on_event() OWNER TO postgres;

-- Older development snapshots accumulated several copies of the same trigger.
-- One canonical trigger keeps the HTTP callback exactly once per row event.
DROP TRIGGER IF EXISTS on_prayer_entry_created ON public.prayer_entries;
DROP TRIGGER IF EXISTS on_prayer_entry_updated ON public.prayer_entries;
DROP TRIGGER IF EXISTS trg_notify_on_prayer ON public.prayer_entries;
DROP TRIGGER IF EXISTS trg_notify_prayer_entries ON public.prayer_entries;

CREATE TRIGGER trg_notify_prayer_entries
  AFTER INSERT OR UPDATE ON public.prayer_entries
  FOR EACH ROW
  EXECUTE FUNCTION public.notify_on_event();

-- Keep notice creation wired even on restored databases where the legacy
-- trigger was absent. Notice edits remain an explicit content update and are
-- not replayed as a second "new notice" alert.
DROP TRIGGER IF EXISTS on_notice_created ON public.notices;
CREATE TRIGGER on_notice_created
  AFTER INSERT ON public.notices
  FOR EACH ROW
  EXECUTE FUNCTION public.notify_on_event();
