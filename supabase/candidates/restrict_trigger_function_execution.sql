-- Trigger functions are internal; callers write through RLS/RPC instead.
BEGIN;
DO $function$
DECLARE fn record;
BEGIN
 FOR fn IN SELECT p.oid::regprocedure AS signature FROM pg_proc p
  WHERE p.pronamespace='public'::regnamespace AND p.prorettype='trigger'::regtype
    AND p.prosecdef AND (has_function_privilege('anon',p.oid,'EXECUTE') OR has_function_privilege('authenticated',p.oid,'EXECUTE'))
 LOOP
  EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC,anon,authenticated',fn.signature);
 END LOOP;
END;
$function$;
COMMIT;
