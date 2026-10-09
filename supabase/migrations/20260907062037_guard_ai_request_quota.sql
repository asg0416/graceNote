-- Server-only, bounded per-account counters; never stores prayer content.
CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated;
CREATE TABLE IF NOT EXISTS private.ai_request_quota (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  window_kind text NOT NULL CHECK (window_kind IN ('minute', 'day')),
  window_start timestamptz NOT NULL,
  request_count integer NOT NULL CHECK (request_count > 0),
  PRIMARY KEY (user_id, window_kind)
);
ALTER TABLE private.ai_request_quota ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.ai_request_quota FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.consume_ai_request_quota(p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  minute_count integer;
  day_count integer;
BEGIN
  INSERT INTO private.ai_request_quota(user_id,window_kind,window_start,request_count)
  VALUES(p_user_id,'minute',date_trunc('minute',now()),1)
  ON CONFLICT(user_id,window_kind) DO UPDATE
  SET window_start=EXCLUDED.window_start,
      request_count=CASE WHEN ai_request_quota.window_start=EXCLUDED.window_start
        THEN ai_request_quota.request_count+1 ELSE 1 END
  RETURNING request_count INTO minute_count;

  INSERT INTO private.ai_request_quota(user_id,window_kind,window_start,request_count)
  VALUES(p_user_id,'day',date_trunc('day',now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC',1)
  ON CONFLICT(user_id,window_kind) DO UPDATE
  SET window_start=EXCLUDED.window_start,
      request_count=CASE WHEN ai_request_quota.window_start=EXCLUDED.window_start
        THEN ai_request_quota.request_count+1 ELSE 1 END
  RETURNING request_count INTO day_count;
  RETURN minute_count <= 30 AND day_count <= 500;
END;
$$;
REVOKE ALL ON FUNCTION public.consume_ai_request_quota(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_ai_request_quota(uuid) TO service_role;
