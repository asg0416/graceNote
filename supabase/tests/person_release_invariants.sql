-- Read-only release gate. No record contents or identifiers are returned.
BEGIN READ ONLY;
DO $audit$
DECLARE
 object_name text;
BEGIN
 FOREACH object_name IN ARRAY ARRAY['member_directory','member_profiles','person_identifiers','group_members'] LOOP
  IF to_regclass('public.'||object_name) IS NOT NULL THEN
   RAISE EXCEPTION 'Retired source still exists: %',object_name;
  END IF;
 END LOOP;
 IF EXISTS(
  SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname IN ('public','private') AND p.prokind='f'
    AND p.prosrc ~ 'public\.(member_directory|member_profiles|person_identifiers|group_members)'
 ) THEN RAISE EXCEPTION 'A stored function still references a retired source'; END IF;
 IF EXISTS(
  SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind='r' AND NOT c.relrowsecurity
 ) THEN RAISE EXCEPTION 'A public table has RLS disabled'; END IF;
 IF EXISTS(SELECT 1 FROM pg_constraint WHERE connamespace='public'::regnamespace AND NOT convalidated) THEN
  RAISE EXCEPTION 'An unvalidated public constraint remains';
 END IF;
 IF EXISTS(
  SELECT 1 FROM public.memberships m JOIN public.groups g ON g.id=m.group_id
  WHERE m.church_id IS DISTINCT FROM g.church_id OR m.department_id IS DISTINCT FROM g.department_id
 ) THEN RAISE EXCEPTION 'Membership group scope mismatch'; END IF;
 IF EXISTS(
  SELECT 1 FROM public.prayer_entries r JOIN public.memberships m ON m.id=r.membership_id
  WHERE r.person_id IS DISTINCT FROM m.person_id
 ) OR EXISTS(
  SELECT 1 FROM public.attendance r JOIN public.memberships m ON m.id=r.membership_id
  WHERE r.person_id IS DISTINCT FROM m.person_id
 ) THEN RAISE EXCEPTION 'Record and membership refer to different people'; END IF;
 FOREACH object_name IN ARRAY ARRAY['attendance','prayer_entries'] LOOP
  IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid=('public.'||object_name)::regclass
    AND conname=object_name||'_week_person_recorded_group_key' AND contype='u' AND NOT condeferrable) THEN
   RAISE EXCEPTION 'Canonical record uniqueness is missing: %',object_name;
  END IF;
 END LOOP;
 RAISE NOTICE 'PASS: retired sources, stored functions, RLS, constraints, membership scope and canonical record links';
END;
$audit$;
ROLLBACK;
