\set ON_ERROR_STOP on
BEGIN;
-- The isolated dump omits managed schema grants; mirror API schema access locally.
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
SET SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE anon;
DO $$
DECLARE signature text;
BEGIN
  FOREACH signature IN ARRAY ARRAY['public.cleanup_orphaned_users()', 'public.regroup_members(uuid[],uuid)', 'public.increment_together_count(uuid)', 'public.decrement_together_count(uuid)'] LOOP
    IF has_function_privilege(current_user, signature, 'EXECUTE') THEN
      RAISE EXCEPTION 'legacy function still executable by anon: %', signature;
    END IF;
  END LOOP;
  BEGIN
    PERFORM public.cleanup_orphaned_users();
    RAISE EXCEPTION 'cleanup unexpectedly executable';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
DO $$
DECLARE signature text;
BEGIN
  FOREACH signature IN ARRAY ARRAY['public.cleanup_orphaned_users()', 'public.regroup_members(uuid[],uuid)', 'public.increment_together_count(uuid)', 'public.decrement_together_count(uuid)'] LOOP
    IF has_function_privilege(current_user, signature, 'EXECUTE') THEN
      RAISE EXCEPTION 'legacy function still executable by authenticated: %', signature;
    END IF;
    IF NOT has_function_privilege('service_role', signature, 'EXECUTE') THEN
      RAISE EXCEPTION 'maintenance role lost access: %', signature;
    END IF;
  END LOOP;
  BEGIN
    PERFORM public.regroup_members(ARRAY[]::uuid[], NULL);
    RAISE EXCEPTION 'regroup unexpectedly executable';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;
ROLLBACK;
