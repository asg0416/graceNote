-- Remove retired endpoints after canonical replacements and caller verification.
-- RESTRICT is intentional: stop rather than remove dependent live objects.
BEGIN;
DROP FUNCTION IF EXISTS public.cleanup_orphaned_users() RESTRICT;
DROP FUNCTION IF EXISTS public.regroup_members(uuid[],uuid) RESTRICT;
DROP FUNCTION IF EXISTS public.increment_together_count(uuid) RESTRICT;
DROP FUNCTION IF EXISTS public.decrement_together_count(uuid) RESTRICT;
COMMIT;
