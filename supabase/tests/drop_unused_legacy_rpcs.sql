\set ON_ERROR_STOP on
BEGIN;
DO $$ DECLARE signature text; BEGIN
 FOREACH signature IN ARRAY ARRAY[
  'public.cleanup_orphaned_users()', 'public.regroup_members(uuid[],uuid)',
  'public.increment_together_count(uuid)', 'public.decrement_together_count(uuid)'
 ] LOOP
  IF to_regprocedure(signature) IS NOT NULL THEN
   RAISE EXCEPTION 'Retired endpoint remains: %',signature;
  END IF;
 END LOOP;
 RAISE NOTICE 'PASS: four retired endpoints removed';
END $$;
ROLLBACK;
