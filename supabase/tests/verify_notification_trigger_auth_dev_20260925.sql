-- READ-ONLY DEV diagnosis for notification trigger -> Edge JWT auth.
-- Do not select decrypted_secret itself. Run this against the cloned DEV DB
-- before applying the trigger-auth migration.

select extname, extversion
from pg_extension
where extname in ('pg_net', 'pg_cron', 'supabase_vault')
order by extname;

select
  p.oid::regprocedure as function_name,
  pg_get_functiondef(p.oid) as function_definition
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname = 'notify_on_event';

select key, value
from public.app_config
where key = 'edge_function_base_url';

-- Legacy group/week uniqueness must be absent after the dedup migration.
select
  indexname,
  indexdef
from pg_indexes
where schemaname = 'public'
  and tablename = 'notification_dedup'
order by indexname;

select
  exists (
    select 1 from pg_indexes
    where schemaname = 'public'
      and tablename = 'notification_dedup'
      and indexname in ('notification_dedup_unique', 'notification_dedup_prayer_event_key')
  ) as legacy_revision_blocking_index_present,
  exists (
    select 1 from pg_indexes
    where schemaname = 'public'
      and tablename = 'notification_dedup'
      and indexname = 'notification_dedup_prayer_event_revision_key'
  ) as revision_index_present;

select
  name,
  created_at,
  updated_at,
  length(decrypted_secret) as secret_length
from vault.decrypted_secrets
where name = 'edge_function_service_role_key';

select
  name,
  created_at,
  updated_at,
  length(decrypted_secret) as secret_length
from vault.decrypted_secrets
where name = 'notification_webhook_token';

select
  n.nspname as schema_name,
  p.proname as function_name,
  pg_get_function_arguments(p.oid) as arguments
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'net'
  and p.proname = 'http_post';
